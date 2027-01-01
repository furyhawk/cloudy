#!/usr/bin/env node
// Static + gRPC-Web proxy + upload server for the Anytype web client.
//
// Upstream ships web mode as a Vite dev server (anytype-ts scripts/start-web.js):
// it serves the sources, proxies gRPC-Web to a loopback anytypeHelper and
// accepts browser file uploads on /api/web-upload so the middleware can read
// them by filesystem path. This replaces the dev server in deployment: it
// serves the built dist-web bundle, proxies gRPC-Web to the local helper and
// keeps the upload endpoint.

import { spawn } from 'node:child_process';
import { randomBytes } from 'node:crypto';
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import zlib from 'node:zlib';

const PORT = Number(process.env.ANYTYPE_WEB_PORT || 8080);
const DIST_DIR = path.resolve(process.env.ANYTYPE_WEB_DIST || '/opt/anytype-web/dist-web');
const HELPER_BIN = process.env.ANYTYPE_WEB_HELPER || '/opt/anytype-web/anytypeHelper';
const HELPER_GRPC = process.env.ANYTYPE_WEB_HELPER_GRPC || '127.0.0.1:0';
const HELPER_GRPC_WEB = process.env.ANYTYPE_GRPCWEB_ADDR || '127.0.0.1:31008';
const DATA_PATH = process.env.ANYTYPE_WEB_DATA_PATH || '/root/.config/anytype/data';
const UPLOAD_DIR = process.env.ANYTYPE_WEB_UPLOAD_DIR || '/tmp/anytype-web-uploads';
const CLIENT_CONFIG = process.env.ANYTYPE_WEB_CLIENT_CONFIG || '';
const MAX_UPLOAD_BYTES = 100 * 1024 * 1024;

const MIME_TYPES = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8',
  '.mjs': 'text/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
  '.svg': 'image/svg+xml',
  '.png': 'image/png',
  '.jpg': 'image/jpeg',
  '.jpeg': 'image/jpeg',
  '.gif': 'image/gif',
  '.webp': 'image/webp',
  '.ico': 'image/x-icon',
  '.woff': 'font/woff',
  '.woff2': 'font/woff2',
  '.ttf': 'font/ttf',
  '.otf': 'font/otf',
  '.wasm': 'application/wasm',
  '.map': 'application/json',
  '.mp3': 'audio/mpeg',
  '.wav': 'audio/wav',
  '.ogg': 'audio/ogg',
  '.txt': 'text/plain; charset=utf-8',
  '.yml': 'application/yaml',
  '.yaml': 'application/yaml',
};

const HOP_BY_HOP_HEADERS = new Set([
  'connection',
  'keep-alive',
  'proxy-authenticate',
  'proxy-authorization',
  'te',
  'trailer',
  'transfer-encoding',
  'upgrade',
]);

function log(...args) {
  console.log(new Date().toISOString(), ...args);
}

function startHelper() {
  const helper = spawn(HELPER_BIN, [HELPER_GRPC, HELPER_GRPC_WEB], {
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  helper.stdout.on('data', (chunk) => process.stdout.write(chunk));
  helper.stderr.on('data', (chunk) => process.stderr.write(chunk));
  helper.on('error', (err) => {
    console.error('anytypeHelper failed to start:', err.message);
    process.exit(1);
  });
  helper.on('exit', (code, signal) => {
    console.error(`anytypeHelper exited (code=${code} signal=${signal}), stopping web server`);
    process.exit(1);
  });
  return helper;
}

// The bundle reads its gRPC-Web address, data path and network config from URL
// params or localStorage (web mode has no Electron file picker for the config):
// seed them so the client talks to this origin and joins the self-hosted network.
function buildIndexHtml(html) {
  const seedNetwork = CLIENT_CONFIG
    ? `if(!localStorage.getItem('anytype_networkConfig')){localStorage.setItem('anytype_networkConfig',JSON.stringify({mode:2,path:${JSON.stringify(CLIENT_CONFIG)},preferYamux:false}));}`
    : '';
  const seed =
    `\n<script>(function(){try{` +
    `localStorage.setItem('anytype_serverAddress',window.location.origin);` +
    `localStorage.setItem('anytype_dataPath',${JSON.stringify(DATA_PATH)});` +
    seedNetwork +
    `}catch(e){}})();</script>\n`;
  return html.includes('</head>') ? html.replace('</head>', `${seed}</head>`) : `${seed}${html}`;
}

function loadIndexHtml() {
  const indexPath = path.join(DIST_DIR, 'index.html');
  return buildIndexHtml(fs.readFileSync(indexPath, 'utf-8'));
}

function resolveStaticFile(urlPath) {
  let pathname;
  try {
    pathname = decodeURIComponent(urlPath.split('?')[0]);
  } catch {
    return null;
  }
  // The bundle keeps <base href="/dist/" /> from the Vite entry page.
  if (pathname.startsWith('/dist/')) {
    pathname = pathname.slice('/dist'.length);
  }
  const filePath = path.join(DIST_DIR, path.normalize(pathname));
  if (!filePath.startsWith(DIST_DIR + path.sep) && filePath !== DIST_DIR) {
    return null;
  }
  return filePath;
}

const COMPRESSIBLE_EXTENSIONS = new Set([
  '.html', '.js', '.mjs', '.css', '.json', '.map', '.svg', '.txt', '.yml', '.yaml',
]);

function acceptsGzip(req) {
  return String(req.headers['accept-encoding'] || '').includes('gzip');
}

function sendBody(req, res, status, headers, body, compressible) {
  if (compressible && acceptsGzip(req)) {
    headers['content-encoding'] = 'gzip';
    headers.vary = 'Accept-Encoding';
    res.writeHead(status, headers);
    res.end(zlib.gzipSync(body));
    return;
  }
  headers['content-length'] = Buffer.byteLength(body);
  res.writeHead(status, headers);
  res.end(body);
}

function sendJson(req, res, status, body) {
  sendBody(req, res, status, { 'content-type': 'application/json; charset=utf-8' }, JSON.stringify(body), true);
}

function serveIndex(req, res, indexHtml) {
  sendBody(
    req,
    res,
    200,
    { 'content-type': 'text/html; charset=utf-8', 'cache-control': 'no-cache' },
    indexHtml,
    true,
  );
}

function serveStatic(req, res, indexHtml) {
  const filePath = resolveStaticFile(req.url || '/');
  if (filePath && filePath !== DIST_DIR) {
    let stat = null;
    try {
      stat = fs.statSync(filePath);
    } catch {
      stat = null;
    }
    if (stat && stat.isFile()) {
      const ext = path.extname(filePath).toLowerCase();
      const headers = {
        'content-type': MIME_TYPES[ext] || 'application/octet-stream',
        'cache-control': ext === '.html' ? 'no-cache' : 'public, max-age=3600',
      };
      // The web bundle is large (the CSS alone is ~29 MB with inlined assets),
      // so text assets are gzipped on the fly.
      const compressible = COMPRESSIBLE_EXTENSIONS.has(ext);
      if (compressible && acceptsGzip(req)) {
        headers['content-encoding'] = 'gzip';
        headers.vary = 'Accept-Encoding';
      } else {
        headers['content-length'] = stat.size;
      }
      res.writeHead(200, headers);
      if (req.method === 'HEAD') {
        res.end();
        return;
      }
      const stream = fs.createReadStream(filePath);
      if (compressible && acceptsGzip(req)) {
        stream.pipe(zlib.createGzip()).pipe(res);
      } else {
        stream.pipe(res);
      }
      stream.on('error', () => res.destroy());
      return;
    }
  }
  // SPA fallback: any unknown path is handled by the client router.
  serveIndex(req, res, indexHtml);
}

function serveClientConfig(req, res) {
  if (!CLIENT_CONFIG) {
    sendJson(req, res, 404, { error: 'no client config configured' });
    return;
  }
  fs.readFile(CLIENT_CONFIG, (err, data) => {
    if (err) {
      sendJson(req, res, 404, { error: 'client config not generated yet' });
      return;
    }
    sendBody(
      req,
      res,
      200,
      {
        'content-type': 'application/yaml; charset=utf-8',
        'content-disposition': 'attachment; filename="client.yml"',
        'cache-control': 'no-cache',
      },
      data,
      false,
    );
  });
}

function sanitizeFilename(filename) {
  return String(filename || 'file')
    .replace(/[/\\:\x00]/g, '_')
    .replace(/^\.+/, '_');
}

async function handleUpload(req, res) {
  const chunks = [];
  let total = 0;
  for await (const chunk of req) {
    total += chunk.length;
    if (total > MAX_UPLOAD_BYTES * 1.4) {
      sendJson(req, res, 413, { error: 'Upload too large' });
      return;
    }
    chunks.push(chunk);
  }
  let payload;
  try {
    payload = JSON.parse(Buffer.concat(chunks).toString('utf-8'));
  } catch {
    sendJson(req, res, 400, { error: 'Invalid JSON body' });
    return;
  }
  const { filename, content } = payload || {};
  if (!filename || !content) {
    sendJson(req, res, 400, { error: 'Missing filename or content' });
    return;
  }
  const buffer = Buffer.from(content, 'base64');
  if (buffer.length > MAX_UPLOAD_BYTES) {
    sendJson(req, res, 413, { error: 'File too large' });
    return;
  }
  const name = `${Date.now()}-${randomBytes(4).toString('hex')}-${sanitizeFilename(filename)}`;
  const filePath = path.join(UPLOAD_DIR, name);
  try {
    await fs.promises.mkdir(UPLOAD_DIR, { recursive: true });
    await fs.promises.writeFile(filePath, buffer);
  } catch (err) {
    console.error('[web-upload] write failed:', err.message);
    sendJson(req, res, 500, { error: 'Failed to store upload' });
    return;
  }
  log('[web-upload] stored', filePath, buffer.length, 'bytes');
  sendJson(req, res, 200, { path: filePath });
}

function proxyGrpcWeb(req, res) {
  const [host, port] = HELPER_GRPC_WEB.split(':');
  const headers = {};
  for (const [key, value] of Object.entries(req.headers)) {
    if (HOP_BY_HOP_HEADERS.has(key) || key === 'host') {
      continue;
    }
    headers[key] = value;
  }
  // The helper only accepts loopback hosts; the browser's Origin is kept so
  // ANYTYPE_GRPCWEB_ALLOWED_ORIGINS can authorize this deployment.
  headers.host = HELPER_GRPC_WEB;
  const upstream = http.request(
    { host, port: Number(port), method: req.method, path: req.url, headers },
    (upstreamRes) => {
      const outHeaders = {};
      for (const [key, value] of Object.entries(upstreamRes.headers)) {
        if (HOP_BY_HOP_HEADERS.has(key)) {
          continue;
        }
        outHeaders[key] = value;
      }
      res.writeHead(upstreamRes.statusCode || 502, outHeaders);
      upstreamRes.pipe(res);
    },
  );
  upstream.on('error', (err) => {
    console.error('[grpc-web] upstream error:', err.message);
    if (!res.headersSent) {
      res.writeHead(502, { 'content-type': 'text/plain; charset=utf-8' });
    }
    res.end('gRPC-Web upstream unavailable');
  });
  req.on('aborted', () => upstream.destroy());
  req.pipe(upstream);
}

function isGrpcWebRequest(req) {
  const contentType = String(req.headers['content-type'] || '');
  const pathname = req.url || '';
  return (
    contentType.startsWith('application/grpc-web') ||
    Boolean(req.headers['x-grpc-web']) ||
    pathname.startsWith('/anytype.')
  );
}

function main() {
  fs.mkdirSync(UPLOAD_DIR, { recursive: true });
  const indexHtml = loadIndexHtml();
  const helper = startHelper();
  log(`anytypeHelper started (gRPC-Web ${HELPER_GRPC_WEB})`);

  const server = http.createServer((req, res) => {
    const urlPath = (req.url || '/').split('?')[0];
    if (isGrpcWebRequest(req)) {
      proxyGrpcWeb(req, res);
      return;
    }
    if (urlPath === '/healthz') {
      sendJson(req, res, 200, { status: 'ok' });
      return;
    }
    if (urlPath === '/client.yml') {
      serveClientConfig(req, res);
      return;
    }
    if (urlPath === '/api/web-upload') {
      if (req.method !== 'POST') {
        sendJson(req, res, 405, { error: 'Method not allowed' });
        return;
      }
      handleUpload(req, res).catch((err) => {
        console.error('[web-upload] failed:', err.message);
        if (!res.headersSent) {
          sendJson(req, res, 500, { error: 'Upload failed' });
        } else {
          res.end();
        }
      });
      return;
    }
    if (req.method !== 'GET' && req.method !== 'HEAD') {
      sendJson(req, res, 405, { error: 'Method not allowed' });
      return;
    }
    serveStatic(req, res, indexHtml);
  });

  server.listen(PORT, '0.0.0.0', () => {
    log(`anytype web listening on 0.0.0.0:${PORT}`);
  });

  const shutdown = (signal) => {
    log(`received ${signal}, shutting down`);
    server.close();
    helper.kill(signal === 'SIGINT' ? 'SIGINT' : 'SIGTERM');
    setTimeout(() => process.exit(0), 2000).unref();
  };
  process.on('SIGTERM', () => shutdown('SIGTERM'));
  process.on('SIGINT', () => shutdown('SIGINT'));
  process.on('exit', () => helper.kill('SIGTERM'));
}

main();
