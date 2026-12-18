# Plan 20261218-agy-agent-integration: agy joins Claude and Codex as a managed agent host

> Three parts for three readers. The Record says why and stays true after the
> code moves on. The Execution brief is the only part a delegated executor
> receives. Verification is the orchestrator's. At close, `dev:execute-plan`
> appends an Outcome and updates `wiki/plans/README.md`.
>
> Drift check: `git diff --stat b79a3bbf..HEAD -- crates/cli/src/integration.rs crates/cli/src/main.rs crates/runtime/src/agents.rs crates/runtime/src/shell crates/runtime/src/shell_integration.rs apps/desktop/src/renderer/components/settings/agent-logos.tsx apps/desktop/src/renderer/components/workbench/agent-glyph.tsx apps/ios/Coflux/Views docs/agent-integration.md AGENTS.md`

## Status

- Priority: P2
- Effort: M
- Risk: MED
- Depends on: none
- Category: feature
- Execution: subagent(opus) — from the departure check
- Stop after: implementation — from the departure check (plain autopilot)
- Plan review: none — from the departure check; the audit was not offered because the orchestrator already runs on the top tier
- Workspace: isolated — planning started in the main worktree; work lives in `.claude/worktrees/20261218-agy-agent-integration` on `dev/20261218-agy-agent-integration`
- Planned at: `b79a3bbf`, 2026-12-18

## Record

### Requirement

The device-managed agent integration (`coflux agent run <host>`, reached through
the shell wrapper functions of a Coflux terminal) supports `claude` and `codex`.
`agy` (the Antigravity CLI, 1.6.0 on the owner's machine) is rejected at every
entry point, so an agy session in a Coflux terminal gets no `<coflux-session>`
block, no pointer to the Coflux skills, no pinned `coflux` CLI, and the clients
do not recognise its terminal as an agent terminal.

Once this is done:

- **Consumer**: the owner typing `agy` in a Coflux terminal — including through
  a self-referencing alias such as `alias agy='agy --dangerously-skip-permissions'`
  — and the agy agent running there.
- **Surface**: `coflux agent run agy -- [args]`; zsh, bash and fish wrapper
  functions for `agy`; `coflux agent status` reports agy runs; help and error
  text name agy next to claude and codex.
- **Delivery**: a managed stub plugin at `~/.gemini/config/plugins/coflux/`,
  ensured at each managed launch. It is visible in `agy plugin list` and stays
  silent in any agy that Coflux did not launch.
- **What the agent sees**: the same `<coflux-session>` block Claude and Codex
  get, at session start; the skills are reached through the absolute paths in
  that block and always belong to the pinned version; when the terminal's
  workspace changes, the next turn carries the new coordinates.
- **Failure and bypass**: when the stub cannot be written, or a directory of
  that name exists that Coflux did not write, the launcher prints an
  "integration unavailable" line and starts agy normally; a foreign directory is
  never overwritten. `COFLUX_AGENT_INTEGRATION=off`, `command agy`, and
  terminals outside Coflux get no injection.
- **Sidebar**: an agy terminal appears in 「当前」 with a dedicated agy mark on
  desktop and iOS; its turn state comes from agy's own OSC 7501 reports.
- **Not in this change**: agy in the desktop's new-tab agent catalog, the
  transcript reading view, dictation context, the `git worktree remove` guard,
  conversation-keyed restoration of `coflux workspace enter` (stays Codex-only),
  and an agy build of the marketplace plugin.
- **Observable when done**: start agy in a Coflux terminal and ask for its
  workspace — it answers with the coordinates and can use `coflux`;
  `coflux agent status` shows agent `agy` as `ready`; the sidebar shows the
  terminal with the agy mark and its state; agy in a plain terminal shows no
  Coflux injection.

### Decisions & tradeoffs

- **D1 The stub only forwards; behaviour lives in the pinned bundle.** agy loads
  hooks only from `~/.gemini/config/`, a workspace `.agents/` directory, or an
  installed plugin's root `hooks.json`; it has no per-session entry. The stub's
  hook command runs `<COFLUX_AGENT_BUNDLE>/coflux agent hook agy` when that
  variable names an executable, and is otherwise a no-op. Nothing in the stub
  varies with the Coflux version. Rejected: marketplace-only delivery — a manual
  install per device and hooks calling an unpinned `coflux` from PATH. Rejected:
  `agy --add-dir <bundle>` — undocumented for hooks, and it would add the bundle
  to the workspace and may ask for trust on every new bundle hash. Based on:
  agy's `--settings` only overrides `settings.json` keys, none of which concern
  hooks, plugins or skills (CLI reference, `agy --help`); the plugin and hook
  rules in `~/.gemini/antigravity-cli/builtin/skills/agy-customizations/docs/`;
  the first answer in the Discussion log. This is the one place the managed
  integration writes outside `$COFLUX_HOME`.
- **D2 Coflux owns only a stub that carries its own marker.** It creates the
  directory when absent, rewrites its files when the marker is present and the
  content differs, and treats a directory without the marker — or a symlink at
  that path — as foreign: the launch reports the integration as unavailable and
  starts agy without it. Rejected: overwriting whatever is there. Based on: the
  product conclusion on failure, and the existing rule that a failed bundle
  leaves the agent starting normally (`crates/cli/src/integration.rs`, the
  `Err(error)` arm of `launch`).
- **D3 agy is a third host on the existing state machine, with two events.**
  `SessionStart` behaves as it does for the other hosts; `PreInvocation` acts
  only for the first model call of a turn and then follows the existing
  `UserPromptSubmit` branch (emit when the run is not ready or the workspace
  changed). The hook reads agy's camelCase payload and answers with exactly
  `{"injectSteps":[{"systemMessage":{"systemMessage":"…"}}]}` or `{}`.
  Rejected: registering tool or stop events — nothing in scope needs them, and
  `PreInvocation` already runs before every model call. Based on: `hook` and
  `emit_context` in `crates/cli/src/integration.rs`; agy's hook contract (strict
  protojson output: an unknown top-level key discards the whole result).
- **D4 A hook speaks only for the agy its launcher started.** When the hook
  process is not a descendant of the agy process recorded for the run, it
  injects nothing and records nothing. Rejected: trusting the environment alone
  — agy's optional shared background server would run every terminal's hooks
  with the environment of whichever terminal started it, and wrong coordinates
  are worse than none. Based on: `agy server` (inactive by default on the
  owner's machine); the run's status file stores the launcher pid, and the
  launcher `exec`s into agy, so that pid is agy's.
- **D5 Clients recognise agy by name only.** The runtime's built-in agent list
  gains `agy`; the desktop glyph and the two iOS avatar switches gain an agy
  mark. agy does not join the desktop's agent catalog (`AgentId`,
  `AGENT_CATALOG`). Rejected: the generic robot / initial-letter fallback — the
  owner asked for a dedicated mark at the product confirmation. Based on:
  `crates/runtime/src/agents.rs` (`AGENT_NAMES`),
  `apps/desktop/src/renderer/components/workbench/agent-glyph.tsx`,
  `apps/ios/Coflux/Views/HomeComponents.swift`,
  `apps/ios/Coflux/Views/WorkspaceDetailView.swift`.
- **D6 The agy hook does not relay an agent session id.** `(decided while
  planning)` The `/hook` messenger exists so clients can open a transcript, and
  agy transcripts are out of scope; `coflux hook <claude|codex>` and
  `build_hook_body` stay as they are. Rejected: relaying `conversationId` now —
  it would be state no client reads. Based on:
  `crates/cli/src/commands.rs` (`build_hook_body`, `run_hook`).
- **D7 The documentation states the exception.** `docs/agent-integration.md`
  describes the agy adapter and replaces the blanket "does not edit global agent
  settings" with the rule plus its single exception (D1).

### Discussion log

- Q: agy has no session-only way to load hooks; how does the integration reach
  it? Options: managed stub plugin (recommended) / marketplace only / verify
  `--add-dir` first. A: **managed stub plugin** — settles D1.
- Q: how far does "support agy" go? Options: injection plus sidebar recognition
  (recommended) / injection only / full parity with Codex. A: **injection plus
  sidebar recognition** — settles the scope and the non-goals.
- Product confirmation. Options: confirm / add a dedicated agy icon / adjust.
  A: **add a dedicated agy icon**, the rest confirmed — desktop and iOS client
  changes enter the scope (D5).
- Departure check: direction approved; execution **Subagent (opus)**; **plain
  autopilot**. The plan audit was not offered: the orchestrator is on the top
  tier.
- `(decided while planning)` D6: no agent session id is relayed for agy.
- `(decided while planning)` The marker is a file of its own rather than a key
  in `plugin.json` or `hooks.json`: agy parses those files and may reject keys
  it does not know.
- `(decided while planning)` A missing `invocationNum` counts as 0: protojson
  omits zero-valued fields.
- `(decided while planning)` The three premises about agy that nobody has
  observed (see Verification, "Premise probe") are checked by the orchestrator
  before dispatch, because the executor runs no agy.

### Maintenance notes

- The stub is a compatibility surface with agy's plugin loader. A new agy
  version that changes plugin discovery, the hook payload, or the strict output
  schema breaks this adapter silently (hooks fail open): re-run the premise
  probe when the verified agy version moves on from 1.6.0.
- The stub's content must stay version-independent. A change to it reaches
  every running agy on the device at once, unlike the immutable bundles.
- Whether an injected system message survives agy's compaction is unknown. A
  new launch re-injects on its first turn; a long-lived compacted conversation
  may lose the block until the workspace changes.
- Device uninstall does not remove the stub; it is inert without
  `COFLUX_AGENT_BUNDLE`.
- Transcript and dictation support for agy would start by relaying
  `conversationId` (D6).

## Execution brief

> Written for `subagent(opus)` at `b79a3bbf`. Implement the tasks in
> order. Decide only what Your call leaves to you; on anything else that is
> unclear, stop and report.

### Goal

Coflux launches agent CLIs inside its terminals through `coflux agent run
<host>`, which pins an immutable integration bundle
(`$COFLUX_HOME/agent-integrations/<sha256>/`, containing the `coflux` binary and
the skills) and wires the host's hooks to `<bundle>/coflux agent hook <host>`.
The hooks print a `<coflux-session>` block that tells the agent where it is.
Today the hosts are `claude` and `codex`. Add `agy` (the Antigravity CLI) as a
third host, make the runtime recognise an `agy` process as an agent, and give
agy its own mark in the desktop and iOS clients.

agy differs from the other two in three ways that shape this work:

- It cannot load hooks for one session only. Hooks come from installed plugins,
  so the launcher maintains a small stub plugin in agy's global plugin
  directory; the stub forwards to the pinned bundle.
- Its hook payload is camelCase JSON (`hookEventName`, `conversationId`, `cwd`,
  `invocationNum`), and zero-valued fields are omitted.
- Its hook output is parsed strictly: stdout must be one JSON object with only
  known keys. To inject context the object is
  `{"injectSteps":[{"systemMessage":{"systemMessage":"<text>"}}]}`; to inject
  nothing it is `{}`. Any other key, or non-JSON text, discards the result.

Follow the existing style of each file. Code comments are written in English.
Rust must build with zero warnings. Run `cargo fmt` only if the files you
touched were already rustfmt-clean before your change; otherwise leave
formatting alone.

### Milestone 1: `coflux agent run agy` launches agy with the integration

Depends on: none

#### T1 · agy is an accepted host everywhere the CLI names hosts

- Where: `crates/cli/src/integration.rs` — `fn launch` (`if !["claude", "codex"].contains(&host)`), `pub fn run` (the `Some("run")` and `Some("hook")` arms and the help text in the `_` arm).
- Change: accept `agy` in all three places and name it in the messages (`Expected claude, codex or agy`; `coflux agent run <claude|codex|agy> -- [agent arguments]`).
- After: `coflux agent run agy -- <args>` reaches `launch("agy", …)`; `coflux agent hook agy` reaches `hook("agy")`; an unknown host still fails with the updated message.
- Don't: touch `coflux hook <claude|codex>` in `crates/cli/src/commands.rs` or its help line in `crates/cli/src/main.rs` — that messenger stays two-host (D6).

#### T2 · The launcher ensures the stub plugin, and only ever touches its own

- Where: `crates/cli/src/integration.rs` — a new function called from `launch` for host `agy`, inside the `Ok(root)` arm of `match prepare()`, **before** `COFLUX_AGENT_RUN` / `COFLUX_AGENT_BUNDLE` are set and before `record("unconfirmed", host)`.
- Change: ensure the directory `$HOME/.gemini/config/plugins/coflux/` holds exactly this stub (D1, D2):
  - `plugin.json`: `{"name":"coflux"}`
  - `hooks.json`: one named hook, `coflux-session`, with `SessionStart` and `PreInvocation`, each a flat list holding one handler `{"type":"command","command":<cmd>,"timeout":8}`, where `<cmd>` is exactly:
    `if [ -n "$COFLUX_AGENT_BUNDLE" ] && [ -x "$COFLUX_AGENT_BUNDLE/coflux" ]; then exec "$COFLUX_AGENT_BUNDLE/coflux" agent hook agy; else echo '{}'; fi`
  - a marker file of your naming that agy does not parse.
  Rules: absent directory → create it (parents included) so that a half-written stub is never visible under the final name; directory with the marker and identical content → leave it; directory with the marker and different content → replace the differing files, each atomically; directory without the marker, or a symlink at that path → return an error and write nothing.
- After: on error, `launch` behaves exactly as it does when `prepare()` fails — it prints `Coflux: integration unavailable (<error>); starting agy.`, sets no `COFLUX_AGENT_*` variable, records no run, and execs agy with the user's arguments. On success the launch continues as for the other hosts, and agy receives **no extra command-line arguments**. The `PATH` prefix with the bundle directory applies to agy as it does to the others. The stderr line is `Coflux: integration loaded; waiting for the session hook.` with no host-specific suffix.
- Don't: put the marker inside `plugin.json` or `hooks.json`, or add any other key to them — agy parses both and may reject unknown keys. Don't copy skills, the binary, or anything version-dependent into the stub (D1). Don't write anything else under `~/.gemini`.

#### T3 · The agy hook injects the session block in agy's format

- Where: `crates/cli/src/integration.rs` — `fn hook` and `fn emit_context`.
- Change: give host `agy` its own reading of the payload and its own output, reusing the existing branches for the logic (D3):
  - The event name is the payload's `hookEventName`; the working directory is `cwd` as for the other hosts.
  - `SessionStart` follows the existing `SessionStart` branch (locate by `cwd`, falling back to `workspace.current`; `record("ready")` and the full block, or `record("unavailable")` and the existing one-line unavailable block).
  - `PreInvocation` with `invocationNum` equal to 0 **or absent** follows the existing `UserPromptSubmit` branch (emit when the run was not `ready` or the workspace id changed; `record` as that branch does).
  - `PreInvocation` with any other `invocationNum` answers `{}` immediately — before reading a status file or calling the local API — because it runs before every model call of a turn.
  - Any other event answers `{}`.
- After: every exit path of `coflux agent hook agy` writes exactly one line to stdout, and it is either `{}` or `{"injectSteps":[{"systemMessage":{"systemMessage":"<block>"}}]}` with no other key at any level — including when `COFLUX_SESSION_ID` is empty, when stdin is not JSON, and when the session is unavailable (the unavailable sentence travels inside `injectSteps`, never as raw text). The `<block>` text is byte-for-byte what `session_context` produces for the other hosts. The claude and codex outputs are unchanged.
- Don't: print the raw block or a `hookSpecificOutput` object for agy. Don't call the `/hook` messenger (`build_hook_body` / `local_post("/hook", …)`) for agy (D6). Don't route agy through `workspace::hook` (Codex's selection logic) or the worktree guard (Claude's).

#### T4 · The agy hook stays silent unless it descends from this run's agy

- Where: `crates/cli/src/integration.rs` — the agy path of `fn hook`, after the cheap `PreInvocation` exit of T3 and before any `record` or local API call.
- Change: read the run's status file (`status_file()`, the `pid` field written by `record("unconfirmed", …)` in the launcher, which then `exec`s into agy), and walk this process's ancestors. If the recorded pid is not among them — or the status file, the pid, or the ancestry cannot be read — answer `{}` and do nothing else (D4).
- After: a hook started by the agy that `coflux agent run agy` launched behaves as in T3; a hook started by any other process with the same environment injects nothing and leaves the status file untouched. The walk is bounded and works on macOS and Linux, the two platforms the CLI builds for.
- Don't: apply this guard to claude or codex.

### Milestone 2: `agy` in a Coflux terminal reaches the launcher

Depends on: none (independent of Milestone 1's files)

#### T5 · zsh, bash and fish wrap `agy` like `codex`

- Where: `crates/runtime/src/shell/claude.sh` — after the `__coflux_agent_function codex '…'` block; `crates/runtime/src/shell/coflux.fish` — after the `if not functions -q codex … end` block.
- Change: add an `agy` wrapper identical in shape to the `codex` one in each file: with `$COFLUX_HOME/bin/coflux` executable it runs `"$COFLUX_HOME/bin/coflux" agent run agy -- <args>`, otherwise `command agy <args>`. Update the header comments that enumerate the hosts (`claude.sh`'s first comment block, the module doc of `crates/runtime/src/shell_integration.rs`).
- After: a user function named `agy` still takes precedence; a self-referencing alias (`alias agy='agy --dangerously-skip-permissions'`) expands into the wrapper with its arguments, as it already does for codex.

### Milestone 3: clients recognise an agy terminal

Depends on: none (independent of Milestones 1 and 2)

#### T6 · The runtime detects an `agy` process as an agent

- Where: `crates/runtime/src/agents.rs` — `const AGENT_NAMES: &[&str] = &["claude", "codex"];`
- Change: add `"agy"`; update the module comment that lists the names; extend the existing `match_agent` assertion that covers `codex` with the same assertion for `agy`.
- After: a PTY session whose process tree contains a process named `agy` is reported with `agent: "agy"`.

#### T7 · The desktop shows an agy mark

- Where: `apps/desktop/src/renderer/components/settings/agent-logos.tsx` — next to `CodexLogo`; `apps/desktop/src/renderer/components/workbench/agent-glyph.tsx` — the line `if (agent === "codex") return <CodexLogo …`.
- Change: export an `AgyLogo` component in the style of the other monochrome marks (`viewBox="0 0 24 24"`, `fill="currentColor"`, `fillRule="evenodd"`, `aria-hidden`, `className={cn("shrink-0", className)}`) with this path, copied from lobehub/lobe-icons (`@lobehub/icons-static-svg` 1.107.0, `icons/antigravity.svg`, MIT):
  `M21.751 22.607c1.34 1.005 3.35.335 1.508-1.508C17.73 15.74 18.904 1 12.037 1 5.17 1 6.342 15.74.815 21.1c-2.01 2.009.167 2.511 1.507 1.506 5.192-3.517 4.857-9.714 9.715-9.714 4.857 0 4.522 6.197 9.714 9.715z`
  In `AgentGlyph`, return it for `agent === "agy"` with the same classes and state tint the Codex mark gets. Update the provenance comment in `agent-logos.tsx` and the doc comment of `AgentGlyph` to mention agy.
- After: an agy terminal's tab and its 「当前」 row show the Antigravity mark, tinted by state exactly as the Codex mark is; every other agent renders as before.
- Don't: add `agy` to `AgentId`, `AGENT_CATALOG`, `DEFAULT_AGENT_SETTINGS` or `AGENT_LOGOS` — agy is not offered in the new-tab menu or the settings (D5).

#### T8 · iOS shows the same agy mark

- Where: `apps/ios/Coflux/Views/HomeComponents.swift` — the `switch name.lowercased()` with `case "codex":`; `apps/ios/Coflux/Views/WorkspaceDetailView.swift` — `func avatarGlyph`, `case "codex":`.
- Change: add a `case "agy":` to both switches drawing the same Antigravity shape as T7 (the SVG path above, in a 24×24 box), in `Theme.foreground`, sized to sit where the Codex `>_` text sits in each place. Define the shape once and use it from both files. Update the two doc comments that enumerate the marks.
- After: an agy terminal shows the Antigravity mark in the home rows and in the workspace detail avatar; claude, codex, other agents and plain shells render as before. Dark-only colours come from `Theme`.
- Don't: add image assets fetched at runtime, or change layout, sizes or behaviour of the existing cases.

### Milestone 4: the documentation describes the agy adapter

Depends on: Milestone 1

#### T9 · `docs/agent-integration.md` and `AGENTS.md` name agy

- Where: `docs/agent-integration.md` — sections "Launch and update", "Adapters and readiness", "Optional and bypassed use"; `AGENTS.md` — the paragraph beginning `coflux runs a **daemon** on any node` (`drives agents (Claude/Codex CLI)`).
- Change: in the doc, add agy to the shell entry points and the `coflux agent run` examples; describe the agy adapter (the stub plugin at `~/.gemini/config/plugins/coflux/`, its ownership marker and the foreign-directory rule, the two events, the first-call-of-a-turn rule, the descendant guard and why it exists, skills by absolute path, verified version agy 1.6.0, no agent session id relayed); in "Optional and bypassed use" replace "Managed integration does not edit global agent settings." with a statement that it does not, except for that one stub directory for agy, and add `COFLUX_AGENT_INTEGRATION=off agy` to the bypass examples. In `AGENTS.md`, change the host enumeration to include agy.
- After: a reader of the doc can tell what Coflux writes on the device for agy, when the hook speaks, and how to bypass it. All text is English.

Milestones 1, 2 and 3 touch disjoint files and are independent of each other;
Milestone 4 describes Milestone 1. The change is small: run it as one work
package, in order — do not fan out.

### Your call

- The marker file's name and content, and the helper structure of the stub
  routine (T2).
- How the ancestor walk reads parent pids on macOS and Linux, and its depth
  bound (T4). The `libc` crate is already a dependency of `crates/cli`.
- How the agy payload and output are threaded through `hook` / `emit_context`
  (a host enum, helper functions, early returns) (T3).
- The SwiftUI construction of the mark and where its definition lives (T8).
- Wording of comments and of the documentation within the stated content (T9).
- Tests: none are required beyond the one assertion in T6. You may add a Rust
  unit test beside the existing ones in `integration.rs` if it is a few lines;
  do not add test files, and do not extend the black-box suite under `tests/`.

### Landmines

- `launch` sets `COFLUX_AGENT_RUN` with `std::env::set_var` before calling
  `record`, because `record` finds the status file through that variable
  (`crates/cli/src/integration.rs`, `status_file`). The stub check must come
  before both (T2), or a failed stub leaves an `unconfirmed` run behind.
- `hook` derives the bundle root from the running executable's parent
  directory. That holds for agy because the stub `exec`s `<bundle>/coflux`.
- agy runs the hook command with `sh -c` in the directory that contains
  `hooks.json`; nothing in the command may depend on the working directory.
- Do not run `agy`, and do not create anything under `~/.gemini` while
  implementing: the orchestrator verifies against the real CLI.

### Scope

In scope:
- `crates/cli/src/integration.rs`
- `crates/runtime/src/shell/claude.sh`
- `crates/runtime/src/shell/coflux.fish`
- `crates/runtime/src/shell_integration.rs` (module comment only, unless an existing wrapper test enumerates hosts)
- `crates/runtime/src/agents.rs`
- `apps/desktop/src/renderer/components/settings/agent-logos.tsx`
- `apps/desktop/src/renderer/components/workbench/agent-glyph.tsx`
- `apps/ios/Coflux/Views/HomeComponents.swift`
- `apps/ios/Coflux/Views/WorkspaceDetailView.swift`
- one new Swift file under `apps/ios/Coflux/Views/` for the mark, if you put it in its own file (add it to the Xcode project the way sibling view files are registered)
- `docs/agent-integration.md`
- `AGENTS.md`

Out of scope:
- `crates/cli/src/commands.rs`, `crates/cli/src/main.rs` — the two-host `coflux hook` messenger (D6)
- `crates/cli/src/integration/codex.rs`, `workspace.rs`, `worktree_guard.rs` — Codex- and Claude-specific behaviour
- `apps/desktop/src/renderer/components/settings/agent-settings.ts` and its test — the agent catalog (D5)
- `apps/desktop/src/renderer/components/workbench/terminal-transcript.ts`, `dictation-context.ts`, `apps/ios/Coflux/Speech/DictationContext.swift` — transcripts and dictation stay claude/codex
- `integrations/claude-plugin/`, `packages/cli/` — the marketplace plugin and the npm entry point
- `crates/protocol`, `packages/protocol`, `proto/` — no wire change
- `tests/` — no new black-box tests

### Stop and report if

- A task's anchor is missing, or the code there differs from what the task describes.
- A task needs a file outside the in-scope list.
- Two tasks contradict each other, or a task contradicts the code it changes.
- Reading a process's parent pid cannot be done on one of the two platforms without a new dependency.
- The iOS project registers source files in a way you cannot reproduce by editing text (then keep the mark inside an existing file and say so).

## Verification

### Premise probe (acceptance; orchestrator, before dispatch)

Three facts about agy 1.6.0 are assumed and unobserved. Check them with a
throwaway plugin before dispatching the executor; each real agy run spends a
little model quota, so use one `agy -p` run.

1. Create `~/.gemini/config/plugins/coflux-probe/` with `plugin.json`
   (`{"name":"coflux-probe"}`) and a root `hooks.json` whose `SessionStart`
   handler appends, to a file under a `mktemp -d` directory, the value of a
   variable set only in the launching shell, its own pid and its ancestor pids,
   then prints `{}`.
2. Run `PROBE=1 command agy -p "reply with ok"` from a shell, noting agy's pid.
3. Expect: the file exists (a dropped directory is discovered and enabled
   without `agy plugin install`); it shows `PROBE=1` (hooks inherit the
   launching environment); agy's pid is among the ancestors (D4 is checkable).
4. Remove the probe directory (that exact path) and the temp directory.

If the directory is not discovered, or the environment is not inherited: STOP
and report — D1 does not hold as written. If only the ancestry fails: STOP and
report — D4 needs a different check.

### Milestone validations

- Milestone 1: `cargo build -p coflux-cli` -> exit 0, zero warnings; `cargo test -p coflux-cli` -> exit 0
- Milestone 2 and T6: `cargo build -p coflux-runtime` -> exit 0, zero warnings; `cargo test -p coflux-runtime` -> exit 0
- T7: `pnpm -C apps/desktop typecheck` -> exit 0; `pnpm -C apps/desktop test` -> exit 0
- Milestone 4: read the diff of `docs/agent-integration.md` and `AGENTS.md`

### Commands

| Purpose | Command | Expected result |
| --- | --- | --- |
| Rust build | `cargo build` | exit 0, zero warnings |
| Rust unit tests | `cargo test -p coflux-cli -p coflux-runtime` | exit 0 |
| Desktop types and tests | `pnpm -C apps/desktop typecheck && pnpm -C apps/desktop test` | exit 0 |
| iOS build (acceptance) | `xcodebuild` for the Coflux scheme on the iPhone Duo simulator with a fresh `-derivedDataPath`, after copying `apps/ios/Frameworks/CofluxTailcat.xcframework` from the main checkout into the worktree (copy, not symlink) | BUILD SUCCEEDED |
| Hook output shape (acceptance) | with the built CLI: `echo '{"hookEventName":"PreInvocation","invocationNum":3}' \| target/debug/coflux agent hook agy`, and the same with `COFLUX_SESSION_ID` unset and with non-JSON stdin | each prints exactly `{}` |
| Real launch (acceptance) | in a Coflux terminal whose `coflux` is the built CLI: `coflux agent run agy -- -p "what is your coflux workspace id?"`, then `coflux agent status` | the answer contains the workspace id; status lists agent `agy`, state `ready`; `agy plugin list` shows `coflux` |
| Foreign directory (acceptance) | with a markerless `~/.gemini/config/plugins/coflux/` in place (only if none exists yet; restore afterwards), `coflux agent run agy -- --help` | prints the unavailable line, agy starts, the directory is untouched |

The real-launch and foreign-directory rows need the built CLI to be the one a
Coflux terminal runs. Do not replace the installed app's `coflux` or runtime to
get there (see the desktop-preview skill); when that cannot be arranged
without touching the installed app, leave those rows to the owner's manual
acceptance and say so in the Outcome. `pnpm -C tests test` is not required:
the wire protocol, release signing and the hot-upgrade path are untouched.

### Done criteria

- [ ] All listed non-acceptance commands pass; acceptance rows either pass or are reported as left to the owner with the reason.
- [ ] Every task's `After` state holds.
- [ ] `coflux agent hook agy` never writes anything but one JSON line of the two allowed shapes (read the diff: no `println!` of a raw block and no `hookSpecificOutput` on the agy path).
- [ ] The stub routine has no path that writes into a directory lacking the marker, and runs before any run state or `COFLUX_AGENT_*` variable is set.
- [ ] The claude and codex paths produce the same output as before (diff reading: their branches are untouched or only re-routed).
- [ ] `agy` is absent from `AgentId` / `AGENT_CATALOG`, and `crates/cli/src/commands.rs` is unchanged.
- [ ] Implementation follows every entry in Decisions & tradeoffs.
- [ ] No out-of-scope files changed.
- [ ] The Outcome is appended and `wiki/plans/README.md` status is updated.

### Merge and deploy

- No wire-protocol change, no migration, no centre deploy.
- Reaching users needs both release lines: a desktop `v*` release (CLI, runtime
  with the wrappers and detection, desktop glyph) and an iOS `ios-<N>` release
  (the mark). Releasing is not part of this plan.
- The shell wrappers are written by the supervisor's shell integration:
  terminals opened before the update keep the old wrapper set, so `agy` reaches
  the launcher only in a new terminal (or via `coflux agent run agy`). The
  agent-name detection ships with the runtime and arrives by hot upgrade.
- First managed launch on a device creates `~/.gemini/config/plugins/coflux/`;
  this is the one write outside `$COFLUX_HOME`.
- Manual acceptance by the owner: start agy in a Coflux terminal, ask for the
  workspace, check `coflux agent status`, the sidebar row and its state on
  desktop and on the Duo, and that agy in a plain terminal shows no injection.

## Outcome

- Status: APPROVE — 2026-12-18
- Mode: subagent(opus), one work package, one revision round
- Commits: `df8d2ff0..a1a9c6b5`
- Premise probe: passed on agy 1.6.0 — a directory dropped into `~/.gemini/config/plugins/` is loaded and enabled without installation; hooks inherit the launching environment; the hook process is a direct child of `agy`. The payload carried `invocationNum: 0` explicitly.
- Deviations:
  - The hook declares the payload's `cwd` to the local API instead of its own working directory (added as T3b in the revision round). The brief missed that agy runs hooks in the plugin directory while the daemon resolves the effective workspace from the declared directory; the first real launch returned the workspace of `/Users/wsq`. After the fix a real launch from the repository returned the repository's workspace id.
  - The stub check is chained after `prepare()` rather than written inside its `Ok` arm; the ordering constraint (before any run state or `COFLUX_AGENT_*` variable) holds.
  - One small Rust unit test was added for the two allowed agy output shapes.
- Verification run: zero-warning `cargo build`; `cargo test -p coflux-cli -p coflux-runtime` (60 + 357, with `COFLUX_HOME` and `COFLUX_SESSION_ID` unset — three `shell_integration` tests fail when the suite itself runs inside a Coflux terminal, on the baseline too); desktop typecheck and 615 tests; hook output shape (`{}` on every guarded path); foreign-directory launch (unavailable line, directory untouched); real `coflux agent run agy -- -p …` with the built CLI (correct workspace id, stub listed by `agy plugin list`).
- Follow-ups:
  - The full iOS build did not run: the local Xcode 27.3 has not completed first-launch setup (CoreSimulator out of date). `AgyMark.swift` typechecks alone against the iOS 27.3 simulator SDK; the two call sites and the look on the Duo are unverified.
  - Not exercised by hand: the shell wrappers in a new Coflux terminal, the sidebar row and state for an agy terminal, and a long interactive session (re-injection after a workspace change, behaviour across agy compaction).
  - The verification launches left a debug-build bundle under `~/.coflux/agent-integrations/` and the real stub at `~/.gemini/config/plugins/coflux/` on the owner's machine; the stub is inert outside a managed launch.
  - Releasing (desktop `v*` and iOS `ios-<N>`) is not part of this plan.
