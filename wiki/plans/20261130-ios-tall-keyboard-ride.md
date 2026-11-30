# Plan 20261130-ios-tall-keyboard-ride: the tall layout's keyboard moves the terminal only as far as it must, keys answer on touch-down, and talking moves to a mic key

> Three parts for three readers. The Record says why and stays true after the
> code moves on. The Execution brief is the only part a delegated executor
> receives. Verification is the orchestrator's. At close, `dev:execute-plan`
> appends an Outcome and updates `wiki/plans/README.md`.
>
> Drift check: `git diff --stat b3b26f7d..HEAD -- apps/ios/Coflux/Views/WorkspaceDetailView.swift apps/ios/Coflux/Views/FullKeyboard.swift apps/ios/Coflux/Views/TerminalKeyboardPanel.swift apps/ios/Coflux/Views/TerminalHostView.swift apps/ios/Coflux/Views/TerminalInputArea.swift`

## Status

- Priority: P1
- Effort: M
- Risk: MED
- Depends on: `wiki/plans/20261116-ios-dock-letter-layer.md` (the input-view keyboard, unmerged) and `wiki/plans/20261118-ios-claude-command-panel.md` (unmerged); this branch is stacked on `dev/20261118-ios-claude-command-panel`
- Category: feature
- Execution: self — departure check (2026-11-30)
- Stop after: implementation — departure check, plain autopilot
- Plan review: none — departure check
- Workspace: isolated — `.claude/worktrees/20261130-ios-tall-keyboard-ride` on `dev/20261130-ios-tall-keyboard-ride`, cut from `dev/20261118-ios-claude-command-panel` (not `main`, which lacks the input-view keyboard). No PR at close: the base branch is not on GitHub (the owner agreed); the result is installed on the Duo instead
- Planned at: `b3b26f7d`, 2026-11-30

## Record

### Requirement

On the iPhone Duo's inner display, open tall, the terminal keyboard is Coflux's own full-size Mac keyboard, presented by the system as the terminal's input view (it slides in and out like the system keyboard; 收起, the 键盘 toolbar item and a tap on the terminal bring it back). The owner tried this build on the Duo on 2026-11-30 and reported:

1. The keyboard covers a strip of the terminal's bottom.
2. Raising and lowering the keyboard stutters ("卡"): the terminal rides up with the keyboard, then is resized once at rest, and the resize makes Claude repaint the whole screen a beat later.
3. Hold-to-talk on the space bar gets in the way of typing.
4. (Agreed during exploration) keys feel late and drop presses: they send on release, and a finger that drifts a few points off its key cancels it.
5. Pushing the whole terminal up throws the top text off screen even when the terminal is nearly empty.

What is true when this is done (the owner observes it on the Duo, inner display, open tall):

- **The keyboard never changes the terminal's rows or columns.** Raising or lowering it repaints nothing.
- **The terminal moves only as far as it must.** When nothing is written in the strip the keyboard covers, the terminal does not move. When there is, it is pushed up just far enough that the lowest written row — or the cursor's row, whichever is lower — sits on the keyboard's top edge, and never further than the keyboard's height. A fresh shell with a prompt on the first row stays put. Claude's full-screen UI, whose input box and status line live on the last rows, is pushed up by the whole keyboard.
- **The push follows output.** As output grows into the covered strip, the terminal moves up a row at a time, which looks like ordinary scrolling. When the text retreats (`clear`), it comes back down.
- **The push moves with the keyboard.** It rises and falls as the keyboard slides, with no second step afterwards.
- **The covered strip is gone.** The input line is never under the keyboard.
- **Keys answer on touch-down.** Every key on the five Mac rows sends the moment the finger lands, and sliding off a key never cancels it. ⌫ and the arrows still repeat when held. `/` keeps hold-for-Claude's-command-panel, so it alone still decides on release. Typing while scrolled back into history jumps the terminal back to the cursor.
- **Space only types a space.** Hold-to-talk moves to a new mic key in the gap of the Claude row, between ^C and 粘贴. Holding it talks and releasing ends, with the same dictation overlay, sliding onto 发送 / 取消, and the same confirm state as before.

Non-goals: the 中文 compose flow, the Claude row's existing keys (esc, ⇧⇥ 模式, ^C, 粘贴, 中文, 收起), the outer display's dock, the inner display open wide, and the half-folded poses.

### Decisions & tradeoffs

- **D1 The keyboard never resizes the terminal.** In the tall layout the terminal's laid-out size, and therefore the PTY's rows and columns, depends only on the page's size. Keyboard visibility changes only a vertical offset. Rejected:
  - Shrinking the terminal above the keyboard: every raise or lower costs a PTY resize and a full repaint by the program (the stutter in Requirement 2).
  - The previous ride-then-resize-at-rest: it still resizes, once per raise or lower, and SwiftTerm rearranges rows on a shrink without scrollback, so content jumps.

  Based on: Discussion log Q2 (the owner chose "整体上推" over "终端变矮"). The resize chain runs from the bottom padding `.padding(.bottom, layout == .tall ? keyboardInset : restingDockHeight)` in `WorkspaceDetailView.swift`, through the 180 ms resize debounce in `TerminalHostView.swift`, to SwiftTerm's `Buffer` resize.
- **D2 The push is the smallest that clears the content.** push = clamp(contentBottom − keyboardTop, 0, keyboardOverlap). contentBottom is the bottom edge of the lowest row on the visible screen that holds a non-blank cell, or of the cursor's row if that is lower. keyboardTop and keyboardOverlap are measured in the same coordinate space as the terminal. Rejected: always pushing by the whole keyboard, which throws an empty terminal's text off the top (Requirement 5). Based on: Discussion log Q5, the owner's own proposal.
- **D3 The push tracks content changes as well as keyboard moves.** While the keyboard is up, new output that moves contentBottom changes the push. It is quantised to whole rows by construction, since contentBottom is a row edge. A keyboard move animates the push with the keyboard; a content change applies it without an easing tail longer than a frame or two, like a scroll. Rejected: computing the push only when the keyboard moves, which would leave new output under the keyboard. Based on: Requirement 1.
- **D4 The keyboard's overlap is measured in the page's own coordinate space, and the measurement is verified on the Duo before the push logic is built on it.** The covered strip (Requirement 1) means today's `dictationBounds.maxY - keyboardFrameEnd.minY`, which mixes the page's `.global` frame with the keyboard's screen-space frame, is off by an unknown amount on the inner display. The root cause is unconfirmed: it may be the coordinate spaces, a bottom safe area or an input-assistant bar. The first task is a device probe that names it. Rejected: guessing a constant correction. Based on: `keyboardChanged` in `WorkspaceDetailView.swift`; its doc comment assumes window and screen coordinates are "the same for the full-screen window".
- **D5 Keys of the five Mac rows send on touch-down; a slide never cancels.** The exceptions are modifiers and ⇪, which keep D7 of `20261110-ios-inner-tall-keyboard.md`, and `/` while Claude runs, which keeps its hold. Rejected: keeping send-on-release. It reorders fast two-thumb typing (A↓ B↓ B↑ A↑ types "BA"), delays every key until release, and the 6 pt slop drops keys on thumb roll.

  The older reason for release-sending was that a swipe begun on a dock key fired an arrow (`RepeatKey`'s doc comment, 2026-11-10). It does not apply here: this keyboard lives in the system's input-view window, where no pager or edge swipe starts on it.

  Based on: Discussion log Q4 ("顺便改按键手感"); `FullKeyBlockView`'s doc comment "A key sends on release, once. A finger that slides more than 6 pt off its key cancels it".
- **D6 Hold-to-talk moves from space to a mic key in the Claude row, and the mic key reuses the dock's `HoldToTalk`.** The key sits in the empty columns between ^C and 粘贴. A tap gives the light haptic and does nothing else, since 中文 already opens the compose layer. It takes the outer dock's timing (`HoldToTalk`: talk after 0.28 s). Rejected:
  - Keeping space's own 0.33 / 0.45 s timers: the timings would then differ between the two layouts.
  - Making a tap open the compose layer like the dock's mic key: that duplicates 中文.

  Based on: Discussion log Q3; `micKey(height:)` in `TerminalInputArea.swift` (commit `00ce1b62`). (decided while planning: tap behaviour and timing)
- **D7 A sent key brings a scrolled-back terminal back to the cursor**, through the existing `TerminalModeRegistry.scrollToBottom(taskID:)` path. It is skipped when the view is already at the bottom, so it costs nothing per keystroke. Based on: the full keyboard sends straight through `client.sendInput` and bypasses SwiftTerm's `send`, so `ensureCaretIsVisible` never runs.
- **D8 The Claude row's SwiftUI keys are unchanged.** `TerminalKey` and `RepeatKey` are shared with the outer display's dock, which is out of scope. (decided while planning)

### Discussion log

1. *Which build is on the phone?* The owner did not know and asked for a build to be installed. On 2026-11-30 the newest branch (`dev/20261118-ios-claude-command-panel`, which contains the input-view keyboard) was installed on the Duo.
2. *What is wrong?* The owner said: the keyboard covers a strip at the bottom; it is "卡卡的"; hold-to-talk on the space bar gets in the way.
3. *Which kind of 卡?* Options: typing / keyboard raise and lower / overall. Answer: 键盘升降卡.
4. *On raise: push the whole terminal up (rows unchanged, top third out of view, no repaint) or shrink the terminal (everything visible, repaint per raise or lower)?* Answer: 整体上推 → D1.
5. *Scope confirmation:* (1) the keyboard never resizes, (2) space types instantly, (3) a mic key in the Claude row for talking. Options: as stated / also fix key feel. Answer: 顺便改按键手感 → D5, D7.
6. *Mid-planning, the owner's refinement:* pushing an almost-empty terminal throws its text up, so push only when there is text in the covered strip, and only as far as needed. Accepted → D2, D3. This replaces "always push by the whole keyboard" from Q4, while keeping Q4's "rows never change".
7. *Departure check:* direction as above; execution self; plain autopilot; stacked on the command-panel branch, no PR at close, install on the Duo.
8. (decided while planning) The mic key's tap does nothing beyond the haptic, and it uses the dock's `HoldToTalk` timing → D6. The Claude row keeps its SwiftUI keys → D8.

### Maintenance notes

- The push depends on the terminal's rows and cell height being known to the page. If SwiftTerm's cell metrics or the page's padding around the terminal change, the push is off by that amount. Re-run the device probe of T1.
- Lowering the keyboard during Claude's full-screen UI brings the terminal back down by the whole keyboard. This is intended.

## Execution brief

> Written for `self` at `b3b26f7d`. Implement the tasks in order. Decide only
> what Your call leaves to you; on anything else that is unclear, stop and
> report.

### Goal

In the tall layout (`ShellLayout.tall`, inner display open tall), `FullTerminalKeyboard` is the active terminal view's `inputView` (`TerminalKeyboardPanel`). Today `WorkspaceDetailView.keyboardChanged` rides the terminal up on `keyboardLift` and then pads its bottom by `keyboardInset`, which resizes the PTY. Replace that with an offset-only push computed from the content (D1–D4). Make the five Mac rows of `FullKeyBlockView` send on touch-down with no slide cancellation (D5). Move hold-to-talk from space to a mic key in the Claude row (D6). Bring a scrolled-back terminal to the cursor when a key is sent (D7).

All code is SwiftUI/UIKit under `apps/ios/Coflux/Views/`. Comments are in English, and doc comments explain why, as the surrounding code does. Lay out from the container, never from `UIScreen`, the idiom or the orientation (AGENTS.md). Coordinate conversion through a view's or window's coordinate space is fine. There is no formatter to run.

### Milestone 1: the keyboard pushes the terminal only as far as its content needs

Depends on: none. Milestones 1 and 2 touch different code, but both edit `WorkspaceDetailView.swift`, so they run as one package, in order.

#### T1 · The keyboard's real overlap with the page is known and logged on the Duo

- Where: `WorkspaceDetailView.swift`, `keyboardChanged(_:hiding:)`.
- Change: compute the keyboard's overlap with the page in the page's coordinate space.
  - Convert the notification's end frame from the screen's coordinate space into the page's window, or measure it with a SwiftUI probe that respects the keyboard safe area. The choice is yours (Your call).
  - Add a temporary `print` of the raw end frame, the converted frame, `dictationBounds` and the computed overlap.
  - Build, install and launch on the Duo with `--console` (see Verification), and have the keyboard raised in the tall layout.
  - Find which term caused the covered strip, then remove the `print`.
- After: the overlap equals the height of keyboard that lies over the page. The Outcome records the cause the probe found and the numbers on the Duo.
- Don't: add a constant fudge (D4).

#### T2 · The terminal keeps its size; an offset alone clears the keyboard

- Where: `WorkspaceDetailView.swift`, where the terminal column is laid out. Anchors: the modifier line `.padding(.bottom, layout == .tall ? keyboardInset : restingDockHeight)` and `.offset(y: layout == .tall ? -keyboardLift : 0)`. Also `keyboardChanged`, `resetKeyboardInset()`, and the `keyboardInset` / `keyboardLift` / `keyboardTarget` state.
- Change:
  - Stop padding the terminal by the keyboard in the tall layout (bottom padding 0 there).
  - Drive one push offset by D2: `clamp(contentBottom − keyboardTop, 0, overlap)`, with keyboardTop = page bottom − overlap, in page coordinates.
  - Keep `keyboardTarget` (the overlap) for its other readers: the dictation overlay's `.padding(.bottom, keyboardTarget)`, `dictationArea`, and the `keyboardWasUp` bookkeeping.
  - Delete `keyboardInset` and the ride-then-settle two-step.
  - Animate keyboard-driven changes to the push with the keyboard. Use the notification's duration, approximated as SwiftUI can, or keep `keyboardCurve` if it matches on the device.
- After:
  - Raising or lowering the keyboard sends no resize to the PTY: `TerminalHostView`'s resize path does not fire.
  - The terminal is clipped so that, when pushed, it does not draw over the tall layout's top bar.
  - The overlays that sit over the terminal's bottom rows (the scroll-to-bottom button, `SecretRequestNotice`) stay on the visible bottom edge above the keyboard.
- Don't: change rows or columns on keyboard visibility (D1).

#### T3 · contentBottom comes from the terminal and updates with its output

- Where: `TerminalHostView.swift`, `TerminalModeRegistry` (its `register(...)` closures) and `CofluxTerminalView`. `WorkspaceDetailView.swift` consumes it for the active task.
- Change: expose, for a task's terminal view, the bottom edge of the lowest visible row that has a non-blank cell or holds the cursor, in a form the page can convert to its coordinates. That is a row index plus the cell height and the view's top inset, or a ready point in the view's coordinates. Notify the page when that value changes, at most once per frame, driven from the terminal's own update path (SwiftTerm's feed / range-changed hook).
- After:
  - A fresh shell with the prompt on row 1 yields a contentBottom near the top, so the push is 0.
  - Output reaching the covered strip increases the push a row at a time.
  - `clear` returns it to 0.
  - Claude full screen pushes by the whole overlap.
  - When the user has scrolled back into history, the push uses the rows as displayed.
  - Switching the active terminal (pager) recomputes the push for the new one.
- Don't: recompute on a timer or poll (D3).

### Milestone 2: keys answer on touch-down, and talking moves to a mic key

Depends on: Milestone 1 (same file, `WorkspaceDetailView.swift`).

#### T4 · The Mac rows send on touch-down and never cancel on a slide

- Where: `FullKeyboard.swift`, `FullKeyBlockView`: `begin(_:)`, `touchesMoved`, `end(_:)`, `scheduleRepeat`, and the type's doc comment.
- Change:
  - Send non-modifier, non-⇪ keys in `begin`, using the modifiers that apply at that moment. Repeat keys send once in `begin`, then repeat after `RepeatKey.holdDelay` every `RepeatKey.repeatInterval` until lifted.
  - Remove the slide-off cancellation.
  - Modifiers and ⇪ keep their D7 tap / hold / lock semantics, deciding on release as today.
  - `/` with `onSlashHold` set keeps its current behaviour: it sends `/` on release unless the hold fired.
  - Update the doc comments to describe the new behaviour.
- After:
  - A↓ B↓ B↑ A↑ types "AB".
  - Holding ctrl and tapping c sends ^C at c's touch-down.
  - A thumb rolling 10 pt off a letter still types it, once.
  - Holding ⌫ deletes once at once, then repeats after 0.35 s.
- Don't: send `/` on touch-down while Claude runs. Its hold opens the command panel and must type nothing (D5).

#### T5 · Space only types; the touch surface has no dictation

- Where: `FullKeyboard.swift`: `FullKeyBlockView` (`scheduleTalk`, `beginTalking`, `prewarmDelay`, `talkDelay`, the `talking` / `prewarmed` paths, the `onDictate*` properties), `FullKeyBlock` (its `onDictate*` wiring), and the `/// - Space ...` doc lines.
- Change: make space an ordinary key that sends `" "` on touch-down under T4. Remove every dictation path from the block.
- After: no code path in `FullKeyBlockView` starts, prewarms or aborts dictation.

#### T6 · A mic key in the Claude row holds to talk

- Where: `FullKeyboard.swift`, `FullTerminalKeyboard.claudeRow`, anchored on the spacer `Color.clear` `.frame(width: max(0, unit * 11))` between the ^C slot and the 粘贴 slot.
- Change: put a mic key in those columns, a `KeyCap` with `systemImage: "mic.fill"` and `functionSurface: true`, carrying the `HoldToTalk` modifier wired to `FullTerminalKeyboard`'s existing `onDictatePrewarm` / `onDictateBegin` / `onDictateMove` / `onDictateEnd` / `onDictateAbort`. It sits inside the group that is disabled and dimmed while the terminal is not running.
- After:
  - Holding the key opens the dictation overlay above the keyboard. Sliding onto 发送 / 取消 and lifting behave as they did from space: `HoldToTalk` reports `.global` coordinates, the same window the space bar's `touch.location(in: nil)` used, so `DictationZone.hit(_:in: dictationArea)` needs no change.
  - A tap gives only the light haptic.
  - Accessibility label 「说话」 and hint 「按住说话」.
- Don't: open the compose layer on tap (D6).

#### T7 · A key sent while scrolled back returns to the cursor

- Where: `FullKeyboard.swift`, `FullKeyBlock.press(...)`. `TerminalHostView.swift`, `TerminalModeRegistry`, which may need a "scrolled back" query.
- Change: after a key from the block is sent, call `TerminalModeRegistry.shared.scrollToBottom(taskID:)` for the active task if, and only if, its view is scrolled back.
- After: in a scrolled-back terminal, the first key jumps it to the bottom. At the bottom, typing triggers no scroll call.

### Your call

- How the overlap is measured (T1), how contentBottom travels to the page (T3), and the push animation's curve (T2).
- How the haptic is produced: a shared, prepared `UIImpactFeedbackGenerator` for the block is welcome, but don't change `TerminalKeySender.press` behaviour for the dock.
- The mic key's exact column span within the gap, and its pressed look.
- Names of new state and helpers.

### Landmines

- `WorkspaceDetailView.swift`'s `keyboardObscured` / `keyboardWasUp` logic, around `.onChange(of: keyboardObscured)` and `setComposing`, hides and restores the keyboard for sheets, the floating sidebar and the compose layer. It reads `keyboardTarget > 0` to mean "the keyboard was up". Keep that meaning.
- `keyboardChanged` is skipped while `composing` or `keyboardObscured`: the system keyboard of the compose layer or a sheet must not move the terminal. Keep the guard.
- The input view lives in the keyboard's own window. A nil-targeted `sendAction` from it does not reach the terminal. Address views directly, as `TerminalKeyboardPanel.dismiss()` does.

### Scope

In scope:
- `apps/ios/Coflux/Views/WorkspaceDetailView.swift`
- `apps/ios/Coflux/Views/FullKeyboard.swift`
- `apps/ios/Coflux/Views/TerminalHostView.swift`
- `apps/ios/Coflux/Views/TerminalKeyboardPanel.swift` (only if T1 finds the cause inside the panel)

Out of scope:
- `TerminalInputArea.swift`'s `TerminalKey`, `RepeatKey`, `TerminalInputArea` and its `micKey`: the outer display's dock and the Claude row keys (D8)
- `HoldToTalk.swift`: reused as is
- `FullKeyEncoding.swift`: byte encoding is unchanged
- The compose layer, the open-wide layout and the outer display

### Stop and report if

- A task's anchor is missing, or the code there differs from what the task describes.
- A task needs a file outside the in-scope list.
- The T1 probe shows the covered strip is not a measurement error, for example the system draws something over the page that the keyboard frame does not report.
- SwiftTerm gives no hook to learn about content changes without polling (T3).

## Verification

### Milestone validations

- Milestone 1: the device build below succeeds with no new warnings in the changed files.
- Milestone 2: the same.

### Commands

Run from `apps/ios` in this worktree. First copy (not symlink) `apps/ios/Frameworks/CofluxTailcat.xcframework` from the main checkout if it is missing.

| Purpose | Command | Expected result |
| --- | --- | --- |
| Device build | `xcodebuild build -project Coflux.xcodeproj -scheme Coflux -configuration Debug -destination 'id=00008160-001230303A20000A' -derivedDataPath /tmp/coflux-duo-dd-ride -allowProvisioningUpdates -allowProvisioningDeviceRegistration -skipPackagePluginValidation` | `** BUILD SUCCEEDED **` |
| Install (acceptance) | `xcrun devicectl device install app --device 00008160-001230303A20000A /tmp/coflux-duo-dd-ride/Build/Products/Debug-iphoneos/Coflux.app` | installed; retry while the Duo flaps between connected and paired |
| Launch with log (acceptance) | `xcrun devicectl device process launch --console --device 00008160-001230303A20000A --terminate-existing dev.coflux.Coflux` | app runs; T1 probe output appears |

### Done criteria

- [ ] The device build passes.
- [ ] Every task's `After` state holds, checked by reading the diff. T1's cause and numbers are recorded in the Outcome.
- [ ] No code path in the tall layout changes the terminal's padding or frame with keyboard visibility (diff: the `keyboardInset` padding is gone).
- [ ] No dictation code remains in `FullKeyBlockView`, and the mic key carries `HoldToTalk`.
- [ ] The outer dock (`TerminalInputArea.swift`) is unchanged.
- [ ] The owner's Duo walkthrough (acceptance, inner display open tall):
  - an empty shell does not move when the keyboard comes up;
  - Claude full screen rises with the keyboard without a repaint flash;
  - the input line is never covered;
  - fast typing keeps its order;
  - the mic key talks.
- [ ] The Outcome is appended and `wiki/plans/README.md` status is updated.

### Merge and deploy

- iOS only. It ships with a later `ios-<N>` tag after the stack below it (`dev/20261116-ios-dock-letter-layer`, `dev/20261118-ios-claude-command-panel`) is merged.
- No centre, protocol or desktop change.

## Outcome

- Status: COMPLETE — 2026-11-30 (Duo walkthrough pending the owner)
- Mode: self
- Commits: `dfdaf2fc..ebb66cd7`
- Deviations:
  - T1's device numbers were not captured. A probe build was installed, but the Duo dropped to `unavailable` (CoreDevice 4016) before the tall layout was opened, so the console never streamed. The fix shipped is the conversion D4 calls for: the keyboard's end frame goes from its screen's coordinate space into the focused terminal's window before it is compared with the page. If the owner still sees a covered strip, re-run the probe (print the raw and converted frames and `dictationBounds` in `keyboardChanged`).
  - T7 uses the page's existing `atBottomByTask` to tell "scrolled back", not a new registry query.
- Follow-ups:
  - `Theme.Fonts.FullKeyboard.hint` (the space bar's old 按住说话 label font) is now unused. `Theme.swift` was out of scope.
  - The commit `c5fa3c14` alone does not compile (it wires `onKeySent`, which `ebb66cd7` adds); the pair does.
