# coflux authentication and device enrollment (Tailscale style)

The current model is: sign into an account, authorize a new device in the browser, and use independent credentials for each device. Early shared client tokens, EnrollmentKey, and Supabase token exchange have been retired. Their decisions remain in historical plans, outside the runtime contract.

## Entities

| Entity | Description | Persistence |
|--------|-------------|-------------|
| **User** | Email identity in `password` mode; only a scrypt password hash is stored, and none for a user created through GitHub or Google | Postgres `users` |
| **Account** | Authorization/data isolation unit; fixed `default` in `local` mode, personal account through membership in `password` mode | Postgres |
| **Device** (= daemon, one per machine) | `{ id, accountId, name, host, platform, tokenHash, createdAt, lastSeenAt, revoked }`; the server issues `id` | Postgres |
| **deviceToken** | Independent device credential issued after browser authorization, used for subsequent daemon connections | SHA-256 hash on server; plaintext on daemon |
| **client session token** | Server-issued after login; expiring and revocable, used for WS reconnection | Only SHA-256 hash in Postgres `client_tokens`; plaintext on the client |

## Credential storage

- **Server**: accounts, users, memberships, devices, and token hashes reside in Postgres. Plaintext tokens are not persisted.
- **Daemon**: `COFLUX_HOME/credentials.json` stores `{ serverUrl, daemonId, deviceToken }` with mode `0600`.
- **Clients**: only the server-issued client-session token is stored; users do not configure tokens manually. Desktop encrypts it with safeStorage in its userData directory, the CLI writes `COFLUX_HOME/cli-session.json` with mode `0600`, and iOS keeps it in the Keychain.

## Client login

`COFLUX_AUTH` accepts two modes:

- `local` (default): validate `COFLUX_USERNAME` / `COFLUX_PASSWORD` and sign into the fixed `default` account.
- `password`: normalize `username` as an email, check the scrypt password hash in `users`, then locate or initially create the personal account through a unique membership. GitHub and Google sign-in is also offered for each provider whose `COFLUX_GITHUB_CLIENT_ID` / `COFLUX_GOOGLE_CLIENT_ID` and matching `_CLIENT_SECRET` are set.

Every login path issues `ck_sess_*` session tokens, including the browser login that Desktop and `coflux login` start (`/login/<request>`, PKCE, `apps/server/src/native-login.ts`). Reconnection submits only the token, without repeating password checks. Logout revokes the current token on the server; expired tokens cannot authenticate. In development, `COFLUX_DEV=1` gives `local` mode weak defaults of `admin` / `admin`. Production fails closed if `COFLUX_PASSWORD` is missing.

## Subsequent daemon connections

```text
daemon ──daemon.auth{ deviceToken }──▶ server
server: find an unrevoked Device by tokenHash; bind daemonId/accountId from its record
        ──daemon.authed{ daemonId }──▶ daemon
```

Authentication failure returns `daemon.authError`. If the device has been deleted, the daemon clears local credentials and restarts browser authorization. The key security property is that daemonId is never trusted from the client: one device's token cannot impersonate another device.

## Authorization and revocation

- Clients can reach every device in their account. Snapshots, control, rendezvous, checkpoints, proxy access, and broadcasts all validate account/daemon ownership across account boundaries.
- `client.removeDevice{ daemonId }` persistently revokes the device, disconnects it, and removes its workspace/task business data.
- Local credential persistence naturally implements one daemon per machine. Reinstalling on the same machine enrolls a new device; the old device can be removed in the UI.

## Device join keys (plan 20260924-device-join-keys)

The desktop 添加设备 dialog (Headless tab) mints a one-time join key over the control WebSocket (`client.deviceJoinKeyCreate{ requestId, replaces }` → `deviceJoinKeyCreated{ requestId, key, expiresAt | error }`) and embeds it in the command it shows: `cofluxd up --server <daemon url> --key cf_join_…`. Running that command is the whole job — nothing is pasted back.

- **Storage**: table `device_join_keys` (migration 8) keeps only the SHA-256 hash, the minting account (FK, cascade on delete), `created_at`, `expires_at`, `used_at` and `revoked_at`. Server restarts and deploys inside the hour do not invalidate keys.
- **Rules**: single use, one hour (`COFLUX_JOIN_KEY_TTL_MS`). `replaces` revokes the previous key immediately, only when it belongs to the same account. At most `COFLUX_MAX_JOIN_KEYS` (default 10) are live per account; minting beyond that revokes the oldest. Mints are rate limited per account (`COFLUX_JOIN_KEY_MINT_RATE_LIMIT` per auth rate window). Closing the dialog does not revoke its key.
- **Delivery to the daemon**: `cofluxd up --key` stops the service, writes `~/.coflux/join-key.json` (0600) and starts it again. The key never enters `settings.json` or the service unit. The runtime reads it only while it has no credentials and deletes it on the server's first answer.
- **Redemption**: `daemon.enrollRequest{ …, joinKey }` is redeemed by one conditional UPDATE (live key → mark used, return account) inside the same transaction as the device-cap check and `createDevice`, then registered exactly like a link authorization (`daemon.enrolled`). A cap rejection rolls the transaction back, so the key is not spent. A key enroll never creates a pending link.
- **Rejection**: an invalid, expired, used or replaced key gets `daemon.joinKeyRejected{ reason }` and the socket closes; there is no fallback to a link. The runtime records `rejected` in `~/.coflux/join-outcome.json` and keeps running; its next connection enrolls without a key (link flow).
- **Outcome file**: `joined`, `rejected` (+ reason) or `unsupported` (an old server ignored the key and answered with a link). `cofluxd up --key` polls only `credentials.json` and this file, with a two-minute bound after the service starts; a key file still present next to a `pending-auth.json` means the installed daemon binary predates join keys (`cofluxd update`).
- **Guessing**: keys are 192-bit random tokens, length-bounded before hashing; the per-IP `COFLUX_ENROLL_RATE_LIMIT` on enrollment bounds attempts.

This is not the long-lived `enrollKey` that plan 034 removed: that key was seeded from a server environment variable and reusable; a join key is minted per use by a signed-in client and bound to its account.

## Device authorization flow (Tailscale style, plan 003)

Browser authorization remains the path for `cofluxd up` without `--key`. With no arguments, `cofluxd up` connects the daemon anonymously and requests one-time authorization, confirmed in a browser by a signed-in user. It calls `store.createDevice(...)` and writes `devices`. The resulting daemonId/deviceToken and subsequent authentication are identical regardless of how enrollment was initiated.

### State is in memory; the connection is authoritative

Pending requests live only in the hub process's in-memory map, not in a database; daemonId does not exist yet. This relies on single-instance deployment (B7 in `docs/OPEN_QUESTIONS.md`). Multiple instances would require shared storage, outside the current product model.

The central lifecycle property is that pending state is bound to the specific unauthenticated daemon WS connection. Disconnecting immediately invalidates it, avoiding dangling authorization requests after a daemon disappears without extra timeout recovery logic.

### Flow

```text
daemon (no local credentials)
  ──daemon.enrollRequest{ name, host, platform }──▶ server
server: generate one-time cf_authz_ token (at least 128 bits of entropy)
        store it in the pending map with the originating connection reference
  ──daemon.authorizePending{ url, expiresAt }──▶ daemon (same open connection; no reconnect)
daemon: write URL to ~/.coflux/pending-auth.json; cofluxd polls and prints the link

User opens <publicUrl>/authorize/<token> in the browser (server-rendered page)
browser ──POST account/password──▶ server (short-lived page-session cookie; 303 to same page)
browser ──GET authorization page──▶ server (validate token only after login; show name/host/platform)
browser ──POST authorize device──▶ server
server: validate one-time use and TTL (default 10 min; COFLUX_AUTHORIZE_TTL_MS)
        → remove token from pending map
        → create Device for the signed-in account via store.createDevice
        ──daemon.enrolled{ daemonId, deviceToken }──▶ daemon on the original pending connection
        ──Device Authorized completion page──▶ browser; invalidate page session
daemon: delete pending-auth.json and persist credentials.json
```

WS `device.authorizeInfo{ token }` / `device.authorize{ token }` share `Hub.describePendingAuthorization` / `Hub.authorizeDevice` with these pages; Desktop sends `device.authorize` to enroll its own machine without a browser. Only the response differs: WS messages versus HTML.

### Invalidation conditions

Black-box coverage of this flow was removed on 2026-09-13; acceptance is manual.

- **Single use**: successful `device.authorize` immediately removes the token from the pending map. Reuse returns `device.authorizeInfo{ ok:false }`.
- **TTL**: default 10 minutes, controlled by `COFLUX_AUTHORIZE_TTL_MS`, with active `setTimeout` cleanup. Expired tokens are treated as nonexistent, revealing no distinction between expired and never-existing tokens. The server silently removes them without notification or disconnection. **The runtime renews links**: it tracks `expiresAt` and, if still unenrolled at expiry, resends `daemon.enrollRequest` on the same connection. A new `daemon.authorizePending` overwrites pending-auth.json, and cofluxd polling prints the new link. While the daemon remains alive, users receive fresh links; old links become invalid immediately at expiry.
- **Disconnect invalidation**: the daemon connection's `close` handler removes its pending token. Reconnecting generates a new token, matching the expectation of one authorization request per connected device.
- **Rate limits**: failed token guesses accumulate per page session (HTTP) or client connection (WS), using `COFLUX_AUTHORIZE_MAX_FAILURES`, default 10. Beyond the limit, all responses say too many attempts, revealing nothing about token existence. This is not keyed by source address, avoiding penalties for users sharing an egress IP. With 192-bit random tokens, brute force is infeasible; throttling is defense in depth. Page-login POSTs separately use source-address throttling via `COFLUX_LOGIN_RATE_LIMIT`, shared with WS login. `index.ts` calculates the source according to `requestAddress` trust rules and writes it into an internal header.

### Browser pages (server-rendered, plan 107)

`apps/server` renders `/authorize/<token>`, `/login/<request>`, and `/proxy-auth` directly through `apps/server/src/auth-pages.ts` and `interface/auth-pages/`, under `COFLUX_PUBLIC_URL`. They use plain HTML, inline CSS, and form POSTs with PRG, requiring no JavaScript. They share the look of the desktop login screen: light and dark themes, a centered 360px column, coflux branding above, provider buttons before the email form, and a host and version footer. Desktop does not host these three flows. The frozen online web client remains only a legacy workbench, and the server generates no links to it.

Login is **per flow and lasts only a few minutes**. Credential checks share `Hub.checkCredentials` with WS `clientAuth`: local/password modes, scrypt concurrency limits, and lazy account creation. Success issues only an in-memory page session: random token, TTL matching `COFLUX_AUTHORIZE_TTL_MS`, bounded capacity with rejection when full. Provider sign-in issues the same page session. It **does not write `client_tokens` or issue `ck_sess`**. The `cf_page` cookie is isolated by flow `Path`: `/authorize`, `/login`, or `/proxy-auth`. It uses HttpOnly, SameSite=Lax, Max-Age=TTL, and Secure when `COFLUX_PUBLIC_URL` is HTTPS. Completing authorization, a login decision, or code issuance invalidates the session and clears the cookie. There is no long-term login, logout, or Remember Me.

CSRF: before login, the browser receives a stateless anonymous nonce cookie; after login, this becomes the session token. Every form has hidden `csrf = HMAC(process-random key, cookie value)`, with mismatches returning 403. `Origin` / `Sec-Fetch-Site` provide defense in depth: present cross-origin values are rejected, absent values allowed, since Node fetch omits Origin and black-box tests require this. SameSite alone is insufficient.

States and copy (all three pages share account/password fields and an invalid-credentials error banner):

- Authorization: before login, show Authorize New Device. GET **does not distinguish** valid from invalid tokens before login. Invalid/expired links show Authorization Link Unavailable. Confirmation shows a device card with name and `host · platform`, plus Authorize This Device. Completion says the device is registered to the account and the page may be closed. Failure, such as daemon disconnection, device limits, or prior redemption, shows Authorization Incomplete with its reason.
- Native login: invalid/expired requests show Login Request Unavailable. Confirmation identifies the self-reported requesting host, the client kind (desktop or CLI), and the signed-in account, with Allow Login and Cancel. Both decisions return 303 to `http://127.0.0.1:<registered port>/callback`; for a CLI whose browser cannot reach back, allowing shows a code to paste into the terminal.
- Preview gate: missing/malformed `to` shows Invalid Preview Link; only shape is checked before login. Successful login issues a one-time code and returns 302 to the preview-domain callback, which sets its cookie there, matching WS `proxyIssueAuth`. Missing previews or ownership mismatches show Cannot Open Preview with a reason.

All interpolated values are escaped: device names/hosts/platforms, requesting hosts, signed-in accounts, and echoed tokens/request IDs. Responses use `Cache-Control: no-store`, `X-Frame-Options: DENY`, and CSP `default-src 'none'`. Page sessions and CSRF keys exist only in memory under the single-instance assumption, like `pendingAuthorizations` / `ProxyGate`. The HTTP-flow black-box cases were removed on 2026-09-13; acceptance is manual.
