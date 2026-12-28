# Production deployment

This document describes production as it runs. Services, DNS, proxy sites and settings were checked against the live machines on 2026-12-28; latency figures and dated events are as recorded at the time. Update it in the same change as any move, and check the live service before relying on a detail during an incident.

See [RELEASING.md](RELEASING.md) for releases, [architecture.md](architecture.md) for architectural principles, and [tailcat-transport.md](tailcat-transport.md#region-recovery-and-private-derp-operations) for how the center uses DERP. Earlier topologies (prod-jp as the center, owo-jp-gw as ingress, custom relays) are in this file's Git history.

## Topology

One central instance, the product model agreed as B7 in [OPEN_QUESTIONS.md](OPEN_QUESTIONS.md). The center, its database and the DERP/STUN node share one host.

```text
  desktop, iOS, daemons ──> api.coflux.cn / derp.coflux.cn ──────┐
                                                                 v
                                            coflux-bj (Beijing, 82.157.104.55)
                                              Caddy :443 ─> coflux-server 127.0.0.1:8787
                                                         ─> derper 127.0.0.1:8444
                                              PostgreSQL 17 127.0.0.1:5432
                                              stund UDP 3479
                                                                 ^
  *.coflux.dev clients ──> Cloudflare ──> prod-jp Caddy ─────────┘
                                          (forwarder only)
```

| Host | Role |
| --- | --- |
| **coflux-bj** (`root@82.157.104.55`) | The center, its database, DERP and STUN |
| **prod-jp** (`root@prod-jp`, 82.40.34.37) | Forwards the `coflux.dev` names to coflux-bj; shared with other projects |
| Cloudflare R2, `dl.coflux.dev` | Release download mirror; see [RELEASING.md](RELEASING.md#r2-download-mirror-dlcofluxdev) |

Daemons run on users' machines, not as part of these roles.

## The center: coflux-bj

Connect with `ssh coflux-bj`. Debian 13, two cores, 1.9 GB plus a 2 GB `/swapfile`, Tencent Cloud zone `ap-beijing-3`. The security group admits TCP 22/80/443 and **UDP 3479**.

- **Source**: `/opt/coflux`, a **detached HEAD pinned to the deployed commit**. `git -C /opt/coflux rev-parse HEAD` is the record of what is deployed; this document does not repeat it.
- **Service**: systemd `coflux-server` runs `node --import tsx apps/server/src/index.ts`, bound to `127.0.0.1:8787`, with `/etc/coflux/server.env` and `/etc/coflux/tailcat.env`.
- **Database**: PostgreSQL 17 on `127.0.0.1`, database and role both named `coflux`. `/etc/cron.daily/coflux-pg-backup` writes custom-format (`-Fc`) dumps to `/var/backups/coflux/` and deletes those older than 14 days.
- **Authentication**: `COFLUX_AUTH=password`, users managed by the center. Create one with `DATABASE_URL=... node --import tsx scripts/create-user.mjs --email .. --password ..`. Provider sign-in is not configured; see [Sign in with GitHub or Google](#sign-in-with-github-or-google-plan-20260923).
- **Caddy** has a site per name and an access log at `/var/log/caddy/access.log`. The `derp.*` sites deliberately have none. `trusted_proxies` lists prod-jp, which sets `X-Forwarded-For` from `CF-Connecting-IP`; without both, every forwarded user would share one login rate-limit budget. Its unit runs without `--environ`, which would print the Cloudflare token into the journal.

Settings that must survive any edit or move:

| Setting | Value | Why |
| --- | --- | --- |
| `COFLUX_PUBLIC_URL` | `https://api.coflux.cn` | Base of the server-rendered pages |
| `COFLUX_DAEMON_URL` | `wss://api.coflux.cn/daemon` | Address given to daemons |
| `COFLUX_PUBLIC_URL_ALIASES` | `https://api.coflux.yourantiandi.com,https://api.coflux.dev` | Sign-in and authorization links use the name the client connected to, because native clients refuse a sign-in page on another origin |
| `COFLUX_EXECUTOR_KEYS` | secret | Encrypts stored executor credentials; a new value orphans every one of them. Rotate by adding a key in front, not by replacing |
| `COFLUX_AUTOUPDATE_REPO` | `myWsq/coflux` | Without it, runtime updates are never dispatched |
| `COFLUX_AUTOUPDATE_MIRROR_BASE` | `https://dl.coflux.dev` | `api.github.com` fails often from mainland China, which stalls runtime updates |
| `COFLUX_INBOUND_QUEUE_MAX_MESSAGES` | `1024` | See the reconnect loop under [Pitfalls](#pitfalls) |
| `COFLUX_BUILD_ID_FILE` | the two files under `/opt/coflux-web-frozen` | See [Frozen web clients](#frozen-web-clients-plan-106) |

`COFLUX_RELAY_*` entries still in `server.env` belong to the retired custom relay; the server no longer reads them.

## The coflux.dev forwarder: prod-jp

Connect with `ssh prod-jp`. **This host is shared with other projects**: its Caddyfile also serves names such as `cchost.cc` and `cchost.ai`. Preserve them when editing.

- The `api`, `app`, `m` and `*.coflux.dev` sites import one snippet, `(coflux_to_sh)`. Despite the name it dials `https://82.157.104.55`, with SNI `api.coflux.yourantiandi.com` and the original `Host` kept. **That name's Caddy site on coflux-bj is therefore required for as long as `coflux.dev` works**, whatever traffic it shows itself.
- The apex `coflux.dev` only redirects to `app.coflux.dev`.
- Certificates use the Cloudflare DNS-01 plugin, so they renew whatever the records point at.
- `coflux-server` is stopped and disabled here, and its database is frozen as of 2026-10-09.

It is a compatibility path, not a target: from the mainland, time to first byte through Cloudflare and prod-jp was about 1.9 s, against roughly 0.05-0.1 s direct.

## Domains and routing

| Name | Resolves to | Proxy | Serves |
| --- | --- | --- | --- |
| `api.coflux.cn` | 82.157.104.55 | DNS only | **Primary name**: API, `/client`, `/daemon`, server-rendered pages, `/derp-verify` |
| `derp.coflux.cn` | 82.157.104.55 | DNS only | DERP, region 903 |
| `api.coflux.yourantiandi.com` | 82.157.104.55 | DNSPod | Previous primary name, and the SNI prod-jp dials |
| `derp.coflux.yourantiandi.com` | 82.157.104.55 | DNSPod | Same derper; its certificate is the one derper itself reads |
| `api`, `app`, `m`, `*.coflux.dev` | Cloudflare → prod-jp → coflux-bj | **Proxied** | Old default API name, frozen web clients, port previews |
| `coflux.dev` | Cloudflare → prod-jp | **Proxied** | 301 to `app.coflux.dev` |
| `dl.coflux.dev` | R2 custom domain, managed by Cloudflare | **Proxied** | Release download mirror |

- **`coflux.cn`** is ICP-registered. Its DNS is on Cloudflare in the account `Wsq961@outlook.com's Account`; the `cf` CLI on the owner's Mac edits it with `CLOUDFLARE_ACCOUNT_ID=13033a38155f3062a88bc6678854ac2d`. Keep both records DNS only: proxying would send mainland traffic abroad and back on a long-lived WebSocket.
- **Clients** default to `api.coflux.cn` from 2.30.0 and read a saved `api.coflux.dev` or `api.coflux.yourantiandi.com` default as the new one. Credentials are not bound to the address.
- **Most `/daemon` requests on `api.coflux.dev` are rejected ones.** The log shows about 23 upgrades a minute there, nearly all closed within three seconds. In October these were daemons older than control protocol 2, refused with `daemonAuthError` "Device control protocol requires an update" and retrying every five seconds. They are leftover installs to remove on their hosts, not a center fault.
- **`dl.coflux.dev`** is the R2 bucket's custom domain, not a DNS record we manage; like any explicit record it overrides the proxied wildcard for that one name. A zone Cache Rule (`http.host eq "dl.coflux.dev"`) makes every response cache-eligible and takes edge and browser TTLs from the origin `Cache-Control` that the release workflow sets; without it, extension-less binaries, `.json` and `.yml` would not be cached. The bucket's `r2.dev` URL is disabled. It is part of the product contract: stable manifests, desktop builds and cofluxd read it.

**Why `coflux.dev` cannot point at a mainland host.** Tencent Cloud blocks names without a mainland ICP filing on 80/443: once it notices one, HTTP gets a 302 to `dnspod.qcloud.com/static/webblock.html?d=<name>` and HTTPS is reset after the ClientHello. It is reactive, so the first requests can succeed, and it applies to Cloudflare's origin pulls too, which surface as **525**. Traffic from inside Tencent Cloud is not filtered, so **a Tencent host is not a valid observation point for this block**; test from a residential or foreign machine. The filter sees only SNI and Host in the clear, which is why the forwarder dials with SNI on a registered name.

**Why the `coflux.dev` names stay proxied.** In October 2026 a DNS-only ingress in Japan became unreachable from mainland networks on every port while still reachable from abroad. Pointing the names straight at prod-jp would expose its address to the same blocking.

Before retiring an old name, look at live connections rather than the access log: Caddy logs a WebSocket only when it closes. A short `tcpdump` of the SNI in new TLS handshakes on coflux-bj shows what is still dialed.

## DERP and STUN

`COFLUX_DERP_REGIONS` in `tailcat.env` advertises one region: **903 `coflux-bj`**, node `derp.coflux.cn` with `IPv4` 82.157.104.55, `STUNPort` 3479. The center hands the region to each daemon when it identifies, so a center restart moves every device; no client release is involved.

- **`coflux-derp.service`** runs stock `derper`, built from the Tailscale revision pinned in `transport/tailcat/go.mod`, on `127.0.0.1:8444` behind Caddy. Its own name is still `derp.coflux.yourantiandi.com`; it reads the Caddy-managed certificate through links in `/var/lib/coflux-derp/certs`, and `coflux-derp-cert.path` restarts it on renewal.
- **Admission** is on loopback: `/etc/coflux-derp/admission.env` holds `http://derp:<token>@127.0.0.1:8793/derp-verify`, and derper runs with `-verify-client-url-fail-open=false`. When it cannot ask, it relays for nobody: the control plane looks healthy, `coflux device exec` works, and clients show only 「正在探测」. Diagnose silence with `journalctl -u coflux-derp | grep rejected` first. For a derper on another host, see [tailcat-transport.md](tailcat-transport.md#region-recovery-and-private-derp-operations).
- **`coflux-stun.service`** runs upstream `stund` on UDP 3479, with its debug port on `127.0.0.1:3480`; keep that on loopback, since stund's default is every interface. It is separate because derper binds STUN to its `-a` address, which is loopback here. Without a STUN answer a node advertises only interface addresses, and every pair not on one LAN silently stays on DERP: nothing errors, the sidebar just shows 「中继连接」.
- **Advertise only a STUN server coflux owns.** Until 2026-09-29 the region named the port of the owner's personal `derper` on prod-bj; stopping that unrelated service would have dropped every direct path without a signal.
- Test STUN from any machine with `stunc 82.157.104.55 3479` (build `tailscale.com/cmd/stunc` in `transport/tailcat`; Tailscale's server ignores a plain RFC 5389 probe), and on the host with `curl -s 127.0.0.1:3480/debug/varz | grep stun_requests`.

## Server deployment

The center on coflux-bj runs a detached checkout: the release tag when a desktop release ships the same code, otherwise a commit on `main`. Take a database backup before a deployment carrying a schema migration, since the daily cron backup can be hours old. Fetching from GitHub is slow from there and sometimes fails; the [release skill](../.agents/skills/release/SKILL.md) has the `git bundle` fallback.

```sh
ssh root@82.157.104.55 'sudo -u postgres pg_dump -Fc -d coflux > /var/backups/coflux/coflux-predeploy-<tag>-$(date +%Y%m%d-%H%M%S).dump'
ssh root@82.157.104.55 'cd /opt/coflux && git fetch --tags origin; git checkout --detach <tag-or-commit>'
ssh root@82.157.104.55 'cd /opt/coflux && pnpm install --frozen-lockfile && systemctl restart coflux-server'
```

Run the steps separately rather than chaining them with `&&`. Checking out and installing leaves the running service untouched until the restart, so a failure there costs nothing; and `git fetch --tags` exits non-zero whenever an old tag on this host would be clobbered, which silently skips a chained checkout. Confirm afterwards with `git log --oneline -1`, `systemctl is-active coflux-server`, `curl -sS http://127.0.0.1:8787/health`, and the boot lines in `journalctl -u coflux-server`. Migrations run at boot inside one transaction under an advisory lock; `SELECT version, name FROM coflux.schema_migrations ORDER BY version DESC` shows what applied.

When moving a dump between hosts, write it to a file first and check it with `pg_restore -l` before dropping anything. On the 2026-10-09 move a stray `curl` line ahead of `pg_dump` in one pipe corrupted the stream after the target database had been dropped, and the server briefly started on an empty one.

## Server-rendered browser pages (plan 107)

The system-browser flows—device enrollment through `/authorize/<token>` printed by `cofluxd up`, and preview access through `/proxy-auth`—are server-rendered HTML under `COFLUX_PUBLIC_URL`, `https://api.coflux.cn/...` in production; `/authorize` and `/login` links use the entry of `COFLUX_PUBLIC_URL_ALIASES` that the client connected to, when it used one. Whole-site API proxying sends them to 8787 without Caddy changes. Server generates no links to `app.coflux.dev` and reads no web-console URL configuration.

## Frozen web clients (plan 106)

`app.coflux.dev` and `m.coflux.dev` continue serving **the last pre-split builds**, without updates or conversion to download pages; `/` behavior is unchanged. They are legacy workbenches only. Daily work uses desktop, and server handles the two browser flows above. Old pages in frozen bundles remain manually accessible but have no incoming links. The last web/mobile source is at split baseline `ce7026b`; the currently deployed frozen build corresponds to `e32103b`, deployed 2026-09-11 with matching dist/build-id.txt.

The bundles live outside the checkout, in `/opt/coflux-web-frozen/app` and `/opt/coflux-web-frozen/m` on coflux-bj, so a deployment never touches them. Caddy serves them there and proxies their same-origin `/client`.

Frozen bundles still require exact build-ID admission; plan 105 changed only `client_kind=desktop`. `COFLUX_BUILD_ID_FILE` names both `build-id.txt` files and is reread on each authentication. Unreadable files are silently ignored: an empty allow-set with unset `COFLUX_BUILD_ID` skips browser version checks entirely, accepting any build ID. It does not crash, but removes admission enforcement. They speak control protocol 1, which the center rejects, so they load but cannot sign in to it.

Desktop admission does not use build IDs; see [Desktop admission](#desktop-admission-plan-105) below.

For Caddy changes: edit, run `caddy validate`, then `systemctl reload caddy`. On both hosts, first load systemd's environment with `set -a; . /etc/caddy/cloudflare.env; set +a`; otherwise validation falsely reports `API token '' appears invalid`.

Verification:

```sh
curl -sS -o /dev/null -w "%{http_code}\n" https://app.coflux.dev/    # 200; API root 404 is normal
# Force HTTP/1.1 for WS; h2 cannot perform this upgrade and misleadingly returns 404.
curl -i --http1.1 -H "Connection: Upgrade" -H "Upgrade: websocket" \
  -H "Sec-WebSocket-Version: 13" -H "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==" \
  https://app.coflux.dev/client                                      # 101
```

## Desktop admission (plan 105)

Desktop admission uses the control-plane protocol version, not build ID, independently of production deployment. Desktop login reports `client_kind=desktop` and `control_protocol_version`, using `CONTROL_PROTOCOL_VERSION` from `packages/protocol`. The center enforces control protocol version 2 for every client and runtime, with an additional configurable Desktop floor through `COFLUX_MIN_CONTROL_PROTOCOL_VERSION` (default 2). A lower environment value cannot bypass the global floor. Build IDs identify builds but do not govern desktop admission. Compatible web/mobile clients additionally retain exact build-ID admission; the frozen version-1 clients require an upgrade, with `COFLUX_BUILD_ID_FILE` pointing to the frozen dist (see [Frozen web clients](#frozen-web-clients-plan-106)). Desktop distribution has release delays; the initial same-SHA desktop/production lockstep model proved unusable on launch day.

- Production need not match the client-release SHA: routine deployments **do not** disconnect older desktop versions.
- For breaking protocol changes, increment `CONTROL_PROTOCOL_VERSION` and raise the server minimum default accordingly (an environment override can serve emergencies). **Release desktop first, then deploy production.** Older desktop versions show Update Required and trigger automatic updates. CI's `buf breaking` gates compatibility; changes it accepts need no protocol-version increment.
- Update Required appears **only** for an outdated protocol, not a disconnection. The app neither reconnects nor reloads; it remains there until a new version is installed. See [RELEASING.md](RELEASING.md#admission-and-desktop-updates) for the update checks.

## Sign in with GitHub or Google (plan 20260923)

Provider sign-in is embedded in the center (Better Auth, pinned in `apps/server/package.json`) and exists only with `COFLUX_AUTH=password`. Each provider is enabled independently when its client id is set; with none enabled, which is the state of production, every login surface shows the password form alone. Better Auth does the OAuth round trip only: coflux still issues its own session tokens and short page sessions, and the Better Auth session is deleted at handoff.

| Variable | Kind | Meaning |
| --- | --- | --- |
| `COFLUX_GITHUB_CLIENT_ID` / `COFLUX_GITHUB_CLIENT_SECRET` | id: setting; secret: **secret** | GitHub OAuth app. Setting the id enables GitHub; the secret is then required (fail-closed start in production). |
| `COFLUX_GOOGLE_CLIENT_ID` / `COFLUX_GOOGLE_CLIENT_SECRET` | id: setting; secret: **secret** | Google OAuth client (web application). Same rule as GitHub. |
| `COFLUX_AUTH_SECRET` | **secret** | Better Auth signing/encryption secret, at least 32 random characters. Required in production as soon as any provider is enabled. |
| `COFLUX_SIGNUP_ALLOWLIST` | setting | Comma-separated exact addresses and `@domain` entries allowed to **create** a user through a provider, e.g. `owner@example.com,@example.org`. Empty or unset: nobody new. Existing users (same verified email) always sign in and never need to be listed. Changing it means editing `server.env` and restarting. |

Register these callback URLs with the providers, under `COFLUX_PUBLIC_URL`:

- GitHub OAuth app, "Authorization callback URL": `${COFLUX_PUBLIC_URL}/api/auth/callback/github` (production: `https://api.coflux.cn/api/auth/callback/github`).
- Google OAuth client, "Authorized redirect URIs": `${COFLUX_PUBLIC_URL}/api/auth/callback/google`.

**Google only admits the consent screen's listed test users until the OAuth consent screen is published** ("In production"). A sign-in failing for everyone else before that is a console setting, not a code defect.

A provider sign-in is accepted only with a provider-verified email: it lands on the existing user with that email (same account and data), creates a passwordless user and personal account when the email is allowlisted, and is otherwise refused with 「该邮箱未开通 Coflux」.

**Schema migration 7 (`auth_identity`) is one-way.** It adds the `auth_user`, `auth_session`, `auth_account` and `auth_verification` tables and drops `NOT NULL` on `users.password_hash` (provider-created users have no password). An older server cannot run against a migrated database; take the backup described under *Server deployment* before deploying it, and say so in the release notes. Better Auth's runtime migration is never used; a Better Auth upgrade that changes its table shape needs a new coflux migration.

Native clients sign in through `/login/<request>` (desktop app and `coflux login` without flags): loopback redirect with PKCE, or a paste code over SSH. Whole-site API proxying already covers `/api/auth/*` and `/login/*`; no Caddy change is needed.

End-to-end smoke: `scripts/prod-smoke.mjs`, using real DeviceEnvelope traffic through the native helper. It makes production changes and is run only during an authorized smoke test.

## Secrets

Record only locations/types, never values.

| Location | Contents |
| --- | --- |
| coflux-bj `/etc/coflux/server.env` (600) | `DATABASE_URL` with the database password; `COFLUX_EXECUTOR_KEYS`; `COFLUX_DERP_ADMISSION_TOKEN`; when provider sign-in is enabled, `COFLUX_AUTH_SECRET` and the provider client secrets. Dated copies beside it hold the same secrets |
| coflux-bj `/etc/coflux/pg-coflux.pass` (600) | PostgreSQL role password |
| coflux-bj `/etc/coflux-derp/admission.env` (600) | DERP verify URL carrying `COFLUX_DERP_ADMISSION_TOKEN` as Basic credentials; a systemd unit is world-readable, so it is not in the unit |
| coflux-bj and prod-jp `/etc/caddy/cloudflare.env` (600) | Cloudflare API token with **DNS edit permission only for the coflux.dev zone**. Reading zone settings such as SSL mode returns `9109 Unauthorized` |
| prod-jp `/etc/coflux/` | Copies from when it was the center |

## Rollback

**Code**: check out the previous commit, reinstall dependencies, and restart the server. A one-way migration needs the dump taken before the deployment. Frozen web builds do not participate. Rolling the center back to control protocol 1 makes current clients and runtimes reject it.

**Names**: `api.coflux.cn` and `api.coflux.yourantiandi.com` reach the same server through separate Caddy sites, so either can carry clients if the other's DNS or certificate fails. Leaving a Cloudflare-proxied record for DNS only takes the roughly 300-second TTL, and Surge on the owner's Mac may need `POST /v1/dns/flush`.

**Host**: no standby host carries current data. prod-jp still has a stopped `coflux-server` and a database from 2026-10-09; using it, or any new host, means restoring a current dump from coflux-bj first and then repointing DNS, the region in `tailcat.env` and prod-jp's forwarder.

## Central-host prerequisite: synchronized clocks

The **center** computes online-lease `expiresAt` as `now + config.localLeaseTtlMs`, default 45 seconds. The **daemon** validates it in `crates/runtime/src/local_auth.rs`, `validate_lease`, without skew tolerance. If the center trails the daemon by more than 45 seconds, every lease arrives expired. The daemon logs the literal diagnostic `local lease 安装被拒: lease 已过期`, and direct-path RPC/lifecycle scopes fail. Offline grants still cover session read/control, so `cofluxd doctor` can remain green and cannot rule out this fault.

Observed on prod-jp on 2026-07-25: `timedatectl` showed `System clock synchronized: no` and NTP service `n/a`; system time lagged RTC/real time by 78 seconds. Fix:

```sh
apt-get install -y systemd-timesyncd && timedatectl set-ntp true
timedatectl   # Confirm System clock synchronized: yes
```

Check this before bringing a new central host online.

## Pitfalls

- **Set both `header_up Host {host}` and `tls_server_name` when proxying to an origin by address.** With `https://<IP>`, Caddy otherwise uses the IP as TLS SNI; the origin has no matching site, the handshake fails and the proxy returns **502**. Host headers do not change SNI.
- **The apex `coflux.dev` must have a certificate holder**, or Cloudflare origin SNI fails with **525**. prod-jp's redirect-only block exists to hold that certificate; do not remove it merely because it returns 301.
- **Keep `/client` proxying on `app.coflux.dev`.** Frozen web connects to same-origin `wss://{location.host}/client`; omission leaves its authorization/consent pages stuck connecting. This is easy to lose in a Caddyfile rewrite.
- **ICMP is not a connectivity test here**: prod-jp does not answer ping but works over TCP. Test TCP.
- **Residential local routing measurements can mislead**: Surge/TUN may intercept traffic, returning `198.18.x.x` fake IPs and misleading `nc` OPEN results. Observe mainland routing from coflux-bj or another mainland host, except for the ICP block described under [Domains and routing](#domains-and-routing).
- **Runtime updates not dispatched after release**: first check whether `COFLUX_AUTOUPDATE_REPO` was commented out; this has happened before.
- **Daemon reconnects every two seconds after authentication**, with literal diagnostic `WS 入站队列超过硬上限`: since v0.29.0, server limits pending incoming messages per WS via `COFLUX_INBOUND_QUEUE_MAX_MESSAGES`, default 64. A large daemon such as Home (13 workspaces, 21 tasks) reports 65+ workspaceBranch/Diff/DefaultBranch, catalog, and checkpoint messages immediately after auth. Per-message awaited database operations cannot drain them quickly enough, so server disconnects and reconnect repeats the burst indefinitely. This occurred on first production deployment of v0.29.0+ on 2026-09-05. Production now sets `COFLUX_INBOUND_QUEUE_MAX_MESSAGES=1024`, retaining the 16MB byte limit. Root-cause work on burst/drain mismatch needs a separate plan; do not remove this setting.
- Center polls GitHub Releases for upgrades unless `COFLUX_AUTOUPDATE_MIRROR_BASE` is set. Keep it at `https://dl.coflux.dev` while the center is in mainland China, where `api.github.com` is unreliable.

## Retired hosts

None of these carries coflux traffic. They are listed because something is still installed there.

| Host | State |
| --- | --- |
| prod-bj (49.232.53.23) | `coflux-derp`, `coflux-stun` and `coflux-relay` are still enabled and running although no region names them. The owner's personal `derper` also runs here and is unrelated |
| coflux-sh (49.234.42.193) | The center for a few hours on 2026-10-09, then a forwarder. Its SSH host key no longer matches the recorded one, so treat the address as not ours until checked. coflux-bj's Caddy still lists it in `trusted_proxies` |
| owo-jp-gw (45.94.40.233) | Former ingress and relay, shared with other sites. `relay.coflux.dev` and `relay-jp.coflux.dev` still resolve to it |
