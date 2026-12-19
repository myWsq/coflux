# Plan 20261219-agy-self-name-fish-alias: an agy terminal keeps its name and its integration under a fish alias

> Three parts for three readers. The Record says why and stays true after the
> code moves on. The Execution brief is the only part a delegated executor
> receives. Verification is the orchestrator's. At close, `dev:execute-plan`
> appends an Outcome and updates `wiki/plans/README.md`.
>
> Drift check: `git diff --stat 9dc4c7e9..HEAD -- crates/runtime/src/observed.rs crates/runtime/src/shell/coflux.fish crates/runtime/src/shell_integration.rs crates/runtime/src/shell/claude.sh crates/runtime/src/agents.rs docs/agent-integration.md`

## Status

- Priority: P1
- Effort: S
- Risk: LOW
- Depends on: wiki/plans/20261218-agy-agent-integration.md (DONE, merged as PR #157, released in 2.31.0)
- Category: bug
- Execution: subagent(opus) — from the departure check
- Stop after: implementation — from the departure check (plain autopilot)
- Plan review: none — from the departure check; the audit was not offered because the orchestrator already runs on the top tier
- Workspace: isolated — planning started in the main worktree; work lives in `.claude/worktrees/20261219-agy-self-name-fish-alias` on `dev/20261219-agy-self-name-fish-alias`, cut from `origin/main` because the local `main` was behind it and lacked the code to fix
- Planned at: `9dc4c7e9`, 2026-12-19

## Record

### Requirement

2.31.0 made agy (the Antigravity CLI) a managed agent host. On the owner's
machine — desktop 2.31.0, runtime v2.31.0, agy 1.6.1, fish as the shell of
Coflux terminals — an agy terminal still gets no `<coflux-session>` block and no
skills, and shows no Antigravity mark on the desktop terminal tab, in the
desktop sidebar's 「当前」, or on iOS (`ios-1919`). Two independent causes, both
observed:

1. **The name.** agy reports itself over OSC 7501 as `app=antigravity`
   (captured from a real agy 1.6.1 in a pty: `state=idle:app=antigravity`). The
   runtime lets a program's self-reported name replace the process-detected one,
   so clients receive the agent `antigravity`. Every client matches `agy` only
   and falls back to the generic robot or an initial.
2. **The wrapper in fish.** The fish integration defines its `agy` function only
   when no function of that name exists. The owner has the function
   `alias --save` wrote (`command agy --dangerously-skip-permissions $argv`); it
   wins, runs the native binary, and agy starts without the integration. zsh and
   bash already let a self-referencing alias reach the wrapper; fish did not.

Product conclusions, confirmed by the owner:

- **Mark**: an agy terminal shows the Antigravity mark on the desktop terminal
  tab, in the desktop sidebar's 「当前」 and on iOS.
- **fish**: as in zsh and bash, a self-referencing alias (`alias agy 'agy
  --flag'`; the same for `claude` and `codex`) keeps its arguments and still
  reaches the integration. Any other user function of that name, `command agy`
  and `COFLUX_AGENT_INTEGRATION=off` bypass the integration as before.
- **Observable when done**: with the owner's `agy.fish` untouched, typing `agy`
  in a new Coflux fish terminal produces a run with agent `agy` in
  `coflux agent status`, the agent can state its workspace, and the tab and the
  sidebar show the Antigravity mark with its state.
- **Not in this change**: client code, the stub plugin, the CLI launcher, and
  releasing.

### Decisions & tradeoffs

- **D1 The runtime reads the self-reported name `antigravity` as `agy`.** It is
  normalised where `claude-code` is read as `claude`, so every client and the
  centre see one name. Rejected: teaching each client both names — three
  surfaces to change and an iOS release, for a fact the runtime already owns.
  Based on: `program_agent` in `crates/runtime/src/observed.rs`; the captured
  report; `agent === "agy"` in
  `apps/desktop/src/renderer/components/workbench/agent-glyph.tsx` and
  `case "agy"` in `apps/ios/Coflux/Views/HomeComponents.swift` and
  `WorkspaceDetailView.swift`.
- **D2 In fish, a user function that is a self-referencing alias is replaced by
  a wrapper that launches the integration with the alias's arguments; any other
  user function keeps precedence.** "Self-referencing alias" means the shape
  fish's `alias` produces for `alias NAME 'NAME ARGS'`: a function whose whole
  body is the single command `command NAME ARGS $argv`. A function with any
  other body is the user's and is left alone. The rule is the same for `claude`,
  `codex` and `agy`. Rejected: a PATH shim that intercepts `command NAME` — it
  would remove the documented bypass. Rejected: keeping fish as it was and
  documenting `abbr` — the owner chose parity with zsh and bash at the product
  confirmation. Based on: `crates/runtime/src/shell/coflux.fish`
  (`if not functions -q agy`); `crates/runtime/src/shell/claude.sh`
  (`__coflux_agent_function`); fish 4.9.3 output for
  `alias agy 'agy --dangerously-skip-permissions'`.
- **D3 The rule holds for an alias defined in the user's `config.fish` as well
  as for an autoloaded function file.** `(decided while planning)` The vendor
  configuration runs before `config.fish`, so a check made only at load would
  miss an alias defined there, which then replaces the wrapper. The check
  therefore also runs once after the user's configuration has loaded, before the
  first prompt. Rejected: load-time only — it would fix the owner's saved alias
  and silently leave the more common `config.fish` alias broken. Based on: fish
  loads `vendor_conf.d` before `config.fish`; `functions -q` autoloads from
  `~/.config/fish/functions`.
- **D4 The documentation follows.** `docs/agent-integration.md` states the fish
  rule of D2 and D3 in place of "in fish an alias is a function and therefore
  takes precedence", and the agy section records the self-reported name and its
  normalisation (observed on agy 1.6.1).

### Discussion log

- Q: where is the agy mark missing? Options: desktop tab / desktop 「当前」 /
  desktop ＋ menu and settings / iOS. A: **desktop tab, desktop 「当前」 and iOS**
  — all detection-driven surfaces, which led to the OSC 7501 name (D1).
- Product confirmation. Options: fix both / mark only, keep fish as it is /
  adjust. A: **fix both** — settles the fish parity (D2).
- Departure check: direction approved; execution **Subagent (opus)**; **plain
  autopilot**. The plan audit was not offered: the orchestrator is on the top
  tier.
- `(decided while planning)` D3: the alias check also covers `config.fish`.
- `(decided while planning)` The branch starts at `origin/main` (`9dc4c7e9`):
  the local `main` was an ancestor of it and did not contain the agy
  integration.

### Maintenance notes

- `antigravity` is agy's own choice of name and may change with an agy release;
  the symptom is the generic mark returning. The capture is one pty run that
  answers the `OSC 7501 ; ?` probe and reads the first report.
- The alias shape of D2 is fish's own output format. fish 4.9.3 writes
  `function NAME --description 'alias NAME NAME ARGS'` with the body
  `command NAME ARGS $argv`; a fish release that changes the shape makes the
  alias win again (the pre-fix behaviour), never something worse.
- An agy turn state can be reported without the integration: the mark depends on
  D1 only, the skills on D2 only.

## Execution brief

> Written for `subagent(opus)` at `9dc4c7e9`. Implement the tasks in
> order. Decide only what Your call leaves to you; on anything else that is
> unclear, stop and report.

### Goal

Coflux terminals recognise agent CLIs and wrap them. Two defects make agy (the
Antigravity CLI) fall through both mechanisms:

- The runtime names an agent after the program's self-reported OSC 7501 `app`
  when there is one. agy reports `antigravity`, while process detection and
  every client call it `agy`.
- The fish integration (`coflux.fish`, installed as a vendor configuration file
  that fish loads before the user's `config.fish`) defines `claude`, `codex` and
  `agy` wrapper functions that start the agent through
  `"$COFLUX_HOME/bin/coflux" agent run <host> -- …`. It skips a host when a
  function of that name already exists — including the function fish's `alias`
  creates, which then calls the native binary and bypasses the integration.

Fix both in the runtime crate and update the document. Follow the style of each
file; write new comments in English; the crate must build with zero warnings.
Run `cargo fmt` only on files that were rustfmt-clean before your change.

The three milestones are independent of each other; they are small and share
one crate, so do them in order in one pass.

### Milestone 1: the runtime calls agy by one name

Depends on: none

#### T1 · A program reporting itself as `antigravity` is the agent `agy`

- Where: `crates/runtime/src/observed.rs` — `fn program_agent` (the
  `if name == "claude-code"` branch) and its doc comment; the table-driven test
  that contains `record(ProgramState::Working, None, "claude-code", "")`.
- Change: read the sanitised name `antigravity` as `agy`, exactly as
  `claude-code` is read as `claude` (D1). Mention it in the doc comment. Add one
  row for it to the existing test table.
- After: `program_agent("antigravity", "")` and
  `program_agent("antigravity", "agy")` return `"agy"`; every other input
  returns what it returned before.
- Don't: match case-insensitively, by prefix, or map any other name (D1).

### Milestone 2: a self-referencing fish alias reaches the integration

Depends on: none

#### T2 · In fish, `alias NAME 'NAME ARGS'` keeps its arguments and launches through Coflux

- Where: `crates/runtime/src/shell/coflux.fish` — the three blocks
  `if not functions -q claude`, `if not functions -q codex`,
  `if not functions -q agy`, and the header comment
  `# Device integration is resolved at invocation time; user-defined functions keep precedence.`
- Change: make the wrapper definition for each of the three hosts follow this
  rule (D2, D3):
  - No function named NAME exists → define the Coflux wrapper, as today.
  - A function NAME exists and it is a self-referencing alias → replace it with
    a Coflux wrapper that behaves like today's wrapper for that host with the
    alias's ARGS placed before the caller's arguments in every branch.
  - A function NAME exists with any other body → leave it untouched.
  - Apply the rule when the file loads (this covers autoloaded
    `~/.config/fish/functions/NAME.fish`), and once more after the user's
    configuration has loaded and before the first command can be typed (this
    covers an alias defined in `config.fish`, which replaces a wrapper defined at
    load). The second pass must leave Coflux's own wrappers alone, run once, and
    leave no helper behind that a user could trip over (prefix any helper or
    variable that must persist with `__coflux_`).
  - Update the header comment to state the rule.
- A self-referencing alias is recognised by its shape, which is fish's own
  output. For `alias agy 'agy --dangerously-skip-permissions'` fish 4.9.3
  defines:
  ```fish
  function agy --description 'alias agy agy --dangerously-skip-permissions'
      command agy --dangerously-skip-permissions $argv
  end
  ```
  The function's whole body is one command: `command NAME`, the ARGS, `$argv`.
  A file saved by `alias --save` has the same body.
- After:
  - With that alias defined (in a functions file or in `config.fish`) and
    `COFLUX_HOME/bin/coflux` executable, typing `agy x` runs
    `"$COFLUX_HOME/bin/coflux" agent run agy -- --dangerously-skip-permissions x`.
  - The other branches keep the ARGS too: without the coflux binary, `agy x`
    runs `command agy --dangerously-skip-permissions x`; for `claude` with only
    `COFLUX_CLAUDE_PLUGIN_DIR` set, `claude x` runs
    `command claude --plugin-dir "$COFLUX_CLAUDE_PLUGIN_DIR" ARGS x`.
  - ARGS reach the command as the same words the alias would have passed —
    quoted arguments, spaces and `$` inside single quotes survive. Reuse the
    alias's own source text rather than re-splitting a string.
  - `function agy; echo mine; end` (any non-alias body, including one that calls
    `command agy` among other commands) still wins, at load and after
    `config.fish`.
  - With no user function, behaviour is unchanged.
  - The OSC 133 mark block at the top of the file is unchanged.
- Don't: intercept `command NAME` (for instance with a PATH entry) — it is the
  documented bypass (D2). Don't recognise an alias by its description alone: a
  user can write any description, and the body is what runs.

#### T3 · The rule is pinned where the zsh alias rule already is

- Where: `crates/runtime/src/shell_integration.rs` — the test module; the
  existing `user_alias_or_function_named_claude_wins` (zsh) is the model, and
  `find_shell`, `test_home`, `fake_claude`, `write_files`, `dir` are the helpers
  to reuse. The existing assertion `fish.contains("functions -q claude")` in the
  rendered-rc test must keep holding or be updated to what the file now says.
  Also the module doc comment (`//! … User functions keep precedence; a
  self-referencing alias …`), which should say that fish follows the same rule.
- Change: add one test that runs a real `fish` (skip with a message when
  `find_shell("fish")` finds none) against the written vendor file, covering:
  a self-referencing alias from an autoloaded functions file; the same alias
  defined after the vendor file has loaded (as `config.fish` would); and a
  non-alias user function that must win. Assert on the argv the fake binary
  records, with the alias argument present and in order.
- After: the test fails on the pre-change `coflux.fish` and passes on the new
  one. It needs no network and writes only under its temporary home.
- Don't: add tests beyond this one and the T1 row.

### Milestone 3: the document says what the code does

Depends on: none

#### T4 · `docs/agent-integration.md` describes the fish rule and agy's reported name

- Where: `docs/agent-integration.md` — the sentence `In fish an alias is a
  function and therefore takes precedence.`; the section
  `### agy (Antigravity CLI)`, which ends with `The verified version is agy
  1.6.0.`
- Change: replace the fish sentence with the rule of T2 in one or two sentences
  (a self-referencing alias keeps its arguments and reaches the integration in
  fish too, whether saved as a function file or defined in `config.fish`; any
  other function of that name takes precedence). In the agy section add that agy
  reports itself over OSC 7501 as `antigravity` and that the runtime reads that
  name as `agy`, observed on agy 1.6.1. Leave `The verified version is agy
  1.6.0.` as it is.
- After: the document contradicts neither `coflux.fish` nor `program_agent`.

### Your call

- How the alias shape is tested in fish, how the wrapper is generated (one
  helper for the three hosts or three blocks), and helper names.
- Which fish mechanism runs the second pass, as long as it meets T2's
  constraints.
- Wording of comments and of the two document passages.

### Landmines

- Three existing `shell_integration` tests fail when the suite runs inside a
  Coflux terminal, where `COFLUX_HOME` and `COFLUX_SESSION_ID` are set. That is
  the baseline, not your change; your new test must set or remove the variables
  it depends on explicitly, as `.env_remove("COFLUX_HOME")` does in the zsh
  test.
- `coflux.fish` passes through `render()` in `shell_integration.rs` before it is
  written. Read `render` before adding characters it might substitute.

### Scope

In scope:
- `crates/runtime/src/observed.rs`
- `crates/runtime/src/shell/coflux.fish`
- `crates/runtime/src/shell_integration.rs`
- `docs/agent-integration.md`

Out of scope:
- `crates/runtime/src/shell/claude.sh` — zsh and bash already behave correctly.
- `crates/runtime/src/agents.rs` — process detection already finds `agy`.
- `crates/cli/**` and the stub plugin under `~/.gemini` — the launcher and the hook are correct.
- `apps/**` — no client changes (D1).
- `wiki/plans/**`, version numbers, release notes.

### Stop and report if

- A task's anchor is missing, or the code there differs from what the task describes.
- A task needs a file outside the in-scope list.
- Two tasks contradict each other, or a task contradicts the code it changes.
- The installed fish produces a different function for a self-referencing alias than the one quoted in T2.
- fish offers no way to run the second pass after `config.fish` without leaving a visible effect on the user's prompt or startup.

## Verification

### Milestone validations

- Milestone 1 and 2: `env -u COFLUX_HOME -u COFLUX_SESSION_ID cargo test -p coflux-runtime` -> all pass, including the new fish test (fish 4.9.3 is installed on this machine, so it must run, not skip)
- Milestone 3: read the two changed passages against `coflux.fish` and `program_agent`

### Commands

| Purpose | Command | Expected result |
| --- | --- | --- |
| Build | `cargo build` | exit 0, zero warnings |
| Runtime tests | `env -u COFLUX_HOME -u COFLUX_SESSION_ID cargo test -p coflux-runtime` | exit 0 |
| Fish, the owner's real file (acceptance) | In a `mktemp -d` home: copy `~/.config/fish/functions/agy.fish` into `<tmp>/.config/fish/functions/`, put a fake executable `coflux` that prints its argv at `<tmp>/coflux-home/bin/coflux`, and run `fish` with `HOME`, `XDG_CONFIG_HOME`, `COFLUX_HOME` and `XDG_DATA_DIRS` pointing at the temp home and the vendor file written from the built source; `agy x` | prints `agent run agy -- --dangerously-skip-permissions x` |
| Fish, pre-change control (acceptance) | the same run against `git show 9dc4c7e9:crates/runtime/src/shell/coflux.fish` | the fake `coflux` is not called |

### Done criteria

- [ ] All listed commands pass.
- [ ] Every task's `After` state holds.
- [ ] `program_agent("antigravity", "agy")` returns `agy`, shown by the new test row.
- [ ] The fish acceptance run with the owner's real `agy.fish` reaches `coflux agent run agy` with `--dangerously-skip-permissions` preserved, and the control run does not.
- [ ] A non-alias user function still wins in fish (covered by the new test).
- [ ] Implementation follows every entry in Decisions & tradeoffs.
- [ ] No out-of-scope files changed.
- [ ] The Outcome is appended and `wiki/plans/README.md` status is updated.

### Merge and deploy

- Runtime only. It reaches devices with the next desktop `v*` release (the
  centre pushes the runtime; the launcher and `ptyd` are unchanged). No centre
  deploy, no schema change, no iOS release: iOS shows the mark once the device's
  runtime reports `agy`.
- The fish wrapper applies to terminals opened after the runtime update. In a
  fish terminal that was already open, `coflux agent run agy -- <args>` starts a
  managed agy.
- The name fix applies to running agy terminals at the runtime's next agent scan
  after the swap.
- Not covered by CI: the fish test skips on a runner without fish.

## Outcome

- Status: APPROVE — 2026-12-19
- Mode: subagent(opus), one work package, no revision round
- Commits: `d4a83dd6..ae2c259b`
- Verification run: zero-warning `cargo build`; `cargo test -p coflux-runtime` 358 passed with `COFLUX_HOME` and `COFLUX_SESSION_ID` unset, the new fish test ran on fish 4.9.3; the fish acceptance with the owner's real `agy.fish` printed `agent run agy -- --dangerously-skip-permissions x a b`, and the control against the `9dc4c7e9` file never reached `coflux`.
- Deviations:
  - The new test emits `fish_prompt` itself for the `config.fish` cases: a fish without a terminal never draws a prompt. That fish emits the event before the first real prompt was checked by hand under a pty, not by the test.
- Follow-ups:
  - An alias is recognised only when its arguments hold no unquoted separator, pipe, redirection, comment or command substitution; such an alias keeps precedence, as before this change.
  - In a fish that never draws a prompt (`fish -c`, scripts) the second pass does not run: an alias defined in `config.fish` still calls the native binary there, and the `__coflux_wrap_agent*` helpers stay defined. An alias saved as a function file is handled at load in every fish.
  - If `config.fish` erases a wrapper without defining a function of that name, the first prompt defines the wrapper again.
  - Not exercised: a real agy terminal in the desktop app and on iOS after a runtime carrying this change. Releasing is not part of this plan.
  - During implementation a fish probe briefly wrote `~/.config/fish/functions/codex.fish` on the owner's machine and removed it at once; the directory holds only `agy.fish` again.
