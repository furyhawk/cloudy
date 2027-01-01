# syntax=docker/dockerfile:1
# Anytype web client image: built anytype-ts web bundle (dist-web) plus the
# anytype-heart middleware binary (anytypeHelper), served by server.mjs.
# Built on the Swarm host by `make build-anytype-web`.
#
# anytype-ts is published under the Any Source Available License 1.0
# (personal/non-commercial use); the source is not vendored here, it is cloned
# from upstream at the pinned release tag during the build.
ARG ANYTYPE_WEB_VERSION=v0.58.0

FROM oven/bun:1.5.0-debian AS web-build
ARG ANYTYPE_WEB_VERSION
ARG TARGETARCH=amd64
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates curl git jq unzip \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /src
RUN git clone --depth 1 --branch "${ANYTYPE_WEB_VERSION}" https://github.com/anyproto/anytype-ts.git .
# anytype-heart middleware binary (dist/anytypeHelper), generated JS protobufs
# and the .proto sources for the middleware version pinned by this release.
RUN bash update.sh ubuntu-latest "${TARGETARCH}"
RUN bun install --ignore-scripts
# The web bundle imports generated TypeScript protobufs (middleware/) and the
# generated gRPC-Web service registry (src/ts/lib/api/service.ts); upstream CI
# builds these with protoc before the Vite build.
RUN set -eux; \
    PROTOC_VERSION=23.4; \
    curl -fsSL -o /tmp/protoc.zip \
      "https://github.com/protocolbuffers/protobuf/releases/download/v${PROTOC_VERSION}/protoc-${PROTOC_VERSION}-linux-x86_64.zip"; \
    unzip -q /tmp/protoc.zip -d /opt/protoc; \
    rm /tmp/protoc.zip; \
    ln -s /opt/protoc/bin/protoc /usr/local/bin/protoc; \
    protoc --version
RUN bash scripts/generate-protos.sh --from-dist
RUN bun run build:web

FROM node:22-bookworm-slim AS runtime
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates libstdc++6 \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /opt/anytype-web
COPY --from=web-build /src/dist-web ./dist-web
COPY --from=web-build /src/dist/anytypeHelper ./anytypeHelper
COPY server.mjs ./server.mjs
ENV HOME=/root \
    ANYTYPE_WEB_PORT=8080 \
    ANYTYPE_WEB_DATA_PATH=/root/.config/anytype/data \
    ANYTYPE_WEB_UPLOAD_DIR=/tmp/anytype-web-uploads \
    ANYTYPE_WEB_CLIENT_CONFIG=/etc/anytype/client.yml
EXPOSE 8080
CMD ["node", "/opt/anytype-web/server.mjs"]
