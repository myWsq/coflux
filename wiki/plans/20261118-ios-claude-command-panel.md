# Plan 20261118-ios-claude-command-panel: a panel of Claude's slash commands, picked by first letter

> Three parts for three readers. The Record says why and stays true after the
> code moves on. The Execution brief is the only part a delegated executor
> receives. Verification is the orchestrator's. At close, `dev:execute-plan`
> appends an Outcome and updates `wiki/plans/README.md`.
>
> Drift check: `git diff --stat 93e9ad4c..HEAD -- apps/ios/Coflux/Views/WorkspaceDetailView.swift apps/ios/Coflux/Views/FullKeyboard.swift apps/ios/Coflux/Speech/DictationContext.swift packages/swift-client/Sources/CofluxClientCore/DeviceRouter.swift`

## Status

- Priority: P2
- Effort: M
- Risk: LOW
- Depends on: `20261116-ios-dock-letter-layer` (stacked on its branch: the tall keyboard's Claude row it adds a key to)
- Category: feature
- Execution: self — departure check (the owner: "我自己做，直接开工"; earlier "你改就行了")
- Stop after: implementation — departure check (plain autopilot)
- Plan review: none — departure check
- Workspace: current — the session's worktree, on a new branch `dev/20261118-ios-claude-command-panel` cut from `93e9ad4c` (the host refused a second worktree)
- Planned at: `93e9ad4c`, 2026-11-18

## Record

### Requirement

Typing `/` in Claude Code on the Duo opens Claude's own list of commands, which is filtered only by typing — and typing on the phone is what the owner wants to avoid. The owner asked for a key that opens a menu of every command Claude offers, as a side panel, scrubbed by first letter like the Contacts index.

Product conclusions (confirmed by the owner, 2026-11-18):

- **Entry**: the rail layouts (outer display, inner wide, Split View) get a 命令 button at the rail's lower end, beside 附件 and 粘贴 (owner: "放在右下角那个放附件和粘贴的地方"). The inner display open tall gets a 命令 key on its keyboard's Claude row, in the gap between ^C and 粘贴. Enabled only while the active terminal runs Claude; dimmed otherwise.
- **Panel**: slides in from the trailing edge over the page. Every command Claude offers in that workspace — built-ins, skills, plugin commands — in sections by first letter (a plugin command files under its plugin's letter: `dev:explore` under D). A row shows `/name`, the start of its description below, and the argument hint when there is one. An A–Z index strip runs down the panel's trailing edge: a tap or a finger sliding over it jumps the list to that letter, with a selection haptic per letter. No search field.
- **Pick**: sends `/name ` (trailing space, no Enter) to the terminal and closes the panel. The owner adds arguments or presses ⏎.
- **Loading**: first open shows 「正在读取命令…」 (about a second or two); later opens show the cached list at once and refresh behind it. A failure shows 「读不到命令」 with 重试.
- **Not now**: categories, pinned favourites, Codex's commands.

### Decisions & tradeoffs

- **D1 Source: Claude's own `initialize` control request.** `claude -p --input-format stream-json --output-format stream-json --verbose`, given one `{"type":"control_request","request_id":…,"request":{"subtype":"initialize"}}` line on stdin, answers with a `control_response` whose `response.response.commands` is an array of `{name, description, argumentHint, builtin?, aliases?}` (127 on the owner's Mac: built-ins, skills, `plugin:command`), then exits at EOF — about 1 s, 45 KB, no model call (probed 2026-11-18, Claude Code 2.1.327). Rejected: scanning `~/.claude/commands`, skills and plugin directories ourselves (misses built-ins, re-implements Claude's resolution); the `system/init` message's `slash_commands` (only after a user message, which costs a turn).
- **D2 Hooks off.** The probe starts a Claude session, which runs SessionStart hooks — coflux's own would report a phantom agent session. `--settings '{"disableAllHooks":true}'` silences them (probe output had no `hook_started`).
- **D3 Carried by the existing workspace exec RPC** (`CofluxClient.executeInWorkspace`, the path dictation's transcript read already uses, `DictationContext.swift`): no protocol, daemon or centre change, no desktop release. The exec runs in the workspace root with stdin closed and the daemon's environment, so the command is a `sh -c` script that pipes the request in and finds `claude` on PATH, then through the login shell's PATH, then in the usual install places. Rejected: a new device RPC (protocol on both sides, a coordinated release, for the same result).
- **D4 Claude detection** from `client.agent(forTask:)` (the OSC 7501 presence), agent name `claude`, as dictation does.
- **D5 Cache per workspace, in memory**, shown at once and refreshed on every open.
- **D6 The tall layout's keyboard steps aside** while the panel is up (it joins `keyboardObscured`), and comes back after.

### Discussion log

1. "`/` is hard to use; there seems to be a way to get Claude's commands — a key that opens a side menu filtered by first letter like Contacts" → probed D1.
2. Entry: proposed turning `/` into a 命令 key / long-press `/` / a new key → owner (free text): "放在右下角那个放附件和粘贴的地方" → rail bottom bar; the tall layout's Claude row `(decided while planning)`.
3. On pick: **insert without Enter** (recommended) / run argument-less commands at once.
4. Scope: **Claude terminals only** (recommended) / every terminal.
5. Product confirmation: **就这样**. Departure: self, plain autopilot.

## Execution brief

### Goal

A 命令 button opens a trailing side panel listing Claude's slash commands for the active terminal's workspace, with an A–Z scrub index; picking one types `/name ` into the terminal.

### Milestone 1: reading the commands

- New `apps/ios/Coflux/Views/ClaudeCommands.swift`: a `ClaudeCommand` value (name, description, argument hint) and a loader that runs D1's probe through `client.executeInWorkspace` (D2, D3), parses the `control_response` line, drops names starting with `__`, and sorts by name. A per-workspace in-memory cache (D5).
- Parse off the main actor, like `DictationContextSource`.

### Milestone 2: the panel and its entries

- The panel view (same file): header 「Claude 命令」 with a close button; sectioned list with `ScrollViewReader`; the index strip with a `DragGesture(minimumDistance: 0)` mapping y to a letter, `UISelectionFeedbackGenerator` per change; loading / error / list states per the Record.
- `WorkspaceDetailView`: `showingCommands` state; the panel as an overlay on `base` sliding from the trailing edge with a dimmed tap-to-close backdrop; a `commandsButton` toolbar item at `.bottomBar` in the rail branch; the tall keyboard's `onCommands`; disabled unless D4; picking sends `"/" + name + " "` through `keySender`/`client.sendInput`; D6.
- `FullKeyboard.swift`: a 命令 key in the Claude row's gap (`onCommands`, `commandsEnabled`).

### Your call

Row and strip styling within `Theme`; the panel's width (about 85 % of the page, at most ~380 pt).

### Landmines

- The exec's stdout is the probe's whole output: the `control_response` line is ~45 KB of JSON among other lines — find the line, don't assume it is the first.
- `executeInWorkspace` has a 20 s timeout; a cold `claude` start can be slow on a remote device.

## Verification

- `xcodebuild` for the Duo succeeds with no new warnings in touched files.
- On the Duo: the button is enabled in a Claude terminal and dimmed in a shell; the panel lists the commands; the strip jumps by letter while sliding; a pick types `/name ` into Claude's prompt; the tall layout's keyboard steps aside and returns.

## Revision 1 — opened by holding `/` (2026-11-18)

- Product (owner, after trying the rail button): "还是在那个斜杠命令上做长按吧，感觉更好用一点".
- **D7** The panel opens by holding `/` for 0.25 s (0.35 s, the repeat keys' delay, felt too long) — the dock's `/` (`SlashKey`) and the tall keyboard's `/` (`FullKeyBlockView.onSlashHold`) — while the terminal runs Claude; the hold types nothing. A tap types `/` as before; outside Claude a hold types `/` too. The rail's 命令 button and the Claude row's 命令 key are gone; the Claude row is back to esc · ⇧⇥ · ^C · gap · 粘贴 · 中文 · 收起.

## Revision 2 — 常用 first, as Claude ranks its own menu (2026-11-18)

- Product (owner): "获取到的顺序和 claude 给的默认顺序不一样，claude 会结合常用的，能不能做到".
- **D8** Claude keeps `skillUsage` (`usageCount`, `lastUsedAt` per skill and plugin command, not built-ins) in `${CLAUDE_CONFIG_DIR:-$HOME}/.claude.json`, which it ranks its `/` menu by. The probe script also prints that block only (`sed` from `  "skillUsage": {` to the next `  }`, ~8 KB of a ~260 KB file). A 常用 section of the 8 best scores sits above the letters, `★` at the top of the index strip; score = count × 0.5^(days since last use / 14). Built-ins picked in the panel are counted on the phone (UserDefaults) and scored the same way; Claude counts the rest itself once they run.

## Revision 3 — the dock's layout (2026-11-18)

- Product (owner): holding `/` among ^C and ^D was set off by mistake; move `/` to the left of ↑ and make the input (⌨🎤) key one column like the others. The freed slot: **⇧⇥** (recommended, Claude's mode switch, which the dock lacked) / leave it empty / widen ^C ^D.
- **D9** The dock is `esc tab ⌨🎤 / ↑ ⌫ ⏎` over `^C ^D ⇧⇥ ← ↓ → ⏎`, every key one of seven columns.

## Outcome

- Status: COMPLETE — accepted by the owner on the Duo; merged into main on 2026-12-13 with the tall-keyboard stack (PR #156).
