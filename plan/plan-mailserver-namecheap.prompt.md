# Plan: Self-hosted Mail Server (docker-mailserver + Namecheap DNS)

Deploy the `docker-mailserver` stack for `furyhawk.lol` on the production Docker Swarm, using Namecheap BasicDNS for the `furyhawk.lol` zone. If the goal is Namecheap Private Email hosting instead, do not deploy this stack or point MX at it; use Private Email's MX/SPF records instead.

## Current state (verified)

- `mailserver` is not deployed in Swarm (`docker stack ls` has no `mailserver` stack, and there is no `mailserver_mail` service).
- [swarm/mailserver.yml](../swarm/mailserver.yml) uses `mailserver/docker-mailserver:latest`, a host-path `env_file` (`/mnt/data/docker-mailserver/docker-mailserver.env`), and Traefik TCP labels for ports 25, 587, 993, and 995.
- Public DNS for `furyhawk.lol` uses Namecheap BasicDNS (`dns1.registrar-servers.com`, `dns2.registrar-servers.com`):
  - `MX 10 mail.furyhawk.lol` already exists.
  - `mail.furyhawk.lol` resolves to the WAN IP `101.100.160.113` via the `*.furyhawk.lol` wildcard; there is no explicit `mail` A record.
  - No SPF TXT, DKIM TXT, DMARC TXT, or PTR record exists for the WAN IP.
- OPNsense forwards 25/587/993/995 to `192.168.50.220` (Traefik on `cloudy-prod-01`). Without a mail backend, 25/587 currently answer `HTTP/1.1 400 Bad Request` from Traefik.
- Port 465 is not forwarded or published by [swarm/core.yml](../swarm/core.yml).
- Host `/mnt/data/docker-mailserver` exists with stale configuration and an expired manual certificate (Feb–May 2026). `/mnt/data/traefik/acme.json` contains a valid `mail.furyhawk.lol` certificate (Dec 2026–Mar 2027).
- Direct outbound SMTP connectivity to Gmail MX works from the Swarm host (25 responses `220`/`250` on EHLO), but the WAN IP has no PTR and there are no SPF/DKIM/DMARC records. Gmail can still reject or junk direct mail from this IP; an authenticated SMTP relay is the safe workaround. Egress to relay providers on 25/465/587/2525 is reachable.
- [swarm/traefik/services.yml](../swarm/traefik/services.yml) still routes `email.furyhawk.lol` to the legacy `http://192.168.50.44:1080`; `192.168.50.44` is not listening on 25/993. Decide whether to keep, repoint, or remove that route.
- `swarm/mailserver.yml` is the only production stack without the `x-swarm-update` Swarm update/rollback convention used by the other stacks.

## Implementation progress

- [x] TLS switched to `SSL_TYPE=letsencrypt` reading `/mnt/data/traefik/acme.json`; the manual cert-sync script was removed and README updated.
- [x] Mail storage moved from named volumes to `/mnt/data/docker-mailserver/{maildata,mailstate,config,maillogs}`; `setup-mailserver` creates the directories and `deploy-mailserver` runs it first.
- [x] Placement changed to `node.labels.data == true` with `replicas: 1`; host env file synced to `SSL_TYPE=letsencrypt`.
- [x] Switched to DMS v18 defaults: Rspamd + ClamAV + Postgrey, Amavis/SpamAssassin disabled, POP3 enabled; deployed `mailserver_mail` 1/1 on `cloudy-prod-01`.
- [x] Namecheap DNS verified/updated: custom MX, explicit `mail` A, SPF (`v=spf1 mx -all`), DMARC (`p=none`), and DKIM (`mail._domainkey`) records; all 163 existing host records were backed up and preserved.
- [x] DKIM key generated with selector `mail`; `postmaster@furyhawk.lol` mailbox created (password stored at `/root/mailserver-postmaster-password`, mode 0600).
- [x] Verified SMTP 25/587 STARTTLS, IMAPS 993 login, local submission delivery, and Rspamd DKIM signing.
- [x] Brevo SMTP relay configured in gitignored `swarm/mailserver/docker-mailserver.env` (`DEFAULT_RELAY_HOST=[smtp-relay.brevo.com]:587`), synced to the host, and deployed; SPF updated to `v=spf1 mx include:spf.brevo.com -all`. Brevo's conflicting `mail` CNAME was replaced with the `mail` A record.
- [x] Brevo SMTP auth verified OK; test delivery from `postmaster@furyhawk.lol` to `gfuryhawk@gmail.com` was accepted by `smtp-relay.brevo.com:587` and queued as sent.
- [ ] Additional mailboxes, DMARC tightening, webmail, and the legacy `email.furyhawk.lol` route remain.

## Decisions

| Area | Recommended default | Notes / alternatives |
| --- | --- | --- |
| Mail host | `mail.furyhawk.lol` | Public A record and MX already point here (via wildcard). |
| Mail domain | `furyhawk.lol` | DMS primary domain is derived from FQDN `mail.furyhawk.lol` -> `furyhawk.lol`. |
| Docker Mailserver version | Pin a specific v18.x release (verify tag, e.g. `18.1.0`/`v18.1.0`) | Do not use `:latest`; DMS has had breaking config changes. |
| TLS | `SSL_TYPE=letsencrypt` reading `/mnt/data/traefik/acme.json` | Replaces the manual cert-sync script. |
| Outbound mail | Authenticated SMTP relay on 587 STARTTLS (or 465 if provider requires) | Workaround for Gmail rejecting direct mail and avoids needing ISP PTR. |
| Mail storage | Bind mounts under `/mnt/data/docker-mailserver/` | Named volumes are node-local and inconsistent with other stateful prod services. |
| Swarm placement | `node.labels.data == true`, one replica | Avoid Swarm VIP/IPVS assumptions in unprivileged Proxmox LXCs. |
| Client IP handling | Standard ports initially; consider PROXY protocol in a later hardening phase | Without PROXY protocol, DMS sees Traefik's container IP and DMS fail2ban sees the proxy. |
| Webmail | Out of scope for initial cutover | `email.furyhawk.lol` legacy route can be kept or repointed later. |

## Target architecture

```text
Internet
  │ TCP 25 / 587 / 993 / 995
  ▼
OPNsense DNAT -> 192.168.50.220 (cloudy-prod-01)
  ▼
Traefik (host-mode published ports, TCP routers)
  ├── smtp (25)         -> plain TCP -> DMS port 25   (STARTTLS end-to-end)
  ├── submission (587)  -> plain TCP -> DMS port 587  (STARTTLS end-to-end)
  ├── imaps (993)       -> TLS passthrough -> DMS port 993
  └── pop3s (995)       -> TLS passthrough -> DMS port 995

DMS container (mailserver_mail)
  ├── /mnt/data/docker-mailserver/maildata   -> /var/mail
  ├── /mnt/data/docker-mailserver/mailstate  -> /var/mail-state
  ├── /mnt/data/docker-mailserver/config     -> /tmp/docker-mailserver
  ├── /mnt/data/docker-mailserver/maillogs   -> /var/log/mail
  └── /mnt/data/traefik/acme.json (ro)       -> /etc/letsencrypt/acme.json
  ├── outbound submission to configured SMTP relay (587 STARTTLS)
  └── inbound SMTP delivery for @furyhawk.lol mailboxes
```

## Phase 1 — Namecheap DNS

### 1. Verify mail mode and MX

1. Open Namecheap Domain List -> `furyhawk.lol` -> Manage -> Advanced DNS.
2. Ensure **Mail Settings** is **Custom MX** (not Email Forwarding and not Private Email). The existing `MX 10 mail.furyhawk.lol` suggests custom MX is already active, but verify no Namecheap `efwd` or Private Email MX records are present.
3. Confirm there is exactly one MX record: `MX 10 mail.furyhawk.lol`.

### 2. Add or verify records

| Type | Host | Value | TTL / notes |
| --- | --- | --- | --- |
| A | `mail` | `101.100.160.113` | Explicit record; no AAAA |
| MX | `@` | `mail.furyhawk.lol`, preference `10` | Already present |
| TXT | `@` | `v=spf1 mx -all` | Add relay provider's SPF `include:`; never have two SPF records |
| TXT | `mail._domainkey` | `v=DKIM1; k=rsa; p=...` | Generate with DMS (`setup config dkim`), then paste the key |
| TXT | `_dmarc` | `v=DMARC1; p=none; rua=mailto:postmaster@furyhawk.lol; adkim=r; aspf=r; pct=100` | Start `p=none`; tighten later |
| TXT | provider-specific | Provider SPF/DKIM values | Add if the relay requires domain authentication |
| PTR | `101.100.160.113` | `mail.furyhawk.lol` | Not controlled by Namecheap; request from ISP if needed. Relay avoids needing it. |

Notes:

- Remove the `spf.efwd.registrar-servers.com` suggestion from the old README unless Namecheap forwarding is actually used.
- Use TTL 300 during setup, then raise to 1800/3600 after verification.
- Optional CAA: only add `0 issue "letsencrypt.org"` and `0 issuewild "letsencrypt.org"` after confirming all existing certificates are issued by Let's Encrypt; otherwise skip to avoid blocking renewal.

### 3. Namecheap API automation caveats

`namecheap.domains.dns.setHosts` replaces the whole zone: any host record omitted from the request is deleted.

If using the API instead of the Namecheap UI:

1. Call `namecheap.domains.dns.getHosts` and save the XML backup to `/root/backups/namecheap-hosts-<timestamp>.xml` or the session workspace.
2. Merge only the mail records into the complete existing record list, preserving every existing A/CNAME/TXT/MX record and `_EmailType`/MXPref values.
3. Submit with POST when the zone has more than 10 records; TTLs must be between 60 and 60000; the API limit is 150 host records.
4. Do not run while Traefik/lego may be issuing or renewing certificates through Namecheap DNS-01: both use whole-zone `setHosts` and can overwrite each other. For a handful of mail records, the Namecheap UI is safer.
5. `ClientIp` must be a whitelisted egress IPv4; use the Swarm host if running a helper from there.
6. Never print or commit the API key; credentials live in gitignored `swarm/env/prod.env`.

### 4. Verify DNS

From a public resolver:

```bash
dig +short @1.1.1.1 A mail.furyhawk.lol
dig +short @1.1.1.1 MX furyhawk.lol
dig +short @1.1.1.1 TXT furyhawk.lol
dig +short @1.1.1.1 TXT mail._domainkey.furyhawk.lol
dig +short @1.1.1.1 TXT _dmarc.furyhawk.lol
```

Expected: explicit `mail` A, one MX, one SPF TXT, DKIM key, and DMARC record.

## Phase 2 — Repository and stack changes

### 1. [swarm/mailserver.yml](../swarm/mailserver.yml)

- Pin the DMS image to an explicit release instead of `latest`.
- Set `hostname: mail.${DOMAIN}` as the FQDN. Remove `OVERRIDE_HOSTNAME` as the primary source (or keep it matching the FQDN only if needed).
- Add the same `x-swarm-update: &swarm-update` / `rollback_config` pattern used by other prod stacks, plus `restart_policy`, `logging` (`json-file`, `max-size: 10m`, `max-file: 3`), explicit `replicas: 1`, and resource limits appropriate for the enabled spam/virus components.
- Replace named volumes with `/mnt/data` bind mounts:

  ```yaml
  volumes:
    - /mnt/data/docker-mailserver/maildata:/var/mail
    - /mnt/data/docker-mailserver/mailstate:/var/mail-state
    - /mnt/data/docker-mailserver/config:/tmp/docker-mailserver
    - /mnt/data/docker-mailserver/maillogs:/var/log/mail
    - /mnt/data/traefik/acme.json:/etc/letsencrypt/acme.json:ro
  ```

  Use the parent `/mnt/data/traefik` directory mount if Traefik replaces `acme.json` atomically and DMS does not observe renewals through a file bind mount.

- Remove the manual `/mnt/data/docker-mailserver/ssl` mount and the `mail_*` named volume declarations.
- Move non-secret DMS settings into compose `environment:` using `${...}` interpolation from `swarm/env/{common,prod}.env`, or keep a repo-managed env file. Avoid an untracked host `env_file` dependency. Put relay credentials only in gitignored `swarm/env/prod.env`; add placeholders to [swarm/env/prod.env.example](../swarm/env/prod.env.example).
- Pin placement to `node.labels.data == true` (manager/data node) and keep one replica.
- Keep the `internal` overlay network for internal-only relay if required; keep `traefik-public` with the existing `traefik.enable`, `traefik.swarm.network`, and `traefik.constraint-label` labels.
- Keep Traefik TCP routers:
  - 25 and 587: plain TCP router (STARTTLS is end-to-end; do not set TLS on the router).
  - 993 and 995: `tls.passthrough=true`.
  - Optional 465: requires a new entrypoint/port in [swarm/core.yml](../swarm/core.yml), a mailservice router, and an OPNsense DNAT rule.

### 2. [swarm/mailserver/docker-mailserver.env](../swarm/mailserver/docker-mailserver.env)

Replace obsolete settings with current DMS configuration:

- Remove `ONE_DIR` (removed in current DMS).
- Remove `OVERRIDE_DOMAINNAME` (not a supported DMS environment variable; primary domain comes from the FQDN).
- Replace `PERMIT_DOCKER=network` with `DMS_TRUSTED_NETWORKS`:
  - `172.16.2.0/24` only if internal services must relay without authentication through the mail container.
  - `none` if every sender authenticates.
  - Never use `subnet` or `network`: trusting `traefik-public` would create an open relay.
- Set `POSTMASTER_ADDRESS=postmaster@furyhawk.lol` (not `postmaster@mail.furyhawk.lol`).
- Set `SSL_TYPE=letsencrypt`; remove `SSL_CERT_PATH` and `SSL_KEY_PATH`.
- Add relay configuration: `DEFAULT_RELAY_HOST=[relay-host]:587` (or 465 if provider requires), `RELAY_USER`, `RELAY_PASSWORD` directly in gitignored `swarm/mailserver/docker-mailserver.env` (copy from `.example`). See the workaround section below.
- Consider `SPOOF_PROTECTION=1`, `ENABLE_QUOTAS=1`, and an explicit decision on `ENABLE_CLAMAV`, `ENABLE_SPAMASSASSIN`, `ENABLE_POSTGREY`, or `ENABLE_RSPAMD`. ClamAV is memory-heavy; consider enabling Rspamd or deferring ClamAV until the base mail flow is verified.

### 3. Outbound relay workaround when Gmail rejects direct SMTP

Use an authenticated SMTP relay for all outbound mail; direct delivery can be rejected by Gmail when PTR or sender reputation is missing, and relay avoids needing ISP PTR control.

- Set these directly in gitignored `swarm/mailserver/docker-mailserver.env` (and sync to `/mnt/data/docker-mailserver/docker-mailserver.env` on the Swarm host):

  ```bash
  DEFAULT_RELAY_HOST=[smtp-relay.brevo.com]:587
  RELAY_USER=your-smtp-login
  RELAY_PASSWORD=your-smtp-key
  ```

- [swarm/mailserver.yml](../swarm/mailserver.yml) loads the host `env_file`; keep the `[host]:port` bracket syntax so Postfix does not MX-lookup the relay.
- With credentials set, DMS requires TLS to the relay. On port 587 this is STARTTLS. For implicit TLS on 465, use `[host]:465` and add `smtp/unix/smtp_tls_wrappermode=yes` to `/mnt/data/docker-mailserver/config/postfix-master.cf`.
- Add the relay provider's SPF `include:` to the `@` TXT record and its DKIM records to Namecheap. For Brevo, use `include:spf.brevo.com` and keep `mail.furyhawk.lol` as an A record: Brevo's brand-domain setup may try to create a `mail` CNAME, which breaks the MX target. Do not combine `DEFAULT_RELAY_HOST` with `RELAY_HOST`/`RELAY_PORT` in the env file.
- Direct-delivery alternative: have the ISP set PTR `101.100.160.113 -> mail.furyhawk.lol`, publish SPF/DKIM/DMARC, and verify Gmail acceptance. If PTR cannot be set, keep the relay.
- Gmail-specific alternatives: Google Workspace can use `smtp-relay.gmail.com:587` (IP/credential relay); personal Gmail SMTP (`smtp.gmail.com` with an app password and verified Send-As alias) is limited and not recommended for arbitrary `@furyhawk.lol` accounts.
- Relaying only Gmail recipients would require a custom Postfix destination transport map and is not supported by DMS relay env vars; relaying all outbound mail is simpler.

### 4. Traefik / core / legacy routes

- [swarm/core.yml](../swarm/core.yml) already publishes 25/587/993/995 and defines the matching entrypoints. Only change it if adding 465 or a dedicated mail network.
- [swarm/traefik/services.yml](../swarm/traefik/services.yml) still routes `email.furyhawk.lol` to `http://192.168.50.44:1080`. Keep it if that legacy webmail is still needed, repoint it to a new webmail service, or remove it in a separate change.
- Optional PROXY protocol hardening (later phase): enable DMS `PROXY_PROTOCOL_TRUSTED_NETWORKS`, add `cap_add: NET_ADMIN`, route Traefik to DMS proxy-protocol ports (12525/10587/10993/10995), and configure Traefik `proxyProtocol.version: 2`. Scope trust narrowly; trusting the whole `traefik-public` subnet weakens spoofing protection. DMS fail2ban still acts on the proxy connection source, so enforce bans at the proxy.

### 5. Scripts and documentation

- [scripts/mailserver-sync-traefik-cert.sh](../scripts/mailserver-sync-traefik-cert.sh) and the README cert-sync step become obsolete once DMS reads `/mnt/data/traefik/acme.json` directly. Deprecate/remove the script and update the README.
- Fix stale README details in [swarm/mailserver/README.md](../swarm/mailserver/README.md):
  - ACME path is `/mnt/data/traefik/acme.json`, not `/mnt/data/config/traefik/acme.json`.
  - Remove the `spf.efwd.registrar-servers.com` suggestion unless email forwarding is actually used.
  - Correct postmaster to `postmaster@furyhawk.lol`.
  - Replace old cert-sync/migration instructions for mail with current `make deploy-mailserver` steps and Namecheap records.
- Add a `setup-mailserver` make target in [makefile](../makefile) if needed to create `/mnt/data/docker-mailserver/{maildata,mailstate,config,maillogs}` on the target host before deploy. `deploy-mailserver` already exists; consider adding `mailserver` to `ALL_STACKS` only after the stack is stable.
- Check ownership/mode on `/mnt/data/docker-mailserver/*`; avoid broad world-writable permissions.

## Phase 3 — Deployment and verification

### Deployment order

1. Update the stack, env example/values (including `DEFAULT_RELAY_HOST`/`RELAY_*` in the mailserver env file if using the relay workaround), host directories, README, and scripts. Do not deploy until configuration validates.
2. Validate the rendered stack on the host:

   ```bash
   make validate-stack STACK=mailserver ENV=prod SWARM_HOST=root@192.168.50.250
   ```

3. Deploy:

   ```bash
   make deploy-mailserver ENV=prod SWARM_HOST=root@192.168.50.250
   ```

   MX already points to `mail.furyhawk.lol`; once DMS is up, inbound delivery begins.

4. Check convergence and logs:

   ```bash
   make stack-ps STACK=mailserver SWARM_HOST=root@192.168.50.250
   make logs STACK=mailserver SERVICE=mail SWARM_HOST=root@192.168.50.250 SINCE=10m
   ```

5. Create mailboxes and aliases, including `postmaster@furyhawk.lol`:

   ```bash
   docker exec -it <mailserver_mail_container> setup email add user@furyhawk.lol 'StrongPasswordHere'
   docker exec -it <mailserver_mail_container> setup alias add postmaster@furyhawk.lol user@furyhawk.lol
   ```

6. Generate DKIM and add the TXT record in Namecheap:

   ```bash
   docker exec -it <mailserver_mail_container> setup config dkim
   ```

   Read the generated public key/record from the DMS config volume and add `mail._domainkey.furyhawk.lol` TXT. Add SPF (with relay provider include if applicable) and DMARC `p=none`.

7. Test inbound SMTP from an external account, submission on 587, IMAPS/POP3S, and outbound delivery through the relay. Confirm received headers show SPF pass, DKIM pass, and DMARC pass.
8. Confirm `docker service inspect`/`docker inspect` mounts point to `/mnt/data` and that no container still uses `/var/data` or the old manual SSL path.
9. Confirm Traefik renews `mail.furyhawk.lol` in `/mnt/data/traefik/acme.json` and DMS reloads Postfix/Dovecot without a container restart. Keep monitoring around the certificate's 30-day renewal window.

### Verification commands

```bash
# Public connectivity / protocol checks
openssl s_client -connect mail.furyhawk.lol:993 -servername mail.furyhawk.lol -brief
swaks --server mail.furyhawk.lol --port 587 -tls --auth-user user@furyhawk.lol --auth-password '...' --from user@furyhawk.lol --to external@example.com

# Queue and logs inside DMS
docker exec <mailserver_mail_container> postqueue -p
docker exec <mailserver_mail_container> setup email list
docker exec <mailserver_mail_container> setup alias list
```

## Operations and security

- Keep relay credentials in gitignored `swarm/env/prod.env` with `chmod 600`; never commit secrets or print API keys.
- Back up `/mnt/data/docker-mailserver/` and `/mnt/data/traefik/acme.json` regularly.
- Ensure no open relay: authenticate all external submission, keep `DMS_TRUSTED_NETWORKS` narrow, and do not trust the `traefik-public` subnet.
- Keep mail ports firewalled to only what OPNsense/Traefik expose; disable POP3/995 if unused (`ENABLE_POP3=0` plus removing the 995 route/DNAT).
- DMS fail2ban behind Traefik requires PROXY protocol or proxy-side blocking to ban real client IPs; otherwise document the limitation.
- Monitor disk usage of `/mnt/data/docker-mailserver/maildata`, `maillogs`, and the relay/queue.
- Add Prometheus blackbox TCP/TLS probes for mail ports as a later monitoring enhancement.

## Rollback

- Before full cutover, rollback is `docker stack rm mailserver` and reverting DNS TXT records; MX already points to `mail.furyhawk.lol`, so either restore the previous mail service or temporarily point MX at the existing mail provider.
- If a new deployment fails after cutover, redeploy the previous stack file (or scale `mailserver_mail` to 0), restore the backed-up host config/data, and reapply the previous Namecheap record set from the saved `getHosts` XML.
- Keep the old `email.furyhawk.lol` route intact until the new stack is verified.

## Files expected to change

- [swarm/mailserver.yml](../swarm/mailserver.yml)
- [swarm/mailserver/docker-mailserver.env](../swarm/mailserver/docker-mailserver.env) (or replace with compose-managed env)
- [swarm/mailserver/README.md](../swarm/mailserver/README.md)
- [swarm/env/prod.env.example](../swarm/env/prod.env.example) and gitignored `swarm/env/prod.env`
- [scripts/mailserver-sync-traefik-cert.sh](../scripts/mailserver-sync-traefik-cert.sh) (deprecate/remove)
- [makefile](../makefile) (optional `setup-mailserver`; optional `ALL_STACKS` update later)
- [swarm/core.yml](../swarm/core.yml) / [swarm/traefik/services.yml](../swarm/traefik/services.yml) only if adding 465 or changing `email.furyhawk.lol`

## Open decisions

1. Which SMTP relay provider will be used, and what are its SPF/DKIM requirements?
2. Which mailboxes/aliases are needed, and does any internal service need unauthenticated relay through DMS?
3. Keep ClamAV/SpamAssassin/Postgrey, switch to Rspamd, or start minimal?
4. Should `email.furyhawk.lol` be kept, repointed, or removed?
5. Is PROXY protocol hardening required in the first cutover, or deferred?
6. Is `101.100.160.113` static, and is the ISP able to set PTR if direct delivery is ever desired?
