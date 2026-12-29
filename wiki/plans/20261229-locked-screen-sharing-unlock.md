# Plan 20261229-locked-screen-sharing-unlock: Another Mac's screen opens in macOS Screen Sharing, locked or not

> Three parts for three readers. The Record says why and stays true after the
> code moves on. The Execution brief is the only part a delegated executor
> receives. Verification is the orchestrator's. At close, `dev:execute-plan`
> appends an Outcome and updates `wiki/plans/README.md`.
>
> Drift check: `git diff --stat d3ab8a66..HEAD -- apps/desktop/src/main/index.ts apps/desktop/src/main/screen-host.ts apps/desktop/src/main/loopback-tunnel.ts apps/desktop/src/main/browser-proxy.ts apps/desktop/src/shared/ipc.ts apps/desktop/src/shared/desktop-bridge.ts apps/desktop/src/preload/index.ts apps/desktop/src/renderer/components/workbench/screen-view.tsx native/screen/Sources/CofluxScreenCore/Permissions.swift native/screen/Sources/CofluxScreenCore/ScreenHelper.swift docs/remote-screen.md`

## Status

- Priority: P2
- Effort: S
- Risk: MED — a new local TCP listener in the desktop main process that forwards into a remote device's loopback
- Depends on: none
- Category: feature
- Execution: self — from the departure check
- Stop after: implementation — from the departure check (plain autopilot)
- Plan review: none — from the departure check
- Workspace: isolated — moved off the main worktree; the branch starts at `origin/main` because local `main` was behind it with nothing unpushed
- Planned at: `d3ab8a66`, 2026-12-29

## Record

### Requirement

**Revised on 2026-12-29, after the user's first two-Mac test** (M3; the rest of this section is the requirement as first planned). Screen Sharing over Coflux's tunnel already does what the user wants from a remote screen, so it is no longer only the way to unlock: every 「屏幕」 entry opens it, locked or not. The embedded screen stays for now as a fallback in the device's context menu. Removing it is a separate step, taken only once the user has used Screen Sharing from outside the local network for some days and is satisfied.

When the remote Mac's login session is locked, the Coflux screen shows 「需要在那台 Mac 上解锁」 and nothing can be done from the controlling Mac. The power assertions keep a connected Mac from locking by itself, but a Mac that locked before the connection, or was locked by hand, is out of reach. The user noticed that Codex keeps working on a locked Mac and wants to reach their own.

This was planned and implemented on 2026-10-17 (PR #113) and closed unmerged on 2026-11-11, only because nobody had checked its premise on real machines. This plan brings that work to the current main.

Product conclusions (confirmed by the user on 2026-10-17, reaffirmed on 2026-12-29):

- **Form**: a button in the locked state that opens Apple's Screen Sharing on that Mac through Coflux's device tunnel. Coflux does not unlock anything and never sees, asks for or stores a password.
- **Flow**: the locked overlay says 「远端已锁定」, one line on unlocking through macOS Screen Sharing and the picture resuming by itself, and the primary button 「用 macOS 屏幕共享解锁」. A click shows 「正在打开屏幕共享…」 while the remote is checked, then Apple's window opens and the overlay hints that it can be closed after unlocking. After the unlock the Coflux picture resumes without a reconnect.
- **Failures**, inline under the button, which stays usable: Screen Sharing is off on that Mac → where to turn it on; the device cannot be reached; the device's coflux is too old. Closing Apple's window without unlocking changes nothing.
- **Non-goals**: Coflux performing the unlock, opening Apple's window by itself, turning Screen Sharing on remotely, hiding the remote's physical displays, a sleeping Mac, FileVault pre-boot or the login window after a reboot, iOS.

**Premise**: Apple's Screen Sharing accepts `vnc://127.0.0.1:<port>` forwarded to another Mac's 5900, shows its locked session and unlocks it, and the Coflux picture then resumes. Public guides describe the same shape through an SSH tunnel (MacStadium's documentation recommends it; an older guide describes unlocking the lock screen over it), and on 2026-12-29 the controlled Mac "Bytedance Work" answers on 5900 with Apple's banner. The unlock itself over Coflux's tunnel is checked by the user before the merge.

### Decisions & tradeoffs

- **D1 Hand the unlock to Apple's Screen Sharing**. Rejected: an authorization plug-in as Codex installs — it temporarily unlocks the Mac for its own tasks, needs an administrator install in the login path plus covering displays, blocking local input and relocking, and would let anyone holding the Coflux account into the desktop without the Mac's password; borrowing Codex's plug-in — OpenAI documents that other apps cannot use it. Based on: the user's choice on 2026-10-17 and 2026-12-29; https://learn.chatgpt.com/docs/computer-use.
- **D2 Reuse #113's implementation**: its two feature commits are carried over with their authorship, then corrected. Rejected: writing it again — `screen-host.ts`, `loopback-tunnel.ts` and `screen-view.tsx` have not changed since. Based on: `git merge-tree` against main conflicts only in `wiki/plans/README.md`.
- **D3 Desktop only, over the existing loopback tunnel** (`LoopbackTunnels.connect(daemonId, port)`, `apps/desktop/src/main/loopback-tunnel.ts:546`). Rejected: a device payload or a helper-side bridge — the tunnel already reaches any loopback port of the device under the same scope.
- **D4 The page sends only a device id**; port 5900 and the `vnc:` URL are fixed in main, and `openExternalIfHttp` keeps allowing http(s) only. Rejected: a port or URL from the page — it would become a way to forward anything or open any scheme.
- **D5 Probe first, then open**: main opens one tunnel connection to 5900, maps the failure (`refused`, `unsupported`, `offline`) to the page's copy, and discards the connection. Rejected: letting Apple's window fail — its error does not say where to turn the feature on.
- **D6 A listener on `127.0.0.1`, at most one per device, on a port derived from the device id**, any free port when that one is taken. It closes after 10 minutes without a connection and on quit; no embedded session or page reload owns it. Rejected: an OS-chosen port, as first planned — Apple's app saves a password per address, so a random port would ask every time, and a reused one could offer one Mac's password to another; the 60 s idle close and the teardown with the screen session — they fitted an unlock, not a working session that must survive ⌘R and a dropped tunnel; a wider bind — the listener has no authentication of its own, and the remote's macOS account is what protects it; port 5900 — that is this Mac's own Screen Sharing. (revised with M3)
- **D7 (withdrawn with M3: no session teardown is left to race with) A teardown is final for whatever was in flight**: a probe or a listener still being set up when the session closes neither leaves a listener behind nor opens Apple's window, and a torn-down forward schedules no more timers. Rejected: leaving the two leftovers #113 recorded to the 60 s idle close — the second one can open Apple's window after the user disconnected. (decided while planning)

- **D8 Every entry opens Screen Sharing**: the dock button, the device page, ⌘P and the device's context menu. Rejected: a second button beside the embedded screen — two ways to the same screen, and the user no longer wants the embedded one. Based on: the user on 2026-12-29.
- **D9 Offered for every other Mac of the account, by platform**. Rejected: gating on `screen_v1` — it says that Coflux's own helper runs there, which Screen Sharing does not need, and it is missing on Macs where Screen Sharing works; gating on a probe — it would open a tunnel to every device only to draw a button. (decided while implementing)
- **D10 The embedded screen stays, reachable from the device's context menu only**. Rejected: deleting it now — the user has tried Screen Sharing only with both Macs on one network. Based on: the user on 2026-12-29.

### Discussion log

- 2026-10-17 (PR #113): the user asked for Codex-style use of a locked Mac; offered an authorization plug-in or the Screen Sharing handoff, chose the **handoff** and confirmed the product conclusions above.
- 2026-12-29: the user asked again why Codex works on a locked Mac. The research showed that Codex unlocks temporarily through an authorization plug-in; the recommendation was to revive #113. The user: 「按照你的建议重新实现吧」.
- Departure check — direction, offered "both", "only the unlock", "only the capability bug" (`20261229-screen-capability-after-replacement`): **both**, as two PRs; this one is merged only after the user has unlocked a locked Mac with it. Execution, offered self / sonnet / opus / fable: **self**. Autopilot, offered plain or with a plan audit: **plain**.
- After the first two-Mac test on 2026-12-29 the user: 「屏幕共享好像已经能满足我的诉求了, 那我们也不用搞什么内嵌」. Proposed in two steps — now, every entry opens Screen Sharing and the embedded screen stays; later, after some days of use from outside the local network, the embedded screen is deleted. The user: 「可以」.
- During planning the user turned Screen Sharing on at Bytedance Work, a company-managed Mac; it answers on 5900, so its management does not block the feature.

### Maintenance notes

- The listener exposes the remote's Screen Sharing, still behind its macOS account, to local processes on the controlling Mac while it is open. Do not bind wider without revisiting D6.
- Deleting the embedded screen would make PR #162 (its helper after a replacement) unnecessary.
- Hiding the remote's physical displays while it is unlocked is a separate piece of work.

## Execution brief

> Written for `self` at `d3ab8a66`. Implement the tasks in order. Decide only
> what Your call leaves to you; on anything else that is unclear, stop and
> report.

### Goal

Bring PR #113 (`origin/dev/20261017-locked-screen-sharing-unlock`) to the current main and close its two teardown gaps. The main process owns the probe, the listener and opening Apple's app; the page calls one bridge method with a device id and shows copy. UI copy in Chinese like the rest of the screen view; comments and docs in English.

### Milestone 1: The locked overlay hands the unlock to macOS Screen Sharing

Depends on: none. One package; M2 follows it.

#### T1 · #113's feature is on this branch

- Where: commits `bcc14311` and `a7270148`
- Change: carry both over with their authorship; leave the branch's two plan-only commits behind.
- After: `screen-sharing-forward.ts` exists and `screen-host.ts` owns it; `screenSharingOpen` is in `ipc.ts`, `desktop-bridge.ts` and the preload; the IPC handler checks `allowed(event)` and the device id like `screenOpen`; the `locked` case of `StateOverlay` shows the button, its progress, the three errors and the hint; `docs/remote-screen.md` describes the handoff. (D2–D6)
- Don't: restore the 2026-10-17 plan file; references to it point to this plan.

### Milestone 2: A teardown leaves nothing behind

Depends on: Milestone 1

#### T2 · Nothing in flight survives a teardown

- Where: `apps/desktop/src/main/screen-sharing-forward.ts` — `armIdle`, `listen`, `forwardFor`, `open`, `closeDevice`, `dispose`
- Change: make a teardown cancel the device's probe and pending listener, and make a destroyed forward inert.
- After: `closeDevice` or `dispose` during the probe or the listener's setup → no listener stays open, `openUrl` is not called, and `open` resolves `{ ok: false, reason: "offline" }`. Sockets closing after a teardown schedule no timer. A later `open` for the same device works, also after `dispose`, because ⌘R disposes and the page goes on. (D7)
- Don't: let the idle close touch live connections (D6).

#### T3 · Tests for the teardown

- Where: a new `apps/desktop/src/main/screen-sharing-forward.test.ts`
- Change: drive `createScreenSharingForward` with fake `connect` and `openUrl`.
- After: teardown during the probe → `openUrl` never called; teardown right after the probe resolves, while the listener is being set up → never called and no listener left; a later `open` → called once with `vnc://127.0.0.1:<port>`; a `TunnelError("refused")` probe → `{ ok: false, reason: "refused" }`. These are timing cases that using the product would not show.

### Milestone 3: Every entry opens macOS Screen Sharing

Depends on: Milestone 1. Added after the walkthrough; replaces Milestone 2, whose teardown no longer exists.

#### T4 · The forward belongs to the app

- Where: `apps/desktop/src/main/{index,screen-host,screen-sharing-forward,screen-sharing-ipc}.ts` and the forward's test
- Change: take the forward out of the screen host.
- After: `screen-host.ts` is as on main; a page reload or a closed embedded session leaves the listener alone; a second open reuses the device's port; a taken port falls back to a free one; quitting closes everything. (D6)

#### T5 · The entries

- Where: `workbench.tsx`, `sidebar.tsx`, `screen-view.tsx`, `command-palette*.ts*`, a new `screen-sharing.ts` for the shared copy and call
- Change: 「打开屏幕」 calls `screenSharingOpen`; the old behaviour moves behind 「打开内嵌屏幕（旧）」.
- After: the entries appear for every other Mac; the button shows progress while the remote is probed; a failure is an error toast naming the device; the locked overlay uses the same call and copy. (D8–D10)

### Your call

How cancellation is expressed; small wording fixes in the carried-over comments and copy.

### Landmines

- `server.listen(0)` without a host binds every interface.
- The probe stream needs an `error` listener before it is destroyed, or main crashes on it.
- The tunnel lane allows 64 connections (`LANE_CONNECTION_LIMIT`, `loopback-tunnel.ts:40`), shared with the browser: every tunnel stream closes with its socket.

### Scope

In scope:
- `apps/desktop/src/main/{browser-proxy,index,screen-host,screen-sharing-forward,screen-sharing-forward.test,screen-sharing-ipc}.ts`
- `apps/desktop/src/shared/{ipc,desktop-bridge}.ts`, `apps/desktop/src/preload/index.ts`
- `apps/desktop/src/renderer/components/workbench/screen-view.tsx` — the locked state only
- `apps/desktop/src/renderer/components/workbench/{workbench,sidebar,command-palette}.tsx`, `command-palette-data.ts`, `screen-sharing.ts` — M3
- `docs/remote-screen.md`

Out of scope:
- `proto/`, `crates/`, `packages/`, `native/screen`, `apps/server`, `apps/ios` — no remote-side or contract change
- `openExternalIfHttp` — stays http(s) only (D4)

### Stop and report if

- A carried-over commit conflicts outside `docs/` and `wiki/`.
- A task needs a file outside the in-scope list.
- The user reports that Apple's Screen Sharing does not show or unlock the locked Mac, or that the Coflux picture does not resume.

## Verification

### Milestone validations

- Milestone 1: `pnpm -C apps/desktop typecheck` -> exit 0
- Milestone 2: `pnpm -C apps/desktop test` -> exit 0
- Milestone 3: typecheck, lint, tests and build -> exit 0

### Commands

| Purpose | Command | Expected result |
| --- | --- | --- |
| Install | `pnpm install --frozen-lockfile` | exit 0 |
| Typecheck | `pnpm -C apps/desktop typecheck` | exit 0 |
| Lint | `pnpm -C apps/desktop lint` | exit 0 |
| Unit tests | `pnpm -C apps/desktop test` | exit 0 |
| Build | `pnpm -C apps/desktop build` | exit 0 |
| Two-Mac walkthrough (acceptance, by the user) | a preview on Home that can reach remote devices (see the Outcome) | 「打开屏幕」 opens Bytedance Work in Screen Sharing, locked and unlocked; a saved password is not asked for again; it also works with the Macs on different networks |

### Done criteria

- [ ] All listed commands pass; the walkthrough is done by the user before the merge.
- [ ] Every task's `After` state holds.
- [ ] The page sends only a device id; port and URL are fixed in main; the listener binds `127.0.0.1`.
- [ ] 「不支持远程解锁」 is gone from the UI.
- [ ] Implementation follows every entry in Decisions & tradeoffs.
- [ ] No out-of-scope files changed.
- [ ] The Outcome is appended and `wiki/plans/README.md` status is updated.

### Merge and deploy

- **Do not merge before the two-Mac walkthrough has passed.** #113 was closed for lack of exactly this check.
- Desktop only: ships with the next `v*` release; no centre deployment. The controlled Mac needs no update as long as its runtime serves the loopback tunnel (v2.6.0 or later).
- Release notes: the controlled Mac needs Screen Sharing turned on (System Settings → General → Sharing).
- Supersedes PR #113.

## Outcome

- Status: COMPLETE — 2026-12-29. Merged as PR #163 and released in 2.33.0 on the user's word.
- Mode: self
- Commits: from `4322986b` to the branch tip
- Checks: typecheck, lint, 626/626 tests and the build pass.
- First walkthrough (M1 and M2), 2026-12-29: the user opened Bytedance Work in Screen Sharing through the preview from Home, with both Macs on one local network, and changed the direction to M3.
- Deviations: the plan named `pnpm dev:desktop:prod` for the walkthrough, but a dev build ships no transport helper and reaches only its own Mac. The preview was started with an uncommitted edit of `index.ts` that points the native transport at the installed app's `coflux-transport`, reverted once the preview had been built. It stages no daemon, so no second device is registered.
- Second walkthrough (M3), 2026-12-29: the user opened Bytedance Work and Apple's app saved the password under `127.0.0.1:43048`, the device's own port. Bytedance Work then moved to a phone hotspot: the live connection stalled for about 4 s and went on, and new connections through the forward were answered in about 45 ms. Working in the picture across networks was not confirmed.
- Follow-ups: after a network change or a wake the remote's runtime took 81 s and 48 s to reach the centre again, and shows as offline meanwhile; fixed in PR #164, released in 2.33.1. Found on the way and left alone: after a password sign-in remote devices show as offline until ⌘R. Later, on the user's word: delete the embedded screen.
