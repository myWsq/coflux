# Plan 20261219-ios-floating-voice-key: Talking starts from a floating orb on the terminal page, not from a keyboard key

> Three parts for three readers. The Record says why and stays true after the
> code moves on. The Execution brief is the only part a delegated executor
> receives. Verification is the orchestrator's. At close, `dev:execute-plan`
> appends an Outcome and updates `wiki/plans/README.md`.
>
> Drift check: `git diff --stat b79a3bbf..HEAD -- apps/ios/Coflux/Views apps/ios/Coflux/Speech AGENTS.md`

## Status

- Priority: P2
- Effort: L
- Risk: MED
- Depends on: none
- Category: feature
- Execution: self — from the departure check
- Stop after: implementation — from the departure check (plain autopilot)
- Plan review: none — from the departure check; the audit was not offered because the orchestrator already runs on the top tier
- Workspace: isolated — `.claude/worktrees/20261219-ios-floating-voice-key` on `dev/20261219-ios-floating-voice-key`, cut from `main` at `b79a3bbf`
- Planned at: `b79a3bbf`, 2026-12-19

## Record

### Requirement

On iOS, talking to the terminal starts from a microphone key that is one key among the keyboard's keys: row 1, column 3 of the two-row dock (tap types, hold talks), and a key on the top row of the tall layout's full keyboard (hold talks). Once the tall layout's keyboard is put away there is no way to talk at all. The owner wants the voice key out of the keyboards entirely, redesigned, and striking to look at.

What is true once this is done (the owner observes it on the iPhone Duo):

- **Form.** A round voice key floats over the terminal on the terminal page, whether or not a keyboard is up. It is drawn over terminal content; the terminal never changes size for it.
- **Position.** In layouts that use the two-row dock (outer display, open wide, Split View) it sits just above the dock, on the right. Open tall, it sits in the bottom-right corner of the screen while the full keyboard is away, and rides up to sit above the keyboard's right end when the keyboard is up. It cannot be dragged. At rest it is translucent; pressed, it lights up.
- **Interaction.** Hold to talk, unchanged in meaning: while holding, slide onto 取消 or 发送 and lift to do that; lift in place for the confirm state (取消 / 编辑 / 发送). A tap only answers with a light haptic.
- **Motion.** The key and the dictation overlay are one design, a fluid orb: a slowly flowing gradient orb that breathes at rest; on a hold it grows, its edge swells with the real loudness of the voice, and its glow spreads out into the overlay; sliding toward 取消 or 发送 pulls the orb's light toward that target and changes its colour. 取消 and 发送 are laid out around the key, within the thumb's reach (to its left and above it). The confirm state, microphone permission denied, no recognition key configured, and recognition failed keep their function and get the new look. Dark only; the recording colour stays the existing orange.
- **Keyboards.** The dock's row 1, column 3 becomes a type-only key (keyboard glyph; a tap opens the compose layer; no hold). The full keyboard's top row loses its microphone key and its other keys widen.
- **Hidden** while the compose layer (system keyboard) is up, and while the command panel or another sheet covers the terminal.
- **Not part of this**: dragging the key, tap-to-toggle recording, dictating into the compose draft, any change to recognition engines or the 语音识别 settings, anything designed for half-folded poses.

### Decisions & tradeoffs

- **D1 The voice key belongs to the terminal page, not to a keyboard.** It is one view in the page's own layer, shared by every layout, and its position is derived only from quantities the page already holds: the dock's resting height in dock layouts, the keyboard's overlap in the tall layout. Rejected: a key inside the tall keyboard's input view — it lives in the system's keyboard window and goes away with the keyboard, which is the defect being fixed. Rejected: one key per layout — three copies of a gesture that must behave identically. Based on: `apps/ios/Coflux/Views/TerminalKeyboardPanel.swift:14` (the keyboard is the terminal's `inputView`), `apps/ios/Coflux/Views/WorkspaceDetailView.swift:78` (`keyboardOverlap`), `:685` (`restingDockHeight`).
- **D2 The view that carries the hold gesture is the same view, in the same place, from touch-down to lift.** The overlay unfolds beneath and around it; the orb's growth, deformation and pull toward a target are drawn effects, not a move or a replacement of the gesture's view. Rejected: handing the finger over to a second orb inside the overlay — removing or re-identifying the pressed view ends the gesture and the hold with it. Based on: `apps/ios/Coflux/Views/HoldToTalk.swift:38` (teardown while pressed aborts the session).
- **D3 取消 / 发送 are placed from the voice key's centre, and drawing and hit testing use the same geometry.** One geometry value, built from the key's centre and the area the overlay may use, yields both the drawn positions and the hit boxes. Rejected: keeping today's geometry, which measures everything from the container's bottom edge on the assumption that the finger rests at bottom centre — with the key at the bottom right, 发送 would lie under the hand. Rejected: separate constants for drawing and hit testing — they drift, and a target that lights up but does not fire is the failure the current code already guards against. Based on: `apps/ios/Coflux/Speech/DictationOverlay.swift:24` (`DictationZone.Geometry`), `:61` (`hit`).
- **D4 The orb moves with the real microphone level.** The capture path computes a level from the audio it already handles, the dictation session publishes it, and every visual that shows loudness reads that one value. The simulated waveform is removed. Rejected: keeping a synthetic animation — it moves the same whether or not the microphone hears anything, so it cannot tell the owner that capture is working. Based on: `apps/ios/Coflux/Speech/DictationOverlay.swift:420` (`Waveform` is `sin`·`cos` of time), `apps/ios/Coflux/Speech/AudioCapture.swift:54` (the tap).
- **D5 The terminal's size is independent of the voice key.** The key shares the bottom-trailing column that already floats over the terminal — scroll-to-bottom, status strip, secret-request notice — and takes the lowest place in it; the others stack above. Rejected: reserving a strip or a corner for it — any reserved space is a PTY resize. Based on: `apps/ios/Coflux/Views/WorkspaceDetailView.swift:575` (the column's overlay and its doc comment), `apps/ios/Coflux/Views/TerminalLiftView.swift:18`.
- **D6 Both keyboard microphone keys go, with their plumbing.** The dock's slot keeps its place and width as a type-only key; the full keyboard's row redistributes its columns. Neither keyboard takes dictation callbacks any more. Rejected: leaving a second way to talk in a keyboard — the owner asked for the key to leave the keyboards, and two entry points mean two sets of zones geometry. Based on: `apps/ios/Coflux/Views/TerminalInputArea.swift:547`, `apps/ios/Coflux/Views/FullKeyboard.swift:139`.
- **D7 The floating voice key is a written exception to the iOS rule against hand-drawn floating buttons.** `AGENTS.md` names it as the only one. Rejected: a toolbar item — a toolbar `Button` cannot carry the hold gesture (`HoldToTalk.swift:16`), and the owner asked for a floating key. Based on: `AGENTS.md`, "System containers and toolbars only".
- **D8 The key shows whenever the terminal page shows a terminal** (decided while planning). It is present for a terminal that is not running too, as the dock's microphone key was, since dictation's own error states already explain what cannot be done. Hidden only in the cases the Requirement lists and while the page has no terminal.
- **D9 "Right" means the trailing edge of the terminal's content, inside the safe area** (decided while planning). Where the system's rail occupies the trailing edge, the key sits beside the rail, not under it; open tall with the keyboard away it clears the home indicator.

### Discussion log

1. *How does the floating key start talking?* Options: keep hold-to-talk; tap to start and tap to stop; both. Answer: **keep hold-to-talk**. Settled the interaction: only the key's place, look and motion change.
2. *What becomes of the dock's freed slot (row 1, column 3; its tap opened the system keyboard)?* Options: a type-only key; delete the slot; another key. Answer: **a type-only key**. The full keyboard's microphone key is simply removed (it already has 中文 for typing).
3. *Fixed or draggable, given that it covers a few characters at the terminal's bottom right?* Options: fixed on the right, translucent at rest; fixed on the right, always solid; draggable. Answer: **fixed, translucent at rest**.
4. *How far does "cool animation" reach?* Options: key and overlay redesigned together; the key only; an interactive mockup first. Answer: **key and overlay together**.
5. *Does the key show while the system keyboard is up for typing (the compose layer)?* Options: hidden; shown, dictating into the draft. Answer: **hidden**.
6. *Product confirmation* of the conclusions above, including the `AGENTS.md` exception. Answer: **confirmed**.
7. *Visual direction?* Options: fluid orb; sound ripples; ring spectrum. Answer: **fluid orb**.
8. *Departure check.* Direction as in Decisions; execution **self**; **plain autopilot** (plan audit not offered: orchestrator already on the top tier). Work in a new worktree; push and one pull request at close, no merge.
9. `(decided while planning)` D8 (shown for any terminal on the page) and D9 (trailing edge inside the safe area).

### Maintenance notes

- The orb's look was tuned on the Duo by feel; its constants are not derived from anything. Change them on the device, not from a simulator screenshot.
- Anything new that floats over the terminal's bottom-trailing corner joins the same column above the voice key (D5); do not give it its own overlay.
- A new sheet that covers the terminal must hide the key the same way the existing ones do, or the key shows through beside it.
- The level the session publishes is for display only. Nothing in recognition may depend on it.

## Execution brief

> Written for `self` at `b79a3bbf`. Implement the tasks in
> order. Decide only what Your call leaves to you; on anything else that is
> unclear, stop and report.

### Goal

Move talking on iOS from two keyboard keys to one floating orb on the terminal page, and redesign the orb and the dictation overlay as one fluid-orb design driven by the real microphone level. Everything is under `apps/ios/Coflux`, SwiftUI with UIKit where the page already uses it; deployment target iOS 27.1, dark only, colours from `Theme` (`Theme.microphone` is the recording orange). Write code comments in English. The repository has no Swift formatter; match the surrounding style.

Milestone 1 is independent. Milestones 2 and 3 are strictly serial (same files). Milestone 4 is independent of the others. Run as one package.

### Milestone 1: The dictation session publishes the microphone's level

Depends on: none

#### T1 · A live, display-only level is available from `DictationSession`

- Where: `apps/ios/Coflux/Speech/AudioCapture.swift` — `convertAndEmit(_:)` and the tap installed in `start(sampleRate:)`; `apps/ios/Coflux/Speech/DictationSession.swift` — beside `@Published private(set) var displayText`.
- Change: compute a loudness value from each captured buffer and surface it from the session as a published, read-only value on the main actor.
- After: while capture runs, the session's level is in 0…1, follows the voice (near 0 in silence, high when speaking at normal distance), and updates no more often than the display needs (about 30 Hz). It is 0 before capture starts and returns to 0 on every path that stops capture — finish, cancel, failure. Recognition audio is untouched: the same buffers reach the transcriber as before (D4).
- Don't: publish from the audio thread, or let a level update keep the session or the capture alive after `stop()` — a dangling tap silences or crashes the next hold (`AudioCapture.swift:29`).

### Milestone 2: The voice key floats on the terminal page, and the keyboards no longer talk

Depends on: none

#### T2 · A floating voice key sits on the page in every layout and starts a hold-to-talk

- Where: `apps/ios/Coflux/Views/WorkspaceDetailView.swift` — `terminalColumn()`'s bottom overlay (`scrollToBottomButton`, `statusStrip`, `SecretRequestNotice`), `dictationArea`, `keyboardObscured`, `composing`; a new view file under `apps/ios/Coflux/Views/` for the key.
- Change: add one voice key view, owned by the page, carrying `HoldToTalk` wired to the page's existing `prewarmDictation` / `beginDictation` / `endDictation` / `abortDictation` and to `dictationZone` hit testing. Place it per layout from page quantities only (D1). Publish its centre in global coordinates to the page (the zones need it in Milestone 3).
- After:
  - Dock layouts (`layout != .tall`): the key is at the trailing end of the terminal's content, just above the dock's top edge.
  - Tall layout: at the bottom-trailing corner, clear of the home indicator, when `keyboardOverlap == 0`; above the keyboard's top edge by the same margin when it is up, moving with the page's existing keyboard animation (`keyboardCover` is already set inside `withAnimation(Self.keyboardCurve)`).
  - It stays inside the safe area and beside the system rail where the rail is on the trailing edge (D9).
  - The scroll-to-bottom button, status strip and secret-request notice appear above it, none overlapping it (D5).
  - It is shown whenever the page has a terminal (D8) and hidden while `composing`, while any condition of `keyboardObscured` holds, and when `members` is empty.
  - A tap gives a light impact haptic and nothing else. A hold starts dictation exactly as the dock's key did.
  - At rest the key is translucent enough to read terminal text through it; pressed, it is fully lit. (The fluid orb itself is Milestone 3; a plain round key with a microphone glyph satisfies this task.)
  - The terminal's rows and columns are the same with and without the key, in every layout (D5).
  - Accessibility: label 说话, hint 按住说话, button trait.
- Don't: put the key inside `TerminalInputArea`, `FullTerminalKeyboard` or `TerminalKeyboardPanel` (D1). Don't apply an `.offset` or padding to the pager or the terminal for it (`TerminalLiftView.swift` header: an offset there resized the PTY on every keyboard move).

#### T3 · The dock's slot types only, and the full keyboard has no microphone key

- Where: `apps/ios/Coflux/Views/TerminalInputArea.swift` — `micKey(height:)`, the `onDictate*` properties, the key-row diagram in the `keyRows` doc comment, the dock's header comment; `apps/ios/Coflux/Views/FullKeyboard.swift` — `micKey(height:)`, the `onDictate*` properties, `claudeRow` and its column comment, the type's header comment; `apps/ios/Coflux/Views/WorkspaceDetailView.swift` — the two call sites that pass `onDictatePrewarm:` … `onDictateAbort:`; `apps/ios/Coflux/Views/SettingsSheet.swift` — "长按输入键说话时使用的语音识别服务。"; `apps/ios/Coflux/Views/SpeechSettingsSheet.swift` — "长按说话时调用这里选中的服务…".
- Change: remove hold-to-talk and its callbacks from both keyboards (D6); turn the dock slot into a type key; redistribute the full keyboard's top row; correct the copy and comments that describe where talking lives.
- After:
  - Dock row 1, column 3: a key with the `keyboard` SF Symbol, same column width as before; a tap calls `onCompose`; no hold behaviour. Accessibility label 输入, hint 轻点打字. Every other dock key is where it was.
  - Full keyboard top row: esc · ⇧⇥ 模式 · ^C · 粘贴 · 中文 · 收起, still summing to `FullKeyBlockView.columns` (58) with the 11 freed columns shared among the remaining keys.
  - Neither `TerminalInputArea` nor `FullTerminalKeyboard` declares or receives a dictation callback.
  - Settings copy reads 「按住语音键说话时使用的语音识别服务。」 and 「按住语音键说话时调用这里选中的服务；…」 (rest of the second sentence unchanged).
- Don't: size any key from a measurement of the keys themselves — widths come from the width offered (`TerminalInputArea.swift`, the comment above `GeometryReader` in `keyRows`: a measured width fed back into layout and hung the app).

### Milestone 3: The key and the overlay are one fluid orb

Depends on: Milestone 1, Milestone 2

#### T4 · 取消 / 发送 are placed and hit-tested from the voice key's centre

- Where: `apps/ios/Coflux/Speech/DictationOverlay.swift` — `DictationZone`, `DictationZone.Geometry`, `hit(_:in:)`; `apps/ios/Coflux/Views/WorkspaceDetailView.swift` — `dictationArea` and the `onDictateMove` wiring.
- Change: rebuild the zone geometry on two inputs — the key's centre and the rectangle the overlay may use (`dictationArea`, which already excludes the tall keyboard) — and use it for both drawing and hit testing (D3).
- After:
  - 取消 lies to the key's left and 发送 above it, both fully inside the usable rectangle at every window the app runs in (about 368 pt wide Split View half up to the 626 pt tall layout; heights from about 370 pt), each at a thumb's travel from the key and at least a finger's width from each other and from the key.
  - A finger resting on the key hits neither zone. A finger that slides past a target toward the screen edge still hits it (the outer side of each hit box extends to the usable rectangle's edge, as today).
  - The drawn targets and the hit boxes come from the same geometry value; there is no second set of constants.
- Don't: derive positions from the container's bottom edge or assume the finger is at bottom centre (D3).

#### T5 · The orb and the overlay are redesigned as one fluid-orb design driven by the level

- Where: the voice key view from T2; `apps/ios/Coflux/Speech/DictationOverlay.swift` — `DictationOverlay` body, `stand`, `buttons`, `Waveform`, the scrim, bubble and resting footer; `apps/ios/Coflux/Views/WorkspaceDetailView.swift` — the `.overlay` that shows `DictationOverlay`.
- Change: give the key its fluid-orb look and states, and rebuild the overlay's visuals around the key's centre.
- After:
  - Rest: a slowly flowing gradient orb with a faint breathing pulse, translucent.
  - Hold (`DictationStage.listening`): the orb grows under the finger; its edge and glow respond to the session's level from T1, visibly still in silence and visibly active with speech; its glow spreads into the scrim so the overlay reads as coming out of the orb. The transcript bubble and the engine badge stay readable above, clear of the hand.
  - Sliding into `.cancel` or `.send`: the orb's light is drawn toward that target and takes its colour (`Theme.destructive` for 取消; the send colour the overlay uses today for 发送); the target grows and lights. Back to `.none` reverses it.
  - `DictationStage.finalizing`: the orb settles to a waiting state; no targets are shown (no taps before the final text, as today).
  - Settled with text (confirm state): 取消 / 编辑 / 发送 as real buttons and the transcript tappable for edit, with the same callbacks as today (`onDiscard`, `onEdit`, `onSend`); a failure message still shows when the session failed with text.
  - Settled without text (permission denied, not configured, failed): the explanation and, where it exists today, 去设置; a tap anywhere dismisses.
  - Every loudness visual reads the session's level; the `sin`-based `Waveform` no longer exists (D4).
  - The gesture's view is never removed, replaced or re-identified between touch-down and lift, in any stage change (D2): a hold that begins on the resting key ends through `onEnd` with the finger still down throughout.
  - With Reduce Motion on, the continuous flow and breathing stop; state changes still cross-fade.
  - While the overlay is listening it takes no touches (the finger is tracked by the key's gesture); in the settled states its buttons do.
- Don't: implement the growth or the pull toward a target by moving or swapping the view that holds `HoldToTalk` (D2). Don't run the rest animation when the key is hidden or the page is off screen.

### Milestone 4: The exception is written down

Depends on: none

#### T6 · `AGENTS.md` names the floating voice key as the one allowed floating button

- Where: `AGENTS.md` — the iOS section, the bullet beginning "**System containers and toolbars only.**"
- Change: add one sentence to that bullet.
- After: the bullet states that the terminal page's floating voice key (hold to talk) is the single exception, asked for by the maintainer on 2026-12-19, and that it floats over terminal content without resizing the terminal (D7).

### Your call

- How the orb is drawn (MeshGradient, Canvas, a shader, or a mix), and all durations, curves and springs.
- The key's diameter and margins, its rest opacity, how much it grows on a hold.
- The exact distance and angle of 取消 / 发送 from the key within T4's constraints, and how hit tolerance is shaped.
- How the level is measured and smoothed (RMS or peak, attack and release), within T1's constraints.
- The layout of the confirm and error states, and the new file's and types' names.
- Whether `DictationZone.Geometry` keeps its name.

### Landmines

- `apps/ios/Coflux/Views/HoldToTalk.swift:38` — a `HoldToTalk` view that disappears while pressed calls `onAbort`; conditional view branches around the key (per layout, per stage) create exactly that. Keep one unconditional key view and vary its modifiers.
- `apps/ios/Coflux/Views/WorkspaceDetailView.swift`, `base` — the page freezes its size while `composing` and ignores the keyboard safe area; position the key from the page's own state, not from keyboard-avoidance.
- `apps/ios/Coflux/Views/TerminalLiftView.swift` contains a `#if DEBUG` probe marked temporary. Leave it.

### Scope

In scope:
- `apps/ios/Coflux/Views/WorkspaceDetailView.swift`
- `apps/ios/Coflux/Views/TerminalInputArea.swift`
- `apps/ios/Coflux/Views/FullKeyboard.swift`
- `apps/ios/Coflux/Views/HoldToTalk.swift` (comment only, unless T5 needs a hook)
- `apps/ios/Coflux/Views/SettingsSheet.swift`, `apps/ios/Coflux/Views/SpeechSettingsSheet.swift` (copy)
- `apps/ios/Coflux/Views/Theme.swift` (tokens the orb needs)
- a new file under `apps/ios/Coflux/Views/` for the voice key, and its entry in `apps/ios/Coflux.xcodeproj/project.pbxproj` if the project lists files explicitly
- `apps/ios/Coflux/Speech/DictationOverlay.swift`, `DictationSession.swift`, `AudioCapture.swift`
- `AGENTS.md`

Out of scope:
- Recognition providers, `DictationRefiner`, `DictationContext`, 语音识别 settings behaviour — only two copy strings change.
- The compose layer (`ComposeLayer` in `TerminalInputArea.swift`) and its own `keyboardOverlap` — a look-alike of the page's; it must not change.
- `TerminalLiftView`, `TerminalKeyboardPanel`, the full keyboard's Mac rows (`FullKeyBlockView`).
- Desktop, server, protocol.
- New tests (`AGENTS.md`: accepted by hand).

### Stop and report if

- A task's anchor is missing, or the code there differs from what the task describes.
- A task needs a file outside the in-scope list.
- Two tasks contradict each other, or a task contradicts the code it changes.
- Keeping the gesture's view stable (D2) turns out to be incompatible with drawing the overlay beneath it in the page's existing `.overlay` order.
- The level cannot be taken from the capture path without changing what the transcriber receives.

## Verification

### Milestone validations

- Milestones 1–3: device build (see Commands) -> `** BUILD SUCCEEDED **`, no new warnings in the touched files.
- Milestone 3: test target still compiles (`build-for-testing`) -> `** TEST BUILD SUCCEEDED **`.
- Milestone 4: read the diff of `AGENTS.md`.

### Commands

Run from `apps/ios`. A fresh worktree has no `Frameworks/CofluxTailcat.xcframework`: copy (do not symlink) it from the main checkout's `apps/ios/Frameworks/` first, and use a fresh `-derivedDataPath`, or the build fails with "no XCFramework found".

| Purpose | Command | Expected result |
| --- | --- | --- |
| Device build | `xcodebuild build -project Coflux.xcodeproj -scheme Coflux -configuration Debug -destination 'id=00008160-001230303A20000A' -derivedDataPath /tmp/coflux-duo-dd-voicekey -allowProvisioningUpdates -allowProvisioningDeviceRegistration -skipPackagePluginValidation` | `** BUILD SUCCEEDED **` |
| Test target compiles | the same with `build-for-testing` | `** TEST BUILD SUCCEEDED **` |
| Install (acceptance) | `xcrun devicectl device install app --device 00008160-001230303A20000A /tmp/coflux-duo-dd-voicekey/Build/Products/Debug-iphoneos/Coflux.app` | installed; retry while the Duo flaps between connected and paired |
| Duo walkthrough (acceptance) | the owner, by hand | see Done criteria |

If the Duo is not connected, build for `generic/platform=iOS` instead and say so in the Outcome.

### Done criteria

- [ ] All listed commands pass.
- [ ] Every task's `After` state holds.
- [ ] `grep -rn "onDictate" apps/ios/Coflux/Views/TerminalInputArea.swift apps/ios/Coflux/Views/FullKeyboard.swift` finds nothing; `grep -n "struct Waveform" apps/ios/Coflux/Speech/DictationOverlay.swift` finds nothing.
- [ ] The diff contains no offset, padding or frame change on the pager or terminal for the key.
- [ ] One geometry value feeds both the drawn targets and `hit`.
- [ ] Implementation follows every entry in Decisions & tradeoffs.
- [ ] No out-of-scope files changed.
- [ ] Owner's Duo walkthrough (acceptance): outer display, open tall with the keyboard away, open tall with the keyboard up — the key is visible in each, a hold talks, slide to 取消 / 发送 works, the confirm state works, the motion is coherent, and the terminal's rows and columns do not change.
- [ ] The Outcome is appended and `wiki/plans/README.md` status is updated.

### Merge and deploy

- iOS only: no centre deploy, no desktop release. It reaches the owner's phone through an `ios-<N>` tag after merge (release skill), or a direct install from the branch for acceptance.
- CI does not build the iOS app on pull requests; the device build above is the only compile gate.
- Nothing to migrate, no configuration.

## Outcome

- Status: COMPLETE — 2026-12-19; the owner's Duo walkthrough is pending
- Mode: self
- Commits: `c9a468ed..9d2aaf4b`
- Verification: device build `** BUILD SUCCEEDED **` with no warnings in the touched files; the test target compiles (`** TEST BUILD SUCCEEDED **`) once `DEVELOPMENT_TEAM` is passed on the command line — the `CofluxTests` target has no team of its own for a device build, and the transport framework has no simulator slice; the done-criteria greps are clean; the build is installed on the Duo. The orb's states were rendered to an image on the Mac and looked over; nothing was observed on the device.
- Deviations:
  - Milestones 2 and 3 landed in one commit (`fef02b22`): the key was written with its orb from the start, so there was no plain-key intermediate state worth committing.
  - The status strip and the secret-request notice lie beside the voice key (shortened at their trailing end) rather than above it; only the scroll-to-bottom button stacks above. D5's point — nothing overlaps the key and the terminal is not resized — holds. `TerminalInputArea` gained `noticeTrailingInset` for this.
  - A target's hit zone is a wedge opening from the key toward the target and running on to the window's edge, not a box. It keeps "slide outward still hits" and comes from the same `Geometry` as the drawing (D3).
  - In the confirm state 取消 and 发送 keep the places they had during the hold, and 编辑 takes the key's place.
  - The level meter is its own observable object on the session (`DictationSession.meter`), so its updates redraw only the orb and the glow.
- Follow-ups:
  - Everything visual is untuned on the device: the orb's size, rest opacity, growth, the ripple depth, the level range (`AudioCapture.levelFloor` / `levelCeiling`), the targets' reach and angles.
  - The rest animation runs at 30 frames a second for as long as the terminal page is open; lower it if it shows in battery use.
  - A sheet that comes up while a hold is in progress cancels the gesture without `onEnd` (as it did for the dock's key); the overlay then waits under the sheet.

## Revisions

After the first install the owner walked the build through on the Duo (2026-12-19) and asked for these, each installed and checked on the device in turn:

1. 取消 / 发送 while the finger is down are no longer circles: each is a faint arc at the hit zone's boundary, fading at both ends; past it, the band beyond lights up in the target's colour and its name comes up. The beam toward the target went.
2. The key leaves and returns with an animation (shrink and fade, spring back), and returns as the compose layer's keyboard starts to fall, not after the layer is gone.
3. A 5 pt jump of the whole page 0.45 s after the compose layer's keyboard went away was found with a device probe and fixed: the page's pinned frame was centred while its content reports itself 10 pt taller than the frame; it is top-aligned now. This predates the plan. The key's position is derived from the page's height, the bottom safe area and the dock's resting height.
4. The resting orb is black glass with green light and a green rim (rest opacity 0.72); while talking it turns to the recording orange as before.
5. Dragging the key to any edge (a non-goal of the plan, asked for and then withdrawn the same evening: "不太好用") was built in `20e97e3d` and reverted in `0c3f629b`. Do not propose it again.
6. The transcript has no card: the words stand on the dimmed page beside a thin fading line of the orb's colour, under a one-line status. The status names neither the recognition engine nor its context (the owner found it odd).
7. Hints under the transcript while the finger is down: 松开确认 / 松开取消 / 松开发送. The longer how-to is gone.
8. The confirm state has two capsule buttons where the key was — 取消 (outlined) and 发送 (filled) — instead of the arcs, which read as "slide here". There is no edit button: a tap on the words edits, as the status line says.

Decisions D3 (one geometry for drawing and hit testing) and D2 (the gesture's view never moves) hold through all of these. Final commits: `c9a468ed..` the merge of `origin/main` on 2026-12-20.

9. (2026-12-20) A tap on the voice key is the keyboard in every layout: open tall it raises the full keyboard or puts it away, elsewhere it opens the compose layer. The tall layout's 键盘 toolbar item is gone. This replaces the plan's "a tap only answers with a haptic".

10. (2026-12-20) Revision 9 raised different keyboards on the two displays, so it was reshaped with the owner: a tap on the voice key opens the compose layer in every layout (the key is where a message is said or written). The tall layout gets the dock too, ten columns wide (adding 1 2 3, 粘贴, ^R, ^L); a swipe up on the dock raises the full keyboard over it, and 收起 or a swipe down on its top row puts it away. The terminal there ends above the dock (about 100 pt shorter, accepted). No visible button for the full keyboard, by the owner's choice.

11. (2026-12-20) The dock's input key became a space key (typing is the voice key's tap). The resting orb shows a keyboard glyph and turns into the microphone once a hold begins. The tall layout's full keyboard is a view of the page again, not the terminal's input view: it grows out of the dock under the finger and the two cross-fade, as first built on 2026-11-15 (`a857f429`); the system-presented input view slid in as a separate keyboard, which the owner noticed at once. `TerminalKeyboardPanel` is deleted; the terminals still lift themselves through `TerminalLiftView`, now fed from the page's reveal.

12. (2026-12-20) A drag down anywhere on the full keyboard pushes it back into the dock under the finger, not only on its top row: the key block carries a one-finger pan that begins only for a mostly downward drag and cancels the touches in flight (as `e0d3d701` did). Both drags report in global coordinates, since the keyboard moves under the finger.

13. (2026-12-20) The full keyboard lost its top row of shortcuts ("基本没用"): ^C and ⇧⇥ are chords on the Mac rows, writing is the voice key's tap, and a drag down puts the keyboard away. esc leads the number row, which gave up `` ` `` and `=` for it (the owner's choice, after rejecting esc on the ⇪ key), and 粘贴 takes the empty corner above →. The keyboard is one row shorter.

14. (2026-12-20) The full keyboard's keys send when the finger lifts, or sooner when another finger lands (order stays the order of landing); the haptic still plays on landing. Sending on landing typed a character at the start of every drag that puts the keyboard away. A flick up on a letter, number or symbol key types its shifted character. ⌫ and the arrows send on lift and start repeating after the hold delay. 粘贴 is an outline clipboard glyph.
