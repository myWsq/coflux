# coflux architecture

> Status: local-first architecture is implemented. Native remote networking now uses the pinned Go Tailcat/Tailscale companion with self-hosted stock DERP; custom relay and WebRTC are retired. `coflux-ptyd` owns the PTYs; sessiond inside `coflux-runtime` remains the sole authority for VT, history, holders, and sequences and rebuilds it from ptyd when the runtime is replaced; `coflux-launcher` owns the runtime version and its probation (plan 20261002-runtime-launcher-merge). The center owns accounts, devices, orchestration, native rendezvous, and bounded checkpoints. This describes the source architecture, not a claim of production deployment.

## 1. Product model

coflux runs daemons on users' nodes and drives terminal programs such as Claude Code, Codex CLI, and Vim in local PTYs. The Electron desktop client, `apps/desktop`, reaches remote daemons through the center or connects directly when client and daemon share a machine:

```text
Desktop main ── control WS ── Server ── control WS ── Runtime (sessiond + core)
  │                           │                          │ ptyd protocol
  │                       Postgres                       ▼
  │                                                   coflux-ptyd (PTYs)
  ├─ native helper ── Tailcat direct / stock DERP ── serving helper
  │                                                      │
  └─ same-machine loopback gateway ──────────────── Runtime ◄── Launcher (versions, probation)
```

Daemons connect outbound to central control. Tailcat handles native peer
connectivity and DERP fallback. Coflux validates application authority separately
on every channel. The loopback gateway listens only locally.

### Desktop, CLI, and runtime

```text
Device-host entry points                  Unified operations tool
+--------------------------+              +----------------------------+
| Coflux.app (desktop)     |              | coflux (humans / agents)  |
| cofluxd (headless)       |              | login/workspaces/terminals|
+-------------+------------+              +-------------+--------------+
              | start/stop/update                      | local channel / account API
              v                                        v
+---------------------------------------------------------------------+
| ptyd (owns PTYs) <- runtime (sessiond + network/business) <- launcher |
+---------------------------------------------------------------------+
```

`cofluxd` manages only headless device hosting; it no longer accepts login, terminal, or workspace operations. `coflux` is the unified business entry point, including the command injected into desktop terminals. Cross-device capabilities use the same account permissions as desktop. The npm `cofluxd` package ships both entry points; desktop bundles Rust `coflux` without Node dependencies. Desktop, npm packages, and bundled components share one product version and `vX.Y.Z` tag. Updating the operations tool leaves running terminals intact. Updating the runtime keeps running terminals: PTYs live in `coflux-ptyd`, and the replacement runtime rebuilds its screens and sequences from there, with a brief pause; the launcher observes the candidate and rolls it back when it cannot pass. Only an update of ptyd itself ends terminals.

Desktop serves humans and CLI serves agents, operating the same account's workspaces and terminals. CLI account operations enter existing Hub account operations through `/api/client/login` and `/api/client/command`. They share task transactions, prepared execution, terminal I/O, and human-priority rules. CLI is the unified agent entry point; MCP has been removed. Desktop live views continue using DeviceRouter; CLI does not introduce another PTY authority.

The main app directly starts ptyd and the launcher. Content-addressed runtime directories under `COFLUX_HOME/desktop-runtimes/` preserve files used by live processes when the `.app` updates. The launcher serves `runtime.sock` (versions, instance IDs, live-session queries, stop, leave, switch) across runtime swaps; `runtime.lock` prevents duplicate startup. After an app update the app asks the launcher to switch to the bundled runtime; a changed launcher is replaced through `leave` + start, terminals kept. Stop requests include a random instance identifier to avoid stopping a replacement process after a confirmation delay. The app owns `client.sock`, allowing CLI under the same OS user to reuse login state without returning session credentials.

Closing the window hides it. Confirmed quit stops the local runtime; update restart preserves it. Logout first stops local work, then saves an encrypted cleanup record, removes device credentials and current terminal temporary data, and, once online, deletes this device's cloud terminal records and revokes the logged-out client session. Project directories and other devices are excluded. Development uses separate runtime directories; old LaunchAgent migration requires an explicit prompt. Permission guidance points to the main app. TCC ownership and inheritance across updates require system acceptance with production signatures, not inference from parent/child process relationships.

### Built-in executor

`coflux executor run --prompt=… [--write]` hands one bounded sub-task to a small agent built into coflux. The whole loop is local; nothing traverses the center.

**The executor process has two possible hosts running one implementation**, `@coflux/executor` (see [its README](../packages/executor/README.md)). On macOS, `cofluxd` records its own `node` and the package's host entry in the service it writes, and the runtime starts that host as a child process. A daemon started by Coflux.app has no Node: desktop packaging disables the `runAsNode` fuse as a security baseline (flipped before signing, and Gatekeeper keeps it flipped), so reusing the Electron binary as Node is not available, and the app itself hosts the executor. Where both could host, the daemon's own host wins. Runtime updates kill the runtime outright (see [docs/hot-upgrade-design.md](hot-upgrade-design.md)); the daemon's host is not killed with it and finishes the tasks it already has before it exits, but the new runtime no longer knows those runs. Provider credentials belong to the account: the center stores them encrypted and hands them to the daemon, which writes `COFLUX_HOME/executor-settings.json` (mode `0600`) for the host to read. The cost is accepted and explicit: **the executor serves only the machine its host is on, and a run hosted by the app ends when the app quits or its local runtime is stopped** — always with a definite terminal state, so the polling CLI never hangs.

The transport reuses existing capabilities rather than inventing a reverse RPC. The daemon **pushes** `ExecutorAssign` down an already-connected channel, exactly like `pty_output`, and the host answers with ordinary upstream `ExecutorReport` messages; no message in this path needs a paired response. The daemon's own host exchanges the same messages as JSONL over inherited stdio. Otherwise the daemon accepts executor frames only from a loopback channel (`Principal::Local`), so a remote client holding SESSION_CONTROL still cannot claim this machine's work. **The job table and the write lock are true in the host process.** Runtime memory is lost on an update, so the daemon keeps only the state and terminal outcomes the CLI polls; it neither schedules nor re-dispatches. After a disconnect the host re-registers with a reconcile list and re-reports each run; anything the daemon is not told about becomes `unknown` and is **never re-run automatically** — an expired lease does not prove the previous writer stopped.

Sandboxing is two complementary layers. Every bash command is wrapped in `sandbox-exec`: nothing outside the workspace is writable, git metadata is read-only (so the executor cannot commit), nested worktrees are carved out one by one, and a single `(deny network*)` rule closes loopback TCP and unix sockets alike. Structured file tools run inside the runner process, out of Seatbelt's reach, and are checked on each `tool_call` by an inline extension. The network rule closes an entire class of escape rather than one hole: on TCP the daemon's `/agent` endpoint identifies callers by a self-reported pid, so any tool process able to reach loopback could have the unconstrained daemon execute on its behalf through `terminal.new` and `terminal.run`. **The tier is "against mistakes, not against adversaries"** — Mach/XPC and Apple Events are not closed off, and this must not be described as full isolation. It is the same trust model as the rest of the product (see section 10).

## 2. Authority boundaries

| State | Sole authority | Other layers |
|---|---|---|
| PTY processes | ptyd | The runtime rebuilds VT/history/sequence from ptyd's ring and checkpoint blob when replaced |
| VT, history, output sequence | sessiond (in the runtime) | The runtime core forwards DeviceEnvelope; server receives no raw PTY |
| Holder, holder epoch, input cursor | sessiond (in the runtime) | Client retains unacknowledged input; transport is replaceable; holders reset on a runtime update |
| Runtime version, probation, rollback | Launcher | Remote switches are floor-bound; the desktop's switches are administrator actions |
| Device RPC and mutation deduplication | Current runtime process | Local and native channels share logical client and request/operation IDs; lifecycle limits in 5.3 |
| Accounts, devices, projects, workspaces, tasks | Server/Postgres | Daemon catalogs reconcile local facts without inventing exits |
| Offline-visible screen | Latest server checkpoint | Display only; cannot decide holder or replace initial live snapshot |
| Desktop terminal rendering | xterm.js | Apply contiguous output deltas after attach snapshot |

Core invariants:

- Server, runtime, or transport disconnection cannot stop PTY readers or backpressure local processes.
- Absence from a local catalog does not establish exit. Unknown live sessions are orphans awaiting business reconciliation.
- Only sessiond exit facts/tombstones establish session exit, never central connectivity.
- The server maintains no live xterm, raw replay, viewer/holder state, or global PTY pause.

## 3. Similarities to and differences from tmux

tmux's ability to restore a view at any time does not restore processes; it keeps them alive:

1. Each user has a long-lived local tmux server, with clients attaching through Unix sockets.
2. The server owns PTY masters, panes/windows, screen grids, and history. Clients provide views and input.
3. Client detach, SSH disconnection, and terminal closure leave the server/PTYS alive. Reattach sends current screen state followed by deltas, without central replay of all bytes.
4. If the tmux server or OS actually exits, PTYs/children disappear. Plugins such as tmux-resurrect can save layouts, commands, and some buffers, but cannot revive arbitrary process memory.

coflux maps sessiond (in the runtime, backed by ptyd) to the tmux server and the desktop client to an attach client:

| Capability | tmux | coflux |
|---|---|---|
| Session authority | Local tmux server | Local sessiond (runtime) over ptyd |
| Local attach | Unix socket | Loopback WebSocket + DeviceEnvelope |
| Remote attach | Usually SSH first | Central grants + native Tailcat transport, no application listener ports |
| Reconnection view | tmux grid/history | sessiond ANSI snapshot + sequence deltas |
| Write control | Multiple interactive clients possible | One logical holder; others must explicitly take over |
| Central dependency | None | Initial login/pairing, cold start, orchestration; unnecessary for cached-direct hot path |
| Survival after server/OS restart | Not guaranteed | Not guaranteed |

The product boundary: a loaded, paired page can still catalog, attach, snapshot, input, resize, and stop live sessions after the center fully stops. This does not promise refresh/cold-start support while the center is offline or live-process recovery after ptyd/OS restart (a runtime or launcher restart keeps live processes, screens and sequences).

## 4. Processes and local IPC

The daemon core uses Rust without a Node runtime, split into three authority-owning processes (plan 20261002-runtime-launcher-merge):

- `coflux-ptyd`: long-lived, near-zero change rate, lifetime independent of the others. It owns the PTYs completely: `openpty`, fork/exec of a fully resolved spec (argv, env map, cwd, rows, cols — it interprets none of it), the read loop into a per-session 4 MiB output ring indexed by byte offset, input writes with per-`(session, client)` de-duplication cursors, `TIOCSWINSZ` with a resize log, an opaque checkpoint blob, and `waitpid`. It never overwrites a byte at or past the last checkpoint offset and stops reading instead. It serves a versioned UDS protocol with a capability handshake (see [hot-upgrade design](hot-upgrade-design.md) §1) and a read-only status the desktop and the launcher use. Started only by the lifecycle owner (the desktop app, the `cofluxd`-generated service, or `coflux-launcher watch` on hosts without launchd or systemd), never by the launcher in its normal mode or by the runtime. Everything that changes per release — `spawn_env`, shell integration, secrets, sessiond, DeviceEnvelope — stays out of it.
- `coflux-launcher`: small and rarely changing. Owns the runtime version pointer (`runtime.active`) and the remote release floor (`runtime.release-floor`), spawns the runtime with a per-spawn nonce, serves the private `launcher.sock`, and decides probation from its own checks: the candidate's nonce echo, ptyd's own session list against the set the candidate reports as rebuilt, and a TCP connect to the gateway port it reports. It commits after the observation period, rolls back a crash-looping or pseudo-healthy candidate, falls back to the builtin runtime next to it, and serves `runtime.sock` / `runtime.lock` for the desktop app. On `stop` it asks ptyd to end every shell; on `leave` (or SIGTERM) it exits with the shells kept.
- `coflux-runtime`: the unit that gets updated. Holds sessiond — VT/history, holder/sequence, exit tombstones, rebuilt from ptyd on start (checkpoint blob, pipelined ring replay, resize log, cursors) before the gateway or the centre is served — and assembles each PTY environment: `COFLUX_*` ownership IDs, `<COFLUX_HOME>/bin` first in PATH, and shell integration (plan 115; zsh via `ZDOTDIR`, bash via `--init-file`, fish via vendor conf in `XDG_DATA_DIRS`). It also runs the central WS, loopback gateway, local authorization, git/exec/fs, Device RPC, native helper ownership, checkpoints, the executor host, and release download/verification; it reports `ready` to the launcher and asks it to switch after installing a verified release.

A separate Go `coflux-transport` executable embeds pinned Tailcat/Tailscale networking. Release artifacts and Desktop bundles include this companion; paired updates verify and publish runtime/helper together, then retain the previous immutable pair for rollback. Released runtimes validate the local helper handshake before probation succeeds. Networking starts automatically after control authentication. The helper owns no PTYs or business authority, needs no installed Go runtime, and communicates only through inherited stdio with its runtime or Electron-main owner. See [Native Tailcat transport](tailcat-transport.md) for the pinned build, bootstrap requirement, and delivery contract.

Inside the runtime, sessiond and the core exchange length-prefixed records over bounded in-process channels (no UDS): kind 1 is a session-dirty notification, kinds 2/3 stay reserved and rejected, kind 5 is a transport-neutral DeviceEnvelope. Host capabilities the runtime advertises to the centre (`runtime_launcher_v1`, `transport_pair_v1`, `desktop_managed`) come from launcher-provided environment, never from its own code.

A runtime restart leaves ptyd intact. The new runtime restores sessiond from ptyd, then transports and derived caches through resync/catalog.

## 5. DeviceTransport

Tailcat/Tailscale supplies the default remote network stack through the private
`coflux-transport` Go companion. Coflux owns account/device authorization,
per-channel scopes, DeviceEnvelope routing, and PTY lifecycle. Stock self-hosted
DERP supplies fallback forwarding; upstream networking chooses direct peers when
available. The custom relay binary, WebRTC signaling, ICE configuration, and
fragmentation code have been retired.

### 5.1 Local loopback

Desktop can connect directly to `ws://127.0.0.1:8788`. Initial pairing installs a
persistent Origin-bound grant through authenticated central control. The local
provider retains identity and grants; the gateway validates signatures, nonces,
expiry, and exact Origins. Desktop main uses `https://desktop.coflux.dev` for
both control and gateway handshakes. Cached local session read/control can
survive center outages; RPC/lifecycle requires an online lease. PTYs in ptyd
remain independent of runtime and transport replacement.

### 5.2 Native remote channels and self-hosted DERP

The runtime owns one serving helper per authenticated control epoch; Desktop main
owns a client helper with at most 16 demanded device backends. Helpers use
inherited private stdio, never a public proxy. Central grants bind account,
device, client instance, generation, scopes, node key, and a 30-second pending
expiry. The runtime issues a nonce and consumes a single-use HMAC proof. Session
read/control and RPC/lifecycle use separate grants and lanes.

Endpoint replacement sends `deviceTailcatClosed` over central control, cancelling
only the matching pending/live channel. Client control loss preserves already
open session lanes for at most 15 seconds and immediately retires elevated
lanes. Runtime control loss immediately retires its serving helper and authority.
Neither depends on observing a remote TCP FIN, and neither terminates PTYs.

The server supplies 1–8 private regions through `COFLUX_DERP_REGIONS`. Both ends
of each connection use the runtime's selected region. The runtime probes stock
`/derp/probe`; three failures trigger helper replacement and central rotation
to the next configured region. A client failed-dial report can nudge an owned
pending channel's health check without rotating a healthy endpoint. See the
[native transport contract](tailcat-transport.md) for probe timings and grants,
and [deployment](deployment.md#derp-and-stun) for the production region and its admission.

Control protocol version 2 is the compatibility floor for clients and runtimes;
newer compatible versions are accepted. DeviceEnvelope remains version 1. Swift
and iOS reach remote devices over the same native transport, with the Go client
linked into the app as a c-archive rather than spawned as a helper. Frozen
browser clients cannot use the removed remote protocol and require the current
Desktop client.

### 5.3 Ordering, deduplication, and backpressure

- Input includes `holderEpoch + inputSeq`. Sessiond applies it sequentially, returns cumulative ACKs for duplicates, and never skips gaps.
- Client clears input only through cumulative `PtyInputAck.appliedThroughSeq`. After lost ACKs, it resends in original order over the replacement transport.
- Deduplication is not generic exactly-once across arbitrary failures. Its boundary is the ledger-owning authority: sessiond deduplicates PTY input across local/native channels and across a runtime replacement (ptyd keeps the cursors), while the session create/stop ledger and every other mutation—project/worktree/exec/fs—deduplicate only within the current runtime process and reset on a runtime update (accepted, plan 20261002-runtime-launcher-merge). After replacement, the same operation ID cannot be relied upon to prevent repeated external effects.
- `execRun` may have started or completed an external command before a runtime crash prevented result recording. The outcome is unknown: callers must not automatically retry non-idempotent commands or claim exactly-once execution.
- `fs.write` to a stable path fully overwrites contents. Retrying identical path/data after an unknown outcome converges to the same content: outcome idempotency, not exactly one execution.
- Worktree operations can define dedicated probing/recovery using stable paths and Git state. Such semantics belong to each operation, not the generic ledger.
- Output has monotonic sequence numbers. Gaps trigger reattach/snapshot, never silent concatenation across missing output.
- Channels have record/byte limits and a separate priority gap slot. Only the latest checkpoint per session is retained; a slow/disconnected center cannot backlog PTYs.

## 6. Attach and state recovery

Attach checks holder, resizes, snapshots, and establishes subscription under the session mutex:

```text
DeviceSessionAttach(resumeFromSeq?, clientInstanceId, generation)
  ├─ contiguous recovery possible: DeviceSessionAttached + replay delta
  └─ insufficient history / first attach: DeviceSessionAttached(ansiSnapshot, snapshotSeq)
       accept subsequent DevicePtyOutput only fromSeq = snapshotSeq + 1
```

Snapshots reconstruct current sessiond VT/history as ANSI; they are not raw-byte replay. The unit tests in `crates/runtime/src/sessiond.rs` feed the same output to a reference libghostty terminal, replay the snapshot into a fresh one, then compare rows, cells, cursor, pen, modes, and keyboard state.

Fidelity contract:

| Guaranteed recovery | Explicitly not guaranteed |
|---|---|
| Wide/combining Unicode, complete logical-line history, wrapping | sixel/kitty/iTerm images |
| Cursor position, visibility, and shape | Cursor color |
| Normal/alternate screens, scrolling region | Title/icon name (the title travels separately as session metadata) |
| Application cursor/keypad, bracketed paste, focus/mouse/kitty keyboard state | Palette and default colors |
| 16/256/RGB colors, bold/dim/italic/inverse/blink/strike/invisible, underline variants, OSC 8 links | Working directory (OSC 7) |

An exclusion means metadata or modes may be lost after attach, not that the escape sequence crashes the session.

## 7. Central control plane and checkpoints

The center persists Account → Device → Project → Workspace → Task metadata and handles login, device authorization, task creation, worktrees, port previews, upgrades, and prepared operations. Sessions themselves are not persisted.

The runtime requests a current snapshot for a dirty session once its output has been quiet for three seconds, or after 30 seconds of continuous output, and reports through an independent coalescing outbox; title and command state are reported on change, at most once per second per session. Server retains only the latest `snapshotSeq/capturedAt/cols/rows/ansiSnapshot` per session, capped at 512 KiB:

- Offline daemons can still show their latest screen.
- Checkpoints cannot grant holder, clear input queues, or bypass live attach.
- Older/duplicate sequences are discarded; mismatched task/session ownership is rejected.

The former server xterm live mirror, raw `ptyOutput/ptyReplay`, `TaskAttach/TaskDetached`, and server-routed exec/fs protocol were removed. Their protobuf names/numbers are permanently `reserved`.

### 7.1 Server-initiated prepared execution (plan 091)

Prepared operations originally had one initiator: the client. The center persists a prepared operation, installs its template on the daemon over control WS, waits for installation confirmation, hands the frame to the client, and the client delivers it through Device channel. The daemon verifies frame/template equality, executes, and returns `DeviceOperationReport` for central reconciliation.

Plan 091 also permits the center/account CLI to initiate. Only the execution trigger and result recipient differ; persistence, validation, reconciliation, and broadcasts are shared:

```text
Account CLI ──▶ Hub operations (admission transaction + prepare(metadata.initiator = "server"))
   │              │ installed / restore→installed
   │              └── control WS ──▶ PreparedDeviceOperationExecute{operation_id}
   │                                 runtime: installed local template → Principal::Server
   │                                 synthetic channel __coflux-server-<operation_id>
   │                                 → same dispatch as client
   │              ◀── control WS ── DeviceOperationReport → same transaction/broadcast
   └── bounded completion Deferred by operationId/taskId ──▶ result or readable error
```

- **No virtual transport channels**: data still avoids central control WS, and the center holds no channel state. Only per-operation control messages are added. Synthetic channels do not enter the runtime's channels table; responses to them are discarded by existing logic. Only OperationAck/Error reaches the center through reports.
- **Idempotency**: central restore after server restart/daemon reconnect reinstalls templates and executes again. Already-executed operation IDs resend the previous report; in-flight ones are ignored, preventing duplicate worktree/session creation within the applicable ledger lifetime.
- **Command terminals**: a terminal is always the workspace's default login shell; `DeviceSessionCreate.shell` and `command` stay empty. The center sends the command separately as `ServerTerminalRun`, and the runtime types it once the shell has drawn its prompt.
- **Direct reads/writes**: `ServerAgentRequest/Result`, each with a oneof, carries actions without persistent business-data effects: read live snapshots (falling back to central checkpoints for exited terminals and offline devices), send input through `agent_send_input`, type a command into a terminal and wait for it, and run a one-shot command outside any terminal. Human holders cause rejection; holder/input_seq/attach semantics remain unchanged. Stop reuses `sessionClose`.
- **Capability gates**: daemon authentication/enrollment advertises `capabilities`, including `prepared_execute` and `terminal_io`. Center checks names, not versions. Missing capabilities cause write tools to return a daemon-upgrade-required error **before prepare**, avoiding installed records old runtimes can never trigger. Older runtimes silently discard unknown ServerToDaemon payloads, so timeout is insufficient.
- **Bounded waits**: create/delete wait 30 seconds; `terminal wait` is capped at 600 seconds. Expiry returns submitted/current status rather than hanging. Daemon disconnect/replacement/revocation, task deletion, and center shutdown awaken waiters with readable errors.

Future server-driven daemon actions should use prepare + Execute + reconciliation. Reserve direct messages for actions without persistent business-data effects.

## 8. Lifecycle and failure semantics

| Failure | Behavior |
|---|---|
| Brief `/client` control outage | Cached direct continues. Existing native remote session lanes survive up to 15 seconds and reuse same-credential `authOk`; online leases, elevated lanes, new rendezvous, and business orchestration stop immediately. Timeout/hard revoke closes remote lanes. |
| Runtime `/daemon` control outage | Close native remote channels immediately; ptyd/PTYs survive and channels rebuild after control recovery. |
| Direct failure/permission denial | Use native remote transport while retrying local loopback; do not misreport the daemon offline. |
| Native peer traversal failure/interruption | Upstream Tailcat uses DERP fallback; the owner monitors application liveness and reconnects with bounded backoff. |
| Center failure | Established loopback direct continues catalog/attach/input/resize/stop. No new native remote channels while center is offline because rendezvous requires it. Existing remote channels follow the two independent control-connection rules above. |
| Runtime restart or update | ptyd/PTYs survive; sessiond is rebuilt from ptyd (brief pause, holders reset); generation increments and channels/catalog rebuild. |
| Server restart | Reconcile Postgres metadata with daemon catalogs/checkpoints; preserve unknown orphans. |
| Slow center | Checkpoints may lag or be discarded; local PTYS/direct channels continue. |
| ptyd/OS restart | Live-process recovery is not guaranteed and is outside V1. |

Task creation and first session creation require central orchestration. Local stop is a sessiond fact; central task deletion is separate business metadata. Stop succeeds with the center unreachable, and exit tombstones reconcile after reconnect. Permanent task deletion is a separate action after control-plane recovery.

## 9. Port previews

The runtime detects only LISTEN ports within PTY process trees and reports them so the center can generate `<shortId>-<proxyHost>`. Without a gate cookie, preview domains return 302 to the server-rendered `<publicUrl>/proxy-auth?to=` page (plan 107). After short-lived page-session login, server issues a one-time authorization code and redirects back to the preview-domain callback, which sets an account cookie before proxying. HTTP/SSE/WebSocket use `ProxyData` tunnels. This remote-port traffic explicitly traverses the center, outside the local-first terminal/RPC hot path.

## 10. Authentication and security boundaries

- Daemons exchange one-time browser authorization, or a join key, for server-issued per-device credentials; server stores only token SHA-256 hashes.
- Server-issued client-session tokens bind accounts. All control, rendezvous, checkpoint, and proxy operations validate account/daemon ownership.
- Loopback identity/grant stores and daemon credentials live under `COFLUX_HOME` with mode `0600`. `cofluxd doctor` exposes no private keys, grant IDs, tokens, or credential contents.
- The runtime resolves exec/fs roots from center-synchronized workspace IDs with realpath anchoring; it does not trust client-reported cwd.
- The trust model is still one user's own machines; coflux is not a multitenant code-execution sandbox.

## 11. Diagnostics and release evidence

`cofluxd doctor` reports separately:

1. Central DNS, TCP, TLS, and WebSocket.
2. Gateway binding.
3. Persistent grant/Origin counts.
4. Host-side loopback WebSocket reachability.
5. Daemon-to-center connection state.

Local failure means direct is degraded while native remote transport remains available. Central failure with healthy local state explicitly reports cached-direct availability.

Reproducible benchmark on 2026-07-25: Apple M1 Pro, `a3592ff` debug daemon, default 2,000 history lines, maximum snapshot 98,939 bytes; Node v26.3.0 and `@xterm/headless` 6 without DOM rendering; 20 warmups, 100 samples, `performance.now()`:

| Metric | p95 | Release gate |
|---|---:|---:|
| Cached-direct PTY echo | 0.589 ms | < 20 ms |
| Device attach + fresh xterm 6 parsing to usable screen | 64.820 ms | < 100 ms |
| Relay-frame increase on timed direct path | 0 | = 0 |

Since plan 043 removed relay frames from central control WS, the last metric observes bidirectional relay-transport frame counts through `relayFrameSnapshot` in the local-first benchmark (removed 2026-09-13; see Git history). Its meaning is unchanged: zero relay involvement in the timed direct hot path.

A second run on `a89476b`, also 2026-07-25, measured echo p95 0.771ms, attach p95 59.838ms, and zero central-frame increase; all SLOs still passed within normal sampling variation.

The original physical-browser matrix covered current macOS Chrome, Safari, and Firefox for cached direct, initial relay+pair, permission denial, fallback/promotion, worker restart, and server outage. The 2026-07-25 decision narrowed blocking coverage to Chrome:

| Browser | Version | Result |
|---|---|---|
| Chrome stable | Local Chrome 150.0.7871.187, real instance through CDP, not headless shell | PASS, all six scenarios; three UI/reconciliation defects found below |
| Safari stable | Local Safari 27.0, macOS 27.0 build 26A5378n | Not tested this round per 2026-07-25 decision; automation requires enabling Develop → Allow JavaScript from Apple Events or `safaridriver --enable` |
| Firefox stable | Not installed | Not tested this round per 2026-07-25 decision |

Local-first direct behavior on Safari/Firefox remains unverified, including loopback WebSockets and LNA/permission behavior. This table does not establish cross-browser support. Restoring three-browser coverage requires all six scenarios with recorded versions/results.

Physical Chrome 150 results on 2026-07-25 used Vite 5273, server 8787, `.coflux-dev` daemon, and gateway 8788. Transport mode came from sidebar device-row `title`; lsof confirmed Chrome↔worker loopback TCP; an append-only file counted input effects. The translated observations below retain the original measurements:

| Scenario | Observation |
|---|---|
| Cached direct | Device row reported same-machine direct device data; Chrome PID↔`coflux-worker` had ESTABLISHED TCP at `127.0.0.1:8788`; input effect occurred exactly once. |
| First uncached relay+pair | After clearing IndexedDB: probing at 341ms, central opaque relay at 425ms, local direct at 525ms as background pairing completed. |
| Loopback denied | Injected WebSocket `SecurityError` for `:8788`: immediate relay with denial detail, no loopback TCP; attach/input/resize worked over relay (36×132 → 37×118). |
| Real relay fallback | Occupied gateway ports on both `127.0.0.1` and `::1`, forcing worker bind failure: relay at 328ms. Releasing ports allowed automatic bind retry. |
| Worker restart | `kill -9` worker while supervisor lived: gateway closed → probing → direct recovery in 591ms. PTY PID unchanged, history complete, no duplicate input. |
| Server outage | `kill -9` server: detail reported center offline with local session read/control available; direct persisted. List/attach with full snapshot/input/resize (37×118 → 39×160)/stop with actual PTY exit all worked. Banner disappeared after center restart. |

The same run exposed three defects beyond wire-only black-box tests, which do not render DOM. All were fixed and physically reverified:

1. The offline banner at `fixed top-0 h-7` covered terminal tabs at y=4..32; `elementFromPoint` hit the banner, preventing tab/close-button clicks despite offline attach/stop support. Fix: add root `pt-7` while disconnected; ResizeObserver refits terminals. Recheck: tabs moved to y=32 with the banner present, and all four hit tests reached their tabs.
2. `closeTask()` aborted on `stopSession` errors without deleting catalog tasks, leaving unclosable tasks after daemon/supervisor restart when PTYs were gone. Router failed to reject holder waits on `session_not_found`, causing an uninformative timeout. Fix: reject immediately with that code (regression in `device-router.test.ts`) and let `closeTask` continue task deletion. Physical recheck removed all zombie tabs.
3. The same function silently skipped `taskRemove` while `controlAuthenticated` was false, without retry. Fix: record offline deletions and replay sequentially after `authOk`; logout clears them to prevent cross-account deletion. Recheck: closing during outage immediately exited the PTY but temporarily retained the tab; center restart removed it automatically.

Known minor issues, unfixed: transport detail can retain the center-offline/local-read-control-available message after recovery because it is not republished, though direct works. A cached grant with a stale gateway port is not refreshed; direct returns only when gateway uses that stored port again. The fixed default port makes this uncommon.

Playwright simulation cannot replace these results: all six scenarios ran against real Chrome, daemon, and server processes.

## 12. Repository structure and verification

```text
apps/server          Central control / native rendezvous / checkpoints / Postgres
apps/desktop         Sole frontend/default target: Electron main + React/xterm renderer (src/renderer), direct enabled
apps/ios             SwiftUI + SwiftTerm; in-process native transport, connect-only
packages/core        Shared TS infrastructure such as logging
packages/client      Control store + DeviceRouter
packages/protocol    TS protobuf bindings
packages/swift-client Swift protobuf, client core, Apple-platform transports
packages/cli         Headless cofluxd host management + coflux account/local/remote operations
crates/protocol      Rust protobuf, record framing, ptyd and launcher channel contracts
crates/ptyd          PTY custody
crates/launcher      Runtime version pointer, probation, rollback, runtime.sock
crates/runtime       sessiond + gateway, native helper ownership, RPC, checkpoints, release download/verify
transport/tailcat    Pinned native helper; self-hosted stock DERP supplies fallback
tests                Real-process WebSocket black-box harness
```

`proto/` is the protocol source of truth, generating TS/Rust/Swift through Buf. Automated release gates include Buf lint/breaking/codegen, the TS client state machine, server/desktop type checks, desktop lint/tests/build, the native transport, native grant and sign-in tests, Rust tests/build, the `coflux-screen` build and tests, the trimmed black-box suite, and `git diff --check`. Everything else is accepted by hand. Black-box tests use only temporary `COFLUX_HOME`, ports, databases, and process groups, never real daemons.
