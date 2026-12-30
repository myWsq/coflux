# Plan 20261229-screen-capability-after-replacement: A Mac still offers its screen after an update replaces the screen helper

> Three parts for three readers. The Record says why and stays true after the
> code moves on. The Execution brief is the only part a delegated executor
> receives. Verification is the orchestrator's. At close, `dev:execute-plan`
> appends an Outcome and updates `wiki/plans/README.md`.
>
> Drift check: `git diff --stat d3ab8a66..HEAD -- crates/runtime/src/screen.rs crates/runtime/src/main.rs`

## Status

- Priority: P1
- Effort: S
- Risk: LOW
- Depends on: none
- Category: bug
- Execution: self — from the departure check
- Stop after: implementation — from the departure check (plain autopilot)
- Plan review: none — from the departure check
- Workspace: isolated — moved off the main worktree; the branch starts at `origin/main` because local `main` was behind it with nothing unpushed
- Planned at: `d3ab8a66`, 2026-12-29

## Record

### Requirement

After Coflux Desktop updated to v2.32.0, the Mac "Home" stopped offering 「屏幕」 to the account's other devices although its screen helper was running and healthy. The runtime log shows why:

```
22:31:59.582  [screen] helper v2.31.1 answered but this runtime ships v2.32.0; replacing it with the shipped helper
22:31:59.626  [worker] connected to server
22:31:59.639  [worker] authenticated
22:32:00.199  [screen] helper v2.32.0 ready
```

The runtime declares its capabilities only when it authenticates. It authenticated 560 ms before the replacement helper was ready, so the server never learned `screen_v1`, and nothing announces it later until the server connection happens to drop. Every update that ships a new helper version can hit this, because the helper outlives the runtime on purpose.

Done means: when the runtime finds a stale helper at startup and replaces it, its first server handshake already carries `screen_v1`, within the startup wait that already exists.

### Decisions & tradeoffs

- **D1 The startup wait covers the replacement**: a stale helper that gave up its socket does not count as the settled first attempt; the attempt settles on the helper that replaces it, or on its failure. Rejected: announcing capabilities again when the helper becomes ready later — it needs a new daemon message, server handling and a centre deployment for a window the existing wait already covers; dropping the server connection to force a new handshake — it interrupts every other channel. Based on: `Bridge::run` calls `settle_first_attempt()` before it looks at the outcome (`crates/runtime/src/screen.rs`), and `main.rs` awaits `Bridge::start` before connecting.
- **D2 The bound stays `FIRST_HELLO_WAIT` (6 s) in total**: a helper that cannot be replaced in that time still lets the runtime connect without the capability. Rejected: a longer or separate bound for replacements — terminals and everything else wait on this at startup, and the observed replacement took 0.6 s. Based on: the constant's comment and the log above.
- **D3 One unit test of `Bridge::start` over a real socket**: it returns ready after replacing a stale helper. Rejected: no test — the break is silent on the Mac that has it (its own log says ready) and only shows as a missing button on another device. (decided while planning)

### Discussion log

- Found while researching the locked-screen question (2026-12-29): the device list lacked `screen_v1` for Home while its log said the helper was ready.
- Departure check — direction, offered "both", "only the locked-screen unlock", "only this bug": **both**, as two PRs, so that this fix does not wait for the unlock's manual check.
- Departure check — execution, offered self / sonnet / opus / fable: **self**. Autopilot, offered plain or with a plan audit: **plain**.

### Maintenance notes

- A helper that becomes ready after the 6 s bound, or that crashes and returns after the handshake, is still advertised only on the next server connection. That is the documented behaviour of `FIRST_HELLO_WAIT`, unchanged here.

## Execution brief

> Written for `self` at `d3ab8a66`. Implement the tasks in order. Decide only
> what Your call leaves to you; on anything else that is unclear, stop and
> report.

### Goal

`Bridge::start` in `crates/runtime/src/screen.rs` lets the runtime wait for the screen helper before it authenticates. Today a stale helper ends that wait before its replacement exists. Make the wait end with the replacement. Comments in English; the crate builds without warnings.

### Milestone 1: The first server handshake carries `screen_v1` after a helper replacement

Depends on: none. Single milestone.

#### T1 · A replaced helper does not settle the first attempt

- Where: `crates/runtime/src/screen.rs` — `Bridge::run`, the `let outcome = self.serve(...)` block and its `match outcome`
- Change: settle the first attempt on every outcome except the one that retries at once because the stale helper gave up its socket (the `continue` after `socket_gone`).
- After: stale helper gone → the wait goes on, and settles when the replacement's hello is acknowledged or its start fails. A stale helper that keeps its socket, a failed connection and a closed connection settle it as before. The comments on `start` and `FIRST_HELLO_WAIT` say what "settled" now means. (D1)
- Don't: change `FIRST_HELLO_WAIT` or `RETIRE_WAIT` (D2).

#### T2 · A test holds the behaviour

- Where: `crates/runtime/src/screen.rs` — `mod tests`, beside `a_helper_of_another_version_is_told_to_retire`
- Change: add a test that runs `Bridge::start` against a listener answering as an older version and going away once told to retire, with a replacement that answers as the expected version.
- After: `start` returns with `ready() == true`; the same test fails on the code before T1. It uses a temporary home, leaves no process or file behind, and does not depend on the built `coflux-screen`. (D3)

### Your call

How T1 is expressed, and how the test stands in for the replacement helper.

### Scope

In scope:
- `crates/runtime/src/screen.rs`

Out of scope:
- `crates/runtime/src/main.rs`, `proto/`, `apps/server` — no new announcement path (D1)
- `native/screen` — the helper behaves correctly

### Stop and report if

- A task's anchor is missing, or the code there differs from what the task describes.
- The test cannot be made to fail on the code before T1.

## Verification

### Milestone validations

- Milestone 1: `cargo test -p coflux-runtime screen::` -> all pass, and the new test fails with T1 reverted

### Commands

| Purpose | Command | Expected result |
| --- | --- | --- |
| Build | `cargo build -p coflux-runtime` | exit 0, no warnings |
| Screen tests | `cargo test -p coflux-runtime screen::` | exit 0 |
| Runtime tests | `cargo test -p coflux-runtime` with the `COFLUX_*` variables unset | exit 0 |

### Done criteria

- [ ] All listed commands pass.
- [ ] Every task's `After` state holds.
- [ ] The new test fails on the code before T1.
- [ ] Implementation follows every entry in Decisions & tradeoffs.
- [ ] No out-of-scope files changed.
- [ ] The Outcome is appended and `wiki/plans/README.md` status is updated.

### Merge and deploy

- Runtime change: ships with the next desktop/daemon release (`v*`); no centre deployment, no protocol change.
- The fix acts in the runtime that starts after the update, so the release that carries it is also the first update that benefits.
- Until then, an affected Mac recovers when its server connection is re-established, for example by restarting Coflux.

## Outcome

- Status: COMPLETE — 2026-12-29
- Mode: self
- Commits: `1417f38d..27df9ad1`
- Deviations: none
- Follow-ups: none. The update itself (v2.32.0's helper replaced by the next version's) can only be observed when the next release installs; the test reproduces the same sequence over a real socket and failed before the fix.
