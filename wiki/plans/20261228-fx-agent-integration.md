# Plan 20261228-fx-agent-integration: fx joins the managed agent hosts, on a par with Claude

> Three parts for three readers. The Record says why and stays true after the
> code moves on. The Execution brief is the only part a delegated executor
> receives. Verification is the orchestrator's. At close, `dev:execute-plan`
> appends an Outcome and updates `wiki/plans/README.md`.
>
> Drift check: `git diff --stat c54e8fc4..HEAD -- crates/cli/src/integration.rs crates/cli/src/integration crates/runtime/src/shell crates/runtime/src/shell_integration.rs crates/runtime/src/agents.rs crates/runtime/src/observed.rs apps/desktop/src/renderer/components/settings apps/desktop/src/renderer/components/workbench apps/ios/Coflux/Views apps/ios/Coflux/Speech/DictationContext.swift apps/server/src/hub.ts packages/cli/skills integrations/claude-plugin docs/agent-integration.md AGENTS.md`

## Status

- Priority: P2
- Effort: L
- Risk: MED
- Depends on: none
- Category: feature
- Execution: subagent(opus) — from the departure check
- Stop after: implementation — from the departure check (plain autopilot)
- Plan review: none — from the departure check; the audit was offered and declined
- Workspace: isolated — planning started in the main worktree; work lives in `.claude/worktrees/20261228-fx-agent-integration` on `dev/20261228-fx-agent-integration`
- Planned at: `c54e8fc4`, 2026-12-28

## Record

### Requirement

fx (`vercel-labs/fx`, the owner runs `0.0.21-91451fe (dev)`) is a terminal
coding agent the owner uses daily. In a Coflux terminal it reports its own state
over OSC 7501, so its terminal is already listed, with a generic robot; nothing
else of what Coflux gives Claude reaches it. The owner asked for fx to be
supported on a par with Claude.

Once this is done:

- **Consumer and trigger**: the owner typing `fx` (also `fx ask`, and through a
  self-referencing alias) in a Coflux terminal, or picking fx in the desktop's
  new-tab menu.
- **First launch**: Coflux adds its own entries to `~/.fx/hooks.json` and prints
  that `/trust` must be run once in fx. Later launches touch nothing and need no
  approval.
- **What the agent sees**: the `<coflux-session>` block Claude gets, at session
  start and again when the terminal's workspace changes. The skills are reached
  through the absolute paths in the block; they are not in fx's `/skills` list.
- **Desktop**: the fx mark with the state tints on the tab and in 「当前」; fx in
  the new-tab menu and the settings, after Grok, off by default; the reading
  view; dictation context.
- **iOS**: the fx mark; dictation context.
- **Guard**: `git worktree remove|move` on a Coflux workspace is denied, and the
  reason names the right command.
- **Changing workspace**: fx has no EnterWorktree tool, so it uses
  `coflux workspace enter`, and a resumed conversation returns to the selected
  directory, as in Codex.
- **Failure and bypass**: when `hooks.json` cannot be changed safely it is left
  alone, the launcher says the integration is unavailable, and fx starts
  normally. When fx's hooks are switched off, the message names the command that
  turns them on. When `~/.fx` does not exist nothing is written: another common
  program, a JSON viewer, is also called `fx`.
  `COFLUX_AGENT_INTEGRATION=off fx` and `command fx` bypass everything.
- **Not in this change**: the tab's recap card (Claude Code writes that text
  itself), the iOS command panel (it needs Claude's `initialize` request), a
  marketplace build for fx, and any injection outside Coflux terminals.

### Decisions & tradeoffs

- **D1 A fixed forwarder in fx's profile hook file.** The launcher adds four
  hooks to `$FX_HOME/hooks.json` (default `~/.fx/hooks.json`), each running
  `$COFLUX_AGENT_BUNDLE/coflux agent hook fx` when that variable names a bundle
  and doing nothing otherwise. The four entries carry nothing that varies with
  the Coflux version, and are **frozen**: fx approves a hook file by a hash over
  all its hooks, so any later change to them stops every fx hook the user has
  until the next `/trust`. Rejected: a per-session hook file — fx has none, it
  reads only the profile's and the repository's (`src/core/hooks_host/loader.zig`
  in fx). Rejected: a shadow `FX_HOME` — it would move sign-in, settings and
  sessions. Rejected: an explicit install command, and the plugins marketplace —
  the owner chose automatic (Discussion log).
- **D2 Coflux never approves its own hooks.** It does not write
  `hooks-trust.json` and does not switch on fx's `experimental.hooks`; it says
  what to run. Rejected: writing either — trust is the user's decision, and
  Codex's integration follows the same rule (`docs/agent-integration.md`).
- **D3 With `experimental.hooks` off, nothing is written.** `(decided while
  planning)` fx runs no hook unless its profile's `settings.json` sets
  `experimental.hooks` to true, which is off by default (observed on the
  installed fx; the owner's profile has it on). Rejected: adding the entries
  anyway — it would change a user's file for no effect.
- **D4 Only the fx its launcher started speaks for the run.** The entries are
  global, so every fx on the device runs them. The hook reports and injects only
  when the run belongs to the same host and its direct parent is the process the
  run recorded; subagent events never report. The host check is applied to agy
  too: today an agy started inside a managed Claude would pass agy's ancestor
  check and overwrite Claude's run (read from the code, not reproduced).
  Rejected: agy's ancestor walk alone — an `fx ask` run by the managed fx's own
  shell descends from it and would take over its conversation id. Based on: the
  probe in the Discussion log (the hook's parent is fx itself).
- **D5 The worktree guard is independent of D4.** It denies for any fx that
  reaches the pinned CLI, nested or subagent, because it protects the user's
  sidebar and reports nothing.
- **D6 fx is recognised by its OSC 7501 name, not by process name.** The
  runtime's built-in agent list stays `claude`, `codex`, `agy`. Rejected: adding
  `fx` — it would report the JSON viewer as an agent. Consequence: `fx ask`,
  which draws no interface and sends no report, is not shown as an agent
  terminal. Based on: `crates/runtime/src/observed.rs` (`merge_annotations`
  lists every live session holding a record), fx's
  `src/ui/terminal/program_status.zig` (`app=fx`).
- **D7 Conversations are read from fx's own session log, on the client.** The
  reading view and dictation read `sessions/v2/<id>/log.jsonl` with the existing
  exec path and an allow-list of record types; what is not recognised is
  dropped. Rejected: teaching the daemon the format — the standing boundary in
  `terminal-transcript.ts`. The log is mostly bookkeeping (in the owner's large
  logs a 512 KB tail holds 11 to 42 messages), so the device filters before the
  size limit applies.
- **D8 No protocol and no centre change.** Consequence: the centre accepts agent
  session ids that start with a letter or digit (`validAgentSessionId`), and
  about 1 in 63 fx ids starts with `_`; those conversations get no reading view
  and no conversation in dictation. Rejected: relaxing the check here — the
  approved direction excludes the centre.
- **D9 The selection of `coflux workspace enter` is kept per host.** Codex's
  saved selections must stay readable, so its key does not change.
- **D10 The skills name fx.** `(decided while planning)` The skill text tells
  agents that explicit entry is "the way for Codex"; an fx agent needs the same
  instruction. This bumps the Claude plugin, which mirrors the skills.

### Discussion log

- Q: how far does "on a par with Claude" go? Options: full parity (recommended)
  / injection, recognition and the new-tab menu / the same tier as agy.
  A: **full parity** — settles the scope; the recap card and the iOS command
  panel were excluded in every option.
- Q: how does the injection get into fx? Options: written automatically at the
  first launch (recommended) / an explicit install command / the plugins
  marketplace. The question stated that the user's other fx hooks pause until
  one `/trust`. A: **automatically at the first launch** — settles D1 and D2.
- Product confirmation. Options: confirm (recommended) / put the skills in fx's
  own list / adjust. A: **confirm**.
- Departure check: direction **approved**; execution **Subagent (opus)**;
  **plain autopilot**, no audit.
- `(decided while planning)` An isolated probe (temporary `FX_HOME`, no account
  touched) showed: the hook's parent process is fx; the payload has Claude's
  field names plus `fx_surface`; plain stdout becomes context on SessionStart
  and UserPromptSubmit; the exact entries of D1 load and answer; and hooks are
  behind `experimental.hooks`, which led to D3.
- `(decided while planning)` SessionStart context is kept by fx outside the
  conversation history, so no compaction event is needed.
- `(decided while planning)` D8's `_` gap was found here and left open because
  the approved direction excludes the centre.

### Maintenance notes

- **Never edit the four entries** (D1). A new event or a new command text makes
  every user re-approve all their fx hooks. Put new behaviour in the CLI.
- fx is 0.0.x and its session log is private. When the reading view comes up
  empty after an fx update, look at the record types first. Verified against fx
  `91451fe`.
- fx may move hooks out of `experimental`; D3's check then has to accept a
  profile without the switch.
- The `_` gap (D8) is one regular expression in `apps/server/src/hub.ts` plus the
  same check in `terminal-transcript.ts` and `DictationContext.swift`; fx never
  issues an id starting with `-`.
- Uninstalling Coflux leaves the four entries; they do nothing without
  `COFLUX_AGENT_BUNDLE`.

## Execution brief

> Written for `subagent(opus)` at `c54e8fc4`. Implement the tasks in
> order. Decide only what Your call leaves to you; on anything else that is
> unclear, stop and report.

### Goal

Coflux launches agent CLIs inside its terminals through `coflux agent run
<host>`. That pins an immutable bundle
(`$COFLUX_HOME/agent-integrations/<sha256>/`, holding the `coflux` binary and
the skills) and wires the host's hooks to `<bundle>/coflux agent hook <host>`,
which prints a `<coflux-session>` block telling the agent where it is. The hosts
are `claude`, `codex` and `agy`. Add `fx` (Vercel's terminal coding agent) as the
fourth, and give it what Claude has in the desktop and iOS clients.

What you need to know about fx:

- Its hooks use Claude Code's contract. stdin is JSON with `session_id`, `cwd`,
  `hook_event_name`, `tool_name`, `tool_input`; a subagent's events also carry
  `agent_id`. Plain stdout is added to the context on `SessionStart` and
  `UserPromptSubmit`; `hookSpecificOutput` JSON works as in Claude, including
  `permissionDecision: "deny"` on `PreToolUse`.
- It loads hooks only from `<profile>/hooks.json` and the repository. The
  profile is `$FX_HOME` when that is set and non-empty, else `$HOME/.fx`. The
  user approves the file as a whole with `/trust`.
- Its shell tool is called `shell`; `tool_input` has `command` and sometimes
  `cwd`.
- It runs each hook with `/bin/sh -c` as its own direct child, in the session's
  directory.
- It reports its state to the terminal as `app=fx`, so the runtime already lists
  an fx terminal with `agent: "fx"`.
- Another common program called `fx` is a JSON viewer. It has no `~/.fx`.

Follow the existing style of each file. Code comments are in English. Rust must
build with zero warnings. The Rust files you touch are not rustfmt-clean today:
do not run `cargo fmt` on them. There is no formatter to run for TypeScript or
Swift.

### Milestone 1: `coflux agent run fx` launches fx with the integration

Depends on: none

#### T1 · fx is an accepted host

- Where: `crates/cli/src/integration.rs` — `fn launch`, and in `pub fn run` the `Some("run")` and `Some("hook")` arms and the help text in the `_` arm.
- Change: accept `fx` wherever `claude`, `codex` and `agy` are listed, and name it in the messages.
- After: `coflux agent run fx -- <args>` reaches `launch("fx", …)` and execs `fx` with exactly the user's arguments and no extra ones; `coflux agent hook fx` reaches the fx hook; an unknown host fails with the updated message.
- Don't: change the two-host `coflux hook <claude|codex>` messenger in `crates/cli/src/commands.rs`, or its help line in `main.rs`.

#### T2 · The launcher keeps four fixed entries in fx's `hooks.json`

- Where: `crates/cli/src/integration.rs` — a new function called from `launch` at the point where `ensure_agy_plugin()` is called for agy (before the run exists).
- Change: make `<profile>/hooks.json` contain exactly these entries under its top-level `hooks` object, each appended to its event's list (D1). `CMD` is this exact text, a constant:
  `if [ -n "$COFLUX_AGENT_BUNDLE" ] && [ -x "$COFLUX_AGENT_BUNDLE/coflux" ]; then exec "$COFLUX_AGENT_BUNDLE/coflux" agent hook fx; fi`
  - `SessionStart`: `{"hooks":[{"id":"coflux-session-start","type":"command","command":CMD,"timeout":8}]}`
  - `UserPromptSubmit`: `{"hooks":[{"id":"coflux-prompt","type":"command","command":CMD,"timeout":8}]}`
  - `PreToolUse`: `{"matcher":"shell","hooks":[{"id":"coflux-worktree-guard","type":"command","command":CMD,"timeout":8}]}`
  - `SessionEnd`: `{"hooks":[{"id":"coflux-session-end","type":"command","command":CMD,"timeout":3}]}`
  Put a comment on the constants saying they are frozen and why: fx approves the file by a hash over all its hooks, so a change stops every fx hook the user has until they run `/trust` again.
- After, by case, checked in this order:
  1. The profile directory does not exist: this is not the agent. `launch` execs `fx` with no message, no run record and no `COFLUX_AGENT_*` variable. Do this before preparing the bundle.
  2. `<profile>/settings.json` does not have `experimental.hooks` equal to `true` (absent, unreadable or malformed counts as not true): nothing is written, and the launch takes the existing "integration unavailable" path with the reason that fx's hooks are off and that `fx config set experimental.hooks true` turns them on (D3).
  3. All four entries are already present as above: the file is not written at all.
  4. The file is absent: it is created with mode 0600 holding only the four entries.
  5. The file is a regular file with a JSON object, whose `hooks` is absent or an object of lists: the missing entries are added. An entry carrying one of the four ids whose content differs is replaced where it stands. Everything else keeps its content and its order, including the order of object keys; the file keeps its mode; the replacement is atomic.
  6. Anything else (a symlink, not a regular file, not valid JSON, another shape): the file is left untouched and the launch takes the "integration unavailable" path with a reason naming the file.
  On stderr, a launch that wrote the file says that Coflux added its hooks to that file and that `/trust` must be run once in fx, and that the user's other fx hooks wait for the same approval. A launch that wrote nothing prints the usual "integration loaded" line, with a hint to run `/trust` if the integration is not ready.
- Tests: Rust unit tests on the merge as a pure function of the file's text — absent file → the four entries; the user's hooks on the same and other events survive in order, unknown top-level keys included; a second pass changes nothing; an entry with one of our ids and other content is replaced once, not duplicated; invalid JSON and a non-object `hooks` → error.
- Don't: write `hooks-trust.json` or `settings.json` (D2). Don't change the JSON output order of any other `coflux` command: a workspace-wide `serde_json` `preserve_order` feature would.

#### T3 · Only the fx (or agy) that this run launched speaks for it

- Where: `crates/cli/src/integration.rs` — `fn descends_from_run` and its caller `agy_hook`; the new fx path of `fn hook`.
- Change: require that the run's status file names the calling host in `agent`, for agy and fx both. For fx also require that this process's direct parent is the recorded `pid` (the launcher execs into fx, and the entry's command execs the CLI, so the two are equal for the managed fx) (D4).
- After: an fx or agy started inside a managed Claude or Codex, and an `fx ask` started by the managed fx's own shell, inject nothing, relay nothing and leave the run's status file untouched. An agy launched by `coflux agent run agy` behaves as before. An unreadable status file or parent pid counts as "not ours".

#### T4 · The fx hook injects, relays and records like Codex's

- Where: `crates/cli/src/integration.rs` — `fn hook`, `fn emit_context`.
- Change: handle host `fx` in this order.
  1. `PreToolUse`: only T5's guard, then return. No status read, no `/hook` relay: it runs before every shell call.
  2. An event with a non-empty `agent_id` (a subagent), or one that fails T3: return with no output.
  3. `SessionStart`, `UserPromptSubmit`, `SessionEnd`: the same branches Codex takes, including the saved workspace selection (T6) and the relay of `session_id` through `build_hook_body` and `local_post("/hook", …)`.
- After: on `SessionStart` stdout is the raw block, or the one-line unavailable block; on `UserPromptSubmit` it is a `hookSpecificOutput` with `additionalContext`, only when the run was not ready or the workspace changed; otherwise it is empty. The block is byte for byte the one the other hosts get. `coflux agent status` shows the run as agent `fx`, `ready` after the first of these events. Claude's, Codex's and agy's outputs do not change.

#### T5 · The worktree guard reads fx's shell calls

- Where: `crates/cli/src/integration/worktree_guard.rs` — `pub(crate) fn deny_decision`, and its module doc.
- Change: accept the tool name `shell` besides `Bash`. When `tool_input.cwd` is a non-empty string, use it as the directory the command runs in, resolved against the payload's `cwd` when relative.
- After: for fx, `{"hook_event_name":"PreToolUse","tool_name":"shell","tool_input":{"action":"run","command":"git worktree remove <workspace root>"}}` yields the same decision JSON as Claude's `Bash` call; a `shell` call without a string `command` yields no opinion. It applies whatever T3 says (D5). Claude's behaviour does not change.

#### T6 · The workspace selection is kept for fx as for Codex

- Where: `crates/cli/src/integration/workspace.rs` — `selection_file`, `enter`, `unavailable`, `hook`; its caller in `integration.rs`.
- Change: take the host instead of the literal `"codex"`, for `codex` and `fx`. Messages name the host; where Codex's say to review `/hooks`, fx's say to run `/trust`.
- After: in a managed fx, `coflux workspace enter <path>` saves the selection under the fx conversation's id and returns `resumeSupported: true`; a later `SessionStart` of that conversation, in another run or terminal, locates that path again and injects it. An fx and a Codex conversation with the same id do not share a selection.
- Don't: change the bytes that Codex's key hashes; saved Codex selections must stay readable (D9).

### Milestone 2: `fx` in a Coflux terminal reaches the launcher

Depends on: none (independent of Milestone 1's files)

#### T7 · zsh, bash and fish wrap `fx` as they wrap `agy`

- Where: `crates/runtime/src/shell/claude.sh` — after the `__coflux_agent_function agy '…'` block, and the header comment; `crates/runtime/src/shell/coflux.fish` — `function __coflux_wrap_agents`, and the header comment; `crates/runtime/src/shell_integration.rs` — the module doc.
- Change: add `fx` with the same shape as `agy`, and name it in the comments that list the hosts.
- After: `fx <args>` runs `"$COFLUX_HOME/bin/coflux" agent run fx -- <args>` when that file is executable, else `command fx <args>`. The rules for user functions and self-referencing aliases hold for fx as for the others.
- Don't: add `fx` to `AGENT_NAMES` in `crates/runtime/src/agents.rs` (D6). The JSON viewer would be reported as an agent.

### Milestone 3: the desktop treats fx as it treats Claude

Depends on: none

#### T8 · The fx mark, and fx in the agent catalog

- Where: `apps/desktop/src/renderer/components/settings/agent-logos.tsx`, `agent-settings.ts`, `agent-settings.test.ts`; `apps/desktop/src/renderer/components/workbench/agent-glyph.tsx`.
- Change: add an `FxLogo` in the style of the other monochrome marks, with `viewBox="166.241 0 155.861 156"`, `fill="currentColor"`, no `fillRule`, and this path (from `https://fx.sh/icon.svg`; say so in the provenance comment):
  `M237.892 0C243.178 8.73262e-05 249.383 1.41857 253.025 3.07422L255.093 4.01367L250.076 18.6299L247.677 17.7461C244.901 16.7234 241.938 15.7998 238.491 15.7998C234.984 15.7998 232.787 16.5601 231.08 18.3213C229.231 20.2297 227.629 23.6395 226.229 29.7578L226.227 29.7617L226.228 29.7627L225.136 34.8506H241.669L260.432 34.9502L260.694 34.9512L260.842 35.1689L278.854 61.6328L296.736 34.9502H320.866L291.676 76.7402L322.102 119.75H299.331L299.182 119.546L241.144 40.4775L239.35 49.4004H222.069L205.688 127.208C203.927 135.709 201.185 142.838 196.777 147.866C192.27 153.008 186.201 155.75 178.342 155.75C174.181 155.75 170.746 155.109 167.909 154.107L166.241 153.519V137.182L166.899 137.4L169.531 138.278C172.182 139.162 174.414 139.8 177.142 139.8C178.528 139.8 179.703 139.526 180.732 138.98C181.764 138.434 182.677 137.6 183.52 136.442C185.304 133.989 186.716 130.135 187.897 124.672L203.76 49.4004H189.874L191.759 39.4375L192.039 39.3457L206.818 34.4668L208.154 28.6416C210.516 18.2065 213.772 10.9381 218.708 6.31836C223.737 1.61217 230.127 3.08752e-05 237.892 0ZM273.987 99.084L260.073 120.25H234.541L261.003 82.0215L273.987 99.084Z`
  Add `fx` to `AgentId`, to `AGENT_CATALOG` as the last entry (`name: "fx"`, `placeholderCommand: "fx"`), to `DEFAULT_AGENT_SETTINGS`, `agentSettingsFromAccount` and `AGENT_LOGOS`. In `AgentGlyph`, return the mark for `agent === "fx"` with the classes and tint the Codex mark gets. Update the comments that count or list the agents, and the catalog tests (order, and the keys of the mapped settings).
- After: fx is offered in the settings and, once switched on with a command, in the new-tab menu, after Grok; it is off by default; an fx terminal shows the mark on its tab and in 「当前」, tinted by state.

#### T9 · The reading view shows an fx conversation

- Where: `apps/desktop/src/renderer/components/workbench/terminal-transcript.ts` and `terminal-transcript.test.ts`.
- Change: add `"fx"` to `TranscriptAgent` and `transcriptAgentOf`, a locator script, and a collector.
  - The file is `${FX_HOME:-$HOME/.fx}/sessions/v2/<id>/log.jsonl`: one path, no search. The id stays a separate argv entry, never part of the script text.
  - The log is mostly bookkeeping, so the script reads a raw tail of 8 MiB, keeps only the lines holding one of the record types below, and prints at most `TRANSCRIPT_TAIL_BYTES` of them (D7). The header keeps its form; its two numbers must make `truncated` true exactly when conversation was left out: the file is larger than the raw tail, or the kept lines are larger than the printed limit.
  - Each line is one JSON record. Conversation is in records with `"kind":"item"`, a numeric `turn`, a `type` and a `data` object:
    - `user`, `steering` — `data.text`, what the person typed (`steering` is typed while the agent works). It is not the person's when the next record is an `author` item whose `data.by` is anything but `"user"`, or a `child_report` item: a parent agent or a subagent wrote it. Drop it then.
    - `assistant` — `data.text`, prose.
    - `tool_call` — `data.tool_name` and `data.arguments_json` (a JSON string), a tool landmark through the existing `toolLabel`.
    - `superseded` — the record's whole `turn` was abandoned and is repeated by a later turn: drop every entry collected from that turn.
  - Every other type is dropped. `assistant_running` repeats the text of an `assistant` record that follows, and `input_accepted` repeats the prompt.
- After: `parseTranscript("fx", …)` gives prompts, prose and tool landmarks in order. A `text` that is not a string gives no entry. The Claude and Codex scripts and output do not change.
- Tests: extend the existing test file — an ordinary turn (user, tool_call, tool_result, assistant) → prompt, tool, prose; `assistant_running` followed by `assistant` → one prose entry; `user` + `author` by `parent`, and `steering` + `child_report` → no prompt, while a plain `steering` → a prompt; a marker after a dropped message does not remove an earlier entry; a superseded turn followed by its repeat → the prompt once; the id is not in the script text. Use invented text, never content from a real log.

#### T10 · Dictation uses an fx conversation

- Where: `apps/desktop/src/renderer/components/workbench/dictation-context.ts` and `dictation-context.test.ts`.
- Change: the same source and the same rules as T9, in this file's form: a locator script taking the raw tail size and the printed limit as `$2` and `$3` and refusing sizes that are not digits; a collector producing `person`, `agent` and `tool` entries. A tool entry takes these fields from the parsed `arguments_json`: `path`, `pattern`, `include`, `query`, `url`, `command`. Never `content`, `old_string`, `new_string`, `chars` or `message`.
- After: an fx pane's dictation context holds the conversation and its terms; a missing file or an unusable id degrades as it does for the others.
- Tests: one fx case in the existing test file, covering a prompt, a dropped `author` message, a tool entry from `shell` and from `read_file`, and prose.

### Milestone 4: iOS treats fx as the desktop does

Depends on: none (the record rules are restated in T9 and T10)

#### T11 · iOS shows the fx mark

- Where: a new `apps/ios/Coflux/Views/FxMark.swift`, modelled on `AgyMark.swift`; `HomeComponents.swift` — the `switch name.lowercased()` with `case "agy":`; `WorkspaceDetailView.swift` — `func avatarGlyph`, `case "agy":`.
- Change: a `Shape` with T8's path (both subpaths) in its box of origin (166.241, 0) and size 155.861 × 156, scaled to fit the frame and centred; a `case "fx":` in both switches, filled with `Theme.foreground`, with the frame sizes agy uses. Update the two doc comments that list the marks. The Xcode project picks up new files in that folder by itself.
- After: an fx terminal shows the mark in the home rows and in the workspace detail avatar; every other case renders as before.

#### T12 · iOS dictation uses an fx conversation

- Where: `apps/ios/Coflux/Speech/DictationContext.swift` — `enum DictationTranscript`: `Agent`, `agent(of:)`, the locator scripts, `command(agent:agentSessionID:read:)`, `parse(agent:text:)`.
- Change: port T10 (script, record rules, tool fields), as the file ports the desktop's Claude and Codex readers.
- After: the same log gives the same entries as on the desktop. `runsClaude` in `WorkspaceDetailView.swift` stays false for fx, so the Claude command panel is not offered.

### Milestone 5: the documentation and the skills name fx

Depends on: Milestone 1

#### T13 · The docs describe the fx adapter

- Where: `docs/agent-integration.md` — "Launch and update", "Adapters and readiness" (a new `### fx` after `### agy (Antigravity CLI)`), "Explicit workspace entry", "Optional and bypassed use"; `AGENTS.md` — `drives agents (Claude/Codex/agy CLI)`.
- Change: describe what Milestone 1 does: the four entries and where they live, that they are frozen and why, the one `/trust`, the `experimental.hooks` requirement, every case in T2 in which nothing is written, who speaks for a run (T3, now for agy too), the guard, the saved selection, recognition by OSC 7501 only and why, the verified version (fx 0.0.21, `91451fe`), and the ids starting with `_` that the centre does not accept. Add fx to the launch and bypass examples. "Optional and bypassed use" states one exception to not editing global agent settings, for agy: make it two.

#### T14 · The skills tell an fx agent what applies to it

- Where: `packages/cli/skills/coflux/SKILL.md` — "Managed terminal integration", and the paragraph under "Figure out where you are first" that says who receives the block; `packages/cli/skills/coflux/references/workspaces.md` — the list line `(… the way for Codex)` and "Explicitly enter a workspace"; `integrations/claude-plugin/.claude-plugin/plugin.json`.
- Change: name fx wherever the text describes something fx now does as Codex does (automatic integration, explicit workspace entry, the saved selection). For fx, approval is `/trust`. Then run `node scripts/sync-claude-plugin.mjs` and set the plugin's `version` to `0.28.0`.
- After: an fx agent reading the skill knows to use `coflux workspace enter`; `integrations/claude-plugin/skills/` equals `packages/cli/skills/`; the links in `SKILL.md` do not change.

Milestones 1 and 2 (Rust), 3 (desktop) and 4 (iOS) touch disjoint files and are
independent. Milestone 5 describes Milestone 1. Suggested packages: Milestones
1, 2 and 5 together; Milestone 3; Milestone 4.

### Your call

- How `hooks.json` is edited so that key order survives (T2), and the names and
  structure of the helpers.
- The exact wording of the stderr lines and reasons within what T2 states.
- How the collectors carry the state that `author`, `child_report` and
  `superseded` need (T9, T10, T12), and how the script computes the header.
- Whether T9 and T10 share code; today the two files deliberately do not.
- The SwiftUI construction of the mark.
- Wording of comments, docs and skill text within the stated content.

### Landmines

- `launch` sets `COFLUX_AGENT_RUN` before `record`, because `record` finds the
  status file through it. T2's checks come before both, or a failed one leaves an
  `unconfirmed` run behind.
- `hook` takes the bundle from the running executable's parent directory. That
  holds for fx because the entry's command execs `<bundle>/coflux`.
- Do not run `fx` against the real profile, and do not create or change anything
  under `~/.fx`. Tests use temporary directories.
- `~/.fx` holds sign-in files and private conversations: do not read it, print it
  or copy from it.

### Scope

In scope:
- `crates/cli/src/integration.rs`, `crates/cli/src/integration/workspace.rs`, `crates/cli/src/integration/worktree_guard.rs`
- `crates/cli/Cargo.toml`, `Cargo.lock` — only if T2 needs an additive `serde_json` feature
- `crates/runtime/src/shell/claude.sh`, `crates/runtime/src/shell/coflux.fish`, `crates/runtime/src/shell_integration.rs` (module doc)
- `apps/desktop/src/renderer/components/settings/{agent-logos.tsx,agent-settings.ts,agent-settings.test.ts}`
- `apps/desktop/src/renderer/components/workbench/{agent-glyph.tsx,terminal-transcript.ts,terminal-transcript.test.ts,dictation-context.ts,dictation-context.test.ts}`, and `terminal-paper.tsx` for a comment listing the agents
- `apps/ios/Coflux/Views/{FxMark.swift,HomeComponents.swift,WorkspaceDetailView.swift}`, `apps/ios/Coflux/Speech/DictationContext.swift`
- `docs/agent-integration.md`, `AGENTS.md`
- `packages/cli/skills/coflux/SKILL.md`, `packages/cli/skills/coflux/references/workspaces.md`, their mirrors under `integrations/claude-plugin/skills/`, `integrations/claude-plugin/.claude-plugin/plugin.json`

Out of scope:
- `apps/server/`, `proto/`, `packages/protocol`, `crates/protocol` — no centre or wire change (D8)
- `crates/runtime/src/agents.rs`, `crates/runtime/src/observed.rs` — recognition already works (D6)
- `crates/cli/src/commands.rs`, `crates/cli/src/main.rs`, `crates/cli/src/integration/codex.rs`
- `terminal-recap.ts`, `terminal-recap-card.tsx`, `ClaudeCommands.swift` — Claude only
- `isUsableAgentSessionId` / `isUsableAgentSessionID` — pointless without the centre (D8)
- `tests/` — no new black-box tests
- `docs/releases/`, version numbers other than the plugin's

### Stop and report if

- A task's anchor is missing, or the code there differs from what the task describes.
- A task needs a file outside the in-scope list.
- Two tasks contradict each other, or a task contradicts the code it changes.
- Key order in `hooks.json` cannot be kept without changing other commands' output.
- Generalising the workspace selection would change where Codex's selections are stored.

## Verification

### Milestone validations

- Milestone 1: `cargo test -p coflux-cli` and `cargo build -p coflux-cli` -> exit 0, zero warnings
- Milestone 2: `cargo test -p coflux-runtime shell_integration` -> exit 0
- Milestone 3: `pnpm -C apps/desktop typecheck` and `pnpm -C apps/desktop test` -> exit 0
- Milestone 4: device build, see Commands
- Milestone 5: `node scripts/sync-claude-plugin.mjs --check` -> exit 0

### Commands

| Purpose | Command | Expected result |
| --- | --- | --- |
| Rust build | `cargo build` | exit 0, zero warnings |
| Rust tests | `cargo test -p coflux-cli -p coflux-runtime` | exit 0 |
| Desktop | `pnpm -C apps/desktop typecheck && pnpm -C apps/desktop test && pnpm -C apps/desktop build` | exit 0 |
| Skill mirror | `node scripts/sync-claude-plugin.mjs --check` | exit 0 |
| iOS build | `xcodebuild` for a generic iOS device, with the transport xcframework copied into the worktree | BUILD SUCCEEDED |
| Hook file (acceptance) | the built CLI against a temporary `FX_HOME`, `HOME` and `COFLUX_HOME`: each case of T2 | as T2 states |
| fx answers (acceptance) | `fx hook list` and `fx hook test <event> --match shell --input …` with that `FX_HOME` | four entries; block, deny and silence as T3–T5 state |
| Reading view (acceptance) | the fx locator and parser on a real log of the owner's, printing counts only | prompts and prose found, no parse error |

The black-box suite (`pnpm -C tests test`) covers the wire protocol, release
signing and hot upgrade; none of them is touched, so it is not required.

### Done criteria

- [ ] All listed commands pass.
- [ ] Every task's `After` state holds.
- [ ] With the owner's present `hooks.json` as input (copied to a temporary profile), the output differs only by the four entries, and a second launch leaves it byte-identical.
- [ ] `git diff` shows no change to `AGENT_NAMES`, to the server or to the protocol.
- [ ] A Codex selection file written before the change is still found.
- [ ] An fx hook under a run recorded for `claude` leaves that run's status file unchanged; the same for agy.
- [ ] Required tests exist and assert meaningful behavior.
- [ ] Implementation follows every entry in Decisions & tradeoffs.
- [ ] No out-of-scope files changed.
- [ ] The Outcome is appended and `wiki/plans/README.md` status is updated.

### Merge and deploy

- No migration, no centre deploy, no new environment variable. It ships with a
  `v*` release (CLI, runtime, desktop) and an `ios-<N>` release.
- **On each device, the first managed launch of fx stops all the user's fx hooks
  until `/trust` is run once.** Until then the owner's `dev` hook on `toolbox`
  makes fx refuse `toolbox` calls. Say this in the release notes.
- fx's `experimental.hooks` must be on; it is in the owner's profile.
- The wrapper reaches terminals opened after the runtime update; in an open one,
  use `coflux agent run fx`.
- The Claude plugin goes to 0.28.0. Nothing to update in `myWsq/plugins-builder`: the
  plugin left that marketplace on 2026-09-12 and ships inside Coflux.app.
- Roll back by reverting. The four entries can stay (they do nothing without a
  Coflux bundle); removing them needs one more `/trust`.
- By hand after release: a real fx session in a Coflux terminal (block,
  `/trust`, sidebar mark, reading view), a self-referencing alias, the new-tab
  entry, and the marks on the Duo.

## Outcome

- Status: APPROVE — 2026-12-28
- Mode: subagent(opus), three concurrent work packages, no revision round
- Packages, in merge order: `ios` (Milestone 4), `desktop` (Milestone 3), `rust-docs` (Milestones 1, 2 and 5). No conflicts.
- Commits: `9668097d..1fbb6cb6`
- Verification run:
  - Zero-warning `cargo build`; `cargo test -p coflux-cli -p coflux-runtime` (65 + 358, with the `COFLUX_*` variables unset: three `shell_integration` tests fail inside a Coflux terminal, on the baseline too); desktop typecheck, 622 tests and build; skill mirror check; iOS device build without signing.
  - Hook file: 51 checks with the built CLI in temporary profiles, every case of T2 among them. With a copy of the owner's `hooks.json` the result differs only by the four entries, and a second launch leaves it byte-identical. In a temporary profile one approval kept all hooks running over two more launches.
  - fx itself (`0.0.21-91451fe`) ran the hooks through `fx hook test`, started by the launcher: the block on SessionStart and UserPromptSubmit, the deny on PreToolUse, silence for a subagent. A Codex selection saved by the CLI built before the change is still found.
  - Conversations: on the owner's four largest logs (15 to 72 MB) the reading view finds prompts and prose, and the desktop and iOS dictation readers give identical entries. The locator scripts also ran under dash and on Debian.
  - The zsh, bash and fish wrappers, with stand-in programs. The iOS mark, rendered and compared by eye with the source icon.
- Deviations: none from the decisions. Cases T2 left open, settled by the executor and accepted:
  - One of the four ids used twice, under another event, or in a group with other hooks is refused, because an edit could delete or double the user's hook.
  - A symlinked `hooks.json` whose target already holds the entries is accepted without a write.
  - An `fx` without a profile also loses inherited `COFLUX_AGENT_RUN` and `COFLUX_AGENT_BUNDLE`.
- Follow-ups:
  - Not exercised: an interactive fx session in a Coflux terminal (the sidebar mark and its states, the reading view, a resumed conversation), the new-tab entry, and the marks on the Duo.
  - About 1 in 63 fx conversations has an id starting with `_` and gets no reading view and no conversation in dictation, until the centre accepts such ids (D8).
  - After `coflux workspace enter`, the new block reaches fx through UserPromptSubmit, which compaction may summarise away; Codex restores it on its compaction event. Whether fx sends one was not checked.
  - The deny reason still mentions Claude's `ExitWorktree` and Claude Code's own cleanup, which mean nothing to fx.
