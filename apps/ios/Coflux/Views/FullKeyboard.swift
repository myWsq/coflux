import CofluxClientCore
import CofluxProtocol
import SwiftUI
import UIKit

// MARK: - The full keyboard

/// The tall layout's full-size terminal keyboard (mockup
/// `wiki/plans/20261110-ios-inner-tall-keyboard-mockup.html`): a Mac layout whose keys send bytes
/// straight to the active terminal, with no input method in between. In `ShellLayout.tall` it
/// lies in the page over the dock (`WorkspaceDetailView.tallInput`) and is pulled up out of it.
///
/// - The Claude row on top (SwiftUI keys): esc, ⇧⇥ 模式, ^C, 粘贴, 中文 (the compose layer) and
///   收起, which puts the keyboard away. It is the same whatever the agent is doing (D9).
/// - The five Mac rows below are one UIKit touch surface (`FullKeyBlockView`), so several fingers
///   can press at once (hold ctrl, tap c) and keys send the moment a finger lands.
/// - `/` held opens Claude's command panel while the terminal runs Claude.
struct FullTerminalKeyboard: View {
    let client: CofluxClient
    let task: Coflux_V1_Task?
    /// 中文: the compose layer with the system keyboard.
    let onCompose: () -> Void
    /// 收起: put the keyboard away.
    let onDismiss: () -> Void
    /// A vertical drag on the top row: the page moves the keyboard with the finger
    /// (translation), and settles it when the drag ends (predicted end translation).
    var onPullDrag: (CGFloat) -> Void = { _ in }
    var onPullDragEnd: (CGFloat) -> Void = { _ in }
    /// `/` held: Claude's command panel, while the terminal runs Claude.
    var commandsEnabled = false
    var onCommands: () -> Void = {}
    /// A key of the Mac rows was sent: the page brings a scrolled-back terminal to its cursor.
    var onKeySent: () -> Void = {}

    /// Every row's height (D8).
    static let keyHeight: CGFloat = 48
    static let topPadding: CGFloat = 8
    static let bottomPadding: CGFloat = 8

    /// The whole keyboard's height: the Claude row over the five Mac rows.
    static var height: CGFloat {
        topPadding + keyHeight + FullKeyBlockView.rowGap + FullKeyBlockView.height(keyHeight: keyHeight) + bottomPadding
    }

    private var sender: TerminalKeySender {
        TerminalKeySender(client: client, task: task)
    }

    private var running: Bool {
        sender.sessionID != nil
    }

    var body: some View {
        VStack(spacing: FullKeyBlockView.rowGap) {
            claudeRow
            FullKeyBlock(
                sender: sender,
                keyHeight: Self.keyHeight,
                onSent: onKeySent,
                onSlashHold: commandsEnabled ? onCommands : nil,
                onPullDrag: onPullDrag,
                onPullDragEnd: onPullDragEnd
            )
            .frame(height: FullKeyBlockView.height(keyHeight: Self.keyHeight))
        }
        .padding(.horizontal, TerminalInputArea.sideInset)
        .padding(.top, Self.topPadding)
        .padding(.bottom, Self.bottomPadding)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.background)
    }

    // MARK: Claude row

    /// esc (9) · ⇧⇥ 模式 (12) · ^C (9) · 粘贴 (9) · 中文 (11) · 收起 (8), on the block's 58
    /// columns. Talking is the page's floating voice key, above the keyboard. 收起 works whether
    /// or not the terminal runs.
    private var claudeRow: some View {
        let height = Self.keyHeight
        // The unit comes from the width offered, never from a measurement of the keys (the
        // layout loop noted in `TerminalInputArea.keyRows`).
        return GeometryReader { proxy in
            let unit = proxy.size.width / FullKeyBlockView.columns
            HStack(spacing: 0) {
                HStack(spacing: 0) {
                    slot(9, unit: unit) {
                        TerminalKey(sender: sender, label: "esc", height: height, functionSurface: true) { "\u{1b}" }
                            .accessibilityLabel("Escape")
                    }
                    slot(12, unit: unit) {
                        TerminalKey(sender: sender, label: "⇧⇥ 模式", height: height, functionSurface: true) { "\u{1b}[Z" }
                            .accessibilityLabel("Shift Tab，切换模式")
                    }
                    slot(9, unit: unit) {
                        TerminalKey(sender: sender, label: "^C", style: .destructive, height: height, functionSurface: true) {
                            "\u{03}"
                        }
                        .accessibilityLabel("Control C")
                    }
                    slot(9, unit: unit) {
                        pasteKey(height: height)
                    }
                    slot(11, unit: unit) {
                        Button(action: onCompose) {
                            KeyCap(label: "中文", height: height, functionSurface: true)
                        }
                        .buttonStyle(KeyPressStyle())
                        .accessibilityLabel("中文输入")
                    }
                }
                .disabled(!running)
                .opacity(running ? 1 : FullKeyBlockView.inertAlpha)
                slot(8, unit: unit) {
                    Button(action: onDismiss) {
                        KeyCap(systemImage: "keyboard.chevron.compact.down", height: height, functionSurface: true)
                    }
                    .buttonStyle(KeyPressStyle())
                    .accessibilityLabel("收起键盘")
                }
            }
        }
        .frame(height: height)
        // A drag down on this row pushes the keyboard back into the dock, under the finger.
        .simultaneousGesture(
            // Global coordinates: the keyboard moves under the finger.
            DragGesture(minimumDistance: 10, coordinateSpace: .global)
                .onChanged { onPullDrag($0.translation.height) }
                .onEnded { onPullDragEnd($0.predictedEndTranslation.height) }
        )
    }

    private func slot(_ span: CGFloat, unit: CGFloat, @ViewBuilder _ key: () -> some View) -> some View {
        key()
            .padding(.horizontal, FullKeyBlockView.keyMargin)
            .frame(width: max(0, unit * span))
    }

    /// 粘贴: an image on the clipboard is uploaded, text is pasted (`TerminalKeySender.paste`).
    /// Pasted text already plays the keys' haptic; every other outcome plays it here.
    private func pasteKey(height: CGFloat) -> some View {
        let sender = sender
        return Button {
            let pasteboard = UIPasteboard.general
            if pasteboard.hasImages || !pasteboard.hasStrings {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
            sender.paste()
        } label: {
            KeyCap(label: "粘贴", height: height, functionSurface: true)
        }
        .buttonStyle(KeyPressStyle())
        .disabled(sender.uploading)
        .accessibilityLabel("粘贴")
    }
}

// MARK: - The key block (SwiftUI wrapper)

/// `FullKeyBlockView` in SwiftUI: wires its presses to the active terminal.
private struct FullKeyBlock: UIViewRepresentable {
    let sender: TerminalKeySender
    let keyHeight: CGFloat
    let onSent: () -> Void
    let onSlashHold: (() -> Void)?
    let onPullDrag: (CGFloat) -> Void
    let onPullDragEnd: (CGFloat) -> Void

    func makeUIView(context: Context) -> FullKeyBlockView {
        FullKeyBlockView()
    }

    func updateUIView(_ view: FullKeyBlockView, context: Context) {
        view.keyHeight = keyHeight
        view.isActive = sender.sessionID != nil
        let sender = sender
        let onSent = onSent
        view.onPress = { key, modifiers, repeated in
            Self.press(key, modifiers: modifiers, repeated: repeated, sender: sender)
            onSent()
        }
        view.onSlashHold = onSlashHold
        view.onPullDrag = onPullDrag
        view.onPullDragEnd = onPullDragEnd
    }

    static func dismantleUIView(_ view: FullKeyBlockView, coordinator: ()) {
        view.cancelAllTouches()
    }

    /// One generator for the block, kept prepared: keys send on touch-down, and a generator made
    /// at the press wakes the Taptic Engine late, so the tap is felt after the key (2026-11-30).
    private static let haptic = UIImpactFeedbackGenerator(style: .light)

    /// Encodes with the active terminal's modes as they are now, then sends. The first press
    /// of a key plays the light haptic; a held key's repeats do not.
    private static func press(
        _ key: FullKey,
        modifiers: FullKeyModifiers,
        repeated: Bool,
        sender: TerminalKeySender
    ) {
        let registry = TerminalModeRegistry.shared
        let taskID = sender.task?.id
        guard let sessionID = sender.sessionID,
              let bytes = FullKeyEncoder.bytes(
                  for: key,
                  modifiers: modifiers,
                  applicationCursor: taskID.map { registry.applicationCursor(taskID: $0) } ?? false,
                  keyboardEnhanced: taskID.map { registry.keyboardEnhanced(taskID: $0) } ?? false
              ) else { return }
        if !repeated {
            haptic.impactOccurred()
            haptic.prepare()
        }
        sender.client.sendInput(sessionID: sessionID, bytes)
    }
}

// MARK: - The key block (UIKit touch surface)

/// The keyboard's five Mac rows as one multi-touch surface (D3): it lays the keys out on a grid of
/// 58 columns and follows every finger itself, so a modifier held by one finger applies to a key
/// tapped by another, as on a hardware keyboard.
///
///     ` 1 2 3 4 5 6 7 8 9 0 - = ⌫
///     tab q w e r t y u i o p [ ] \
///     ⇪ a s d f g h j k l ; ' ⏎
///     ⇧ z x c v b n m , . / ↑
///     ctrl ⌥ space ← ↓ →
///
/// - A key sends the moment its finger lands, once, as on a hardware keyboard, so fast typing
///   keeps its order and nothing waits for a lift. Sliding never cancels a key: nothing on this
///   keyboard starts with a swipe. (It sent on release and cancelled a key whose finger slid 6 pt
///   off, which reordered fast two-thumb typing and dropped keys on a thumb roll — 2026-11-30.)
///   A modifier stays held wherever the finger goes.
/// - ⌫ and the arrows send on landing and, held for 0.35 s, every 80 ms after that (`RepeatKey`'s
///   timing).
/// - Modifiers (D7): each is off, once or locked, and held while a finger is on it. A tap turns
///   off into once; a second tap within 300 ms locks; a later tap, or a tap on a lock, turns it
///   off. A key sent while a modifier is held applies it and uses that hold, and lifting a used
///   hold leaves the modifier as it was. Every key sent clears the once modifiers. ⇪ toggles ⇧
///   between off and locked.
/// - Space only types a space; talking is the page's floating voice key.
/// - `/` (with `onSlashHold` set) is the one key that decides on lift: held for
///   `SlashKey.holdDelay` it calls `onSlashHold` and types nothing, otherwise lifting types it.
final class FullKeyBlockView: UIView {
    /// The grid's width in columns: a letter key takes 4.
    static let columns: CGFloat = 58
    static let rowGap: CGFloat = 6
    /// Each key's inset from its columns on either side.
    static let keyMargin: CGFloat = 3
    static let keyRadius: CGFloat = 12
    /// The whole keyboard while the terminal is not running.
    static let inertAlpha: CGFloat = 0.45
    static let pressedAlpha: CGFloat = 0.6
    /// Two taps on a modifier within this long lock it.
    static let lockInterval: TimeInterval = 0.3

    /// The block's height for a row height of `keyHeight`.
    static func height(keyHeight: CGFloat) -> CGFloat {
        keyHeight * CGFloat(rows.count) + rowGap * CGFloat(rows.count - 1)
    }

    /// A row item: a key and its width in columns, or an empty span.
    private enum Item {
        case key(FullKey, span: Int)
        case gap(Int)
    }

    private static func characters(_ pairs: [(String, String)]) -> [Item] {
        pairs.map { .key(.character(base: $0.0, shifted: $0.1), span: 4) }
    }

    private static func letters(_ letters: String) -> [Item] {
        letters.map { .key(.letter(String($0)), span: 4) }
    }

    private static let rows: [[Item]] = [
        characters([
            ("`", "~"), ("1", "!"), ("2", "@"), ("3", "#"), ("4", "$"), ("5", "%"), ("6", "^"),
            ("7", "&"), ("8", "*"), ("9", "("), ("0", ")"), ("-", "_"), ("=", "+"),
        ]) + [.key(.backspace, span: 6)],
        [.key(.tab, span: 6)] + letters("qwertyuiop") + characters([("[", "{"), ("]", "}"), ("\\", "|")]),
        [.key(.capsLock, span: 7)] + letters("asdfghjkl") + characters([(";", ":"), ("'", "\"")])
            + [.key(.enter, span: 7)],
        // ↑ straight above ↓; no right ⇧, so the corner above → stays empty (mockup).
        [.key(.modifier(.shift), span: 8)] + letters("zxcvbnm")
            + characters([(",", "<"), (".", ">"), ("/", "?")])
            + [.key(.arrow(.up), span: 5), .gap(5)],
        // Space centred on the board: 15 columns either side of it.
        [
            .key(.modifier(.control), span: 8), .key(.modifier(.option), span: 7), .key(.space, span: 28),
            .key(.arrow(.left), span: 5), .key(.arrow(.down), span: 5), .key(.arrow(.right), span: 5),
        ],
    ]

    /// A key's place on the grid.
    private struct Slot {
        let key: FullKey
        let row: Int
        let column: Int
        let span: Int
    }

    private static let slots: [Slot] = rows.enumerated().flatMap { entry -> [Slot] in
        let (row, items) = entry
        var column = 0
        var slots: [Slot] = []
        for item in items {
            switch item {
            case .key(let key, let span):
                slots.append(Slot(key: key, row: row, column: column, span: span))
                column += span
            case .gap(let span):
                column += span
            }
        }
        return slots
    }

    /// The modifier state of D7, apart from holding.
    private enum Latch {
        case off, once, locked
    }

    /// One finger on the block.
    @MainActor
    private final class TrackedTouch {
        let slot: Int
        /// `/` held into Claude's command panel: lifting types nothing.
        var cancelled = false
        /// A modifier hold that applied to a key: lifting leaves the modifier as it was.
        var used = false
        var timers: [Task<Void, Never>] = []

        init(slot: Int) {
            self.slot = slot
        }

        func stopTimers() {
            timers.forEach { $0.cancel() }
            timers = []
        }
    }

    // MARK: Inputs

    var keyHeight: CGFloat = FullTerminalKeyboard.keyHeight {
        didSet {
            guard keyHeight != oldValue else { return }
            setNeedsLayout()
        }
    }

    /// The terminal runs: keys send. Otherwise the block dims and ignores new touches.
    var isActive = true {
        didSet {
            guard isActive != oldValue else { return }
            alpha = isActive ? 1 : Self.inertAlpha
            if !isActive { cancelAllTouches() }
            refresh()
        }
    }

    /// A key was sent: the key, the modifiers that apply, and whether it is a held key's repeat.
    var onPress: (FullKey, FullKeyModifiers, Bool) -> Void = { _, _, _ in }
    /// `/` held: Claude's command panel. Nil leaves `/` a plain key.
    var onSlashHold: (() -> Void)?

    /// The `/` key (shifted `?`).
    private static let slashKey = FullKey.character(base: "/", shifted: "?")

    // MARK: State

    private var caps: [FullKeyCapView] = []
    private var accessibilityKeys: [FullKeyAccessibilityElement] = []
    private var tracked: [ObjectIdentifier: TrackedTouch] = [:]
    private var latches: [FullKeyModifier: Latch] = [:]
    private var lastTap: [FullKeyModifier: TimeInterval] = [:]

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        pullPan.maximumNumberOfTouches = 1
        // Keys send the moment a finger lands: the recogniser must not hold touches back.
        pullPan.delaysTouchesBegan = false
        pullPan.delaysTouchesEnded = false
        pullPan.cancelsTouchesInView = true
        addGestureRecognizer(pullPan)
        backgroundColor = .clear
        caps = Self.slots.map { FullKeyCapView(key: $0.key) }
        caps.forEach(addSubview)
        isAccessibilityElement = false
        accessibilityKeys = Self.slots.indices.map { index in
            let element = FullKeyAccessibilityElement(accessibilityContainer: self)
            element.onActivate = { [weak self] in self?.activate(index) ?? false }
            return element
        }
        accessibilityElements = accessibilityKeys
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // MARK: Layout

    /// Where the key of `slot` is drawn.
    private func keyFrame(_ slot: Slot) -> CGRect {
        let unit = bounds.width / Self.columns
        return CGRect(
            x: CGFloat(slot.column) * unit + Self.keyMargin,
            y: CGFloat(slot.row) * (keyHeight + Self.rowGap),
            width: max(0, CGFloat(slot.span) * unit - Self.keyMargin * 2),
            height: keyHeight
        )
    }

    /// The area that picks the key of `slot` on touch down: its columns and half the row gaps,
    /// so a finger landing between two keys still presses one.
    private func touchArea(_ slot: Slot) -> CGRect {
        let unit = bounds.width / Self.columns
        let top = CGFloat(slot.row) * (keyHeight + Self.rowGap) - Self.rowGap / 2
        return CGRect(
            x: CGFloat(slot.column) * unit,
            y: top,
            width: CGFloat(slot.span) * unit,
            height: keyHeight + Self.rowGap
        )
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        for (index, slot) in Self.slots.enumerated() {
            let frame = keyFrame(slot)
            caps[index].frame = frame
            accessibilityKeys[index].accessibilityFrameInContainerSpace = frame
        }
    }

    private func slotIndex(at point: CGPoint) -> Int? {
        Self.slots.firstIndex { touchArea($0).contains(point) }
    }

    // MARK: Touches

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            begin(touch)
        }
        refresh()
    }

    /// A finger that slides is still on its key: nothing to do. Overridden so the moves are not
    /// passed up to a responder that never saw the touch begin.
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {}

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            guard let entry = tracked.removeValue(forKey: ObjectIdentifier(touch)) else { continue }
            end(entry)
        }
        refresh()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            guard let entry = tracked.removeValue(forKey: ObjectIdentifier(touch)) else { continue }
            entry.stopTimers()
        }
        refresh()
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        // Taken off screen mid-press: a held key must stop repeating.
        if newWindow == nil { cancelAllTouches() }
    }

    /// Drops every finger as if the system cancelled them.
    // MARK: Pull drag

    /// A downward drag over the block pushes the keyboard back into the dock, under the finger:
    /// its vertical translation so far in window coordinates, then its predicted end.
    var onPullDrag: ((CGFloat) -> Void)?
    var onPullDragEnd: ((CGFloat) -> Void)?
    private lazy var pullPan = UIPanGestureRecognizer(target: self, action: #selector(pullPanChanged))

    /// Only a drag that sets off mostly downwards.
    override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard recognizer === pullPan else { return super.gestureRecognizerShouldBegin(recognizer) }
        let velocity = pullPan.velocity(in: nil)
        return velocity.y > 0 && velocity.y > abs(velocity.x) * 1.5
    }

    @objc private func pullPanChanged(_ pan: UIPanGestureRecognizer) {
        let translation = pan.translation(in: nil).y
        switch pan.state {
        case .began:
            // The key under the finger has already been sent (keys answer on touch-down); the
            // rest of the touch, repeats included, stops here.
            cancelAllTouches()
            onPullDrag?(translation)
        case .changed:
            onPullDrag?(translation)
        case .ended:
            // Where a flick would carry on to, as SwiftUI predicts a drag's end.
            onPullDragEnd?(translation + pan.velocity(in: nil).y * 0.25)
        case .cancelled, .failed:
            onPullDragEnd?(translation)
        default:
            break
        }
    }

    func cancelAllTouches() {
        for entry in tracked.values {
            entry.stopTimers()
        }
        tracked.removeAll()
        refresh()
    }

    /// A finger lands: every key but a modifier, ⇪ and a `/` that may open the command panel
    /// sends now.
    private func begin(_ touch: UITouch) {
        guard isActive, let index = slotIndex(at: touch.location(in: self)) else { return }
        let entry = TrackedTouch(slot: index)
        tracked[ObjectIdentifier(touch)] = entry
        let key = Self.slots[index].key
        switch key {
        case .modifier, .capsLock:
            break
        case Self.slashKey where onSlashHold != nil:
            scheduleSlashHold(entry)
        default:
            send(key, repeated: false)
            if key.repeats { scheduleRepeat(entry, key: key) }
        }
    }

    /// `/` held for the hold delay: the finger is spent on Claude's command panel, and lifting it
    /// types nothing.
    private func scheduleSlashHold(_ entry: TrackedTouch) {
        entry.timers.append(Task { [weak self, weak entry] in
            try? await Task.sleep(for: SlashKey.holdDelay)
            guard !Task.isCancelled, let self, let entry, !entry.cancelled else { return }
            entry.cancelled = true
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            self.refresh()
            self.onSlashHold?()
        })
    }

    /// A finger lifts: a modifier or ⇪ takes its tap, a `/` that did not open the panel types.
    private func end(_ entry: TrackedTouch) {
        entry.stopTimers()
        guard !entry.cancelled else { return }
        let key = Self.slots[entry.slot].key
        switch key {
        case .modifier(let modifier):
            if !entry.used { tapModifier(modifier) }
        case .capsLock:
            toggleCapsLock()
        case Self.slashKey where onSlashHold != nil:
            send(key, repeated: false)
        default:
            break
        }
    }

    /// ⌫ or an arrow held past the hold delay repeats until the finger lifts. The first press
    /// was sent on landing.
    private func scheduleRepeat(_ entry: TrackedTouch, key: FullKey) {
        let interval = Duration.seconds(RepeatKey.repeatInterval)
        entry.timers.append(Task { [weak self] in
            try? await Task.sleep(for: RepeatKey.holdDelay)
            while !Task.isCancelled, let self {
                self.send(key, repeated: true)
                try? await Task.sleep(for: interval)
            }
        })
    }

    // MARK: Modifiers and sending

    private func latch(_ modifier: FullKeyModifier) -> Latch {
        latches[modifier] ?? .off
    }

    /// A finger is on `modifier` (and was not cancelled).
    private func held(_ modifier: FullKeyModifier) -> Bool {
        tracked.values.contains { !$0.cancelled && Self.slots[$0.slot].key == .modifier(modifier) }
    }

    private func applies(_ modifier: FullKeyModifier) -> Bool {
        latch(modifier) != .off || held(modifier)
    }

    private func tapModifier(_ modifier: FullKeyModifier) {
        let now = CACurrentMediaTime()
        switch latch(modifier) {
        case .locked:
            latches[modifier] = .off
        case .once:
            let recent = now - (lastTap[modifier] ?? 0) < Self.lockInterval
            latches[modifier] = recent ? .locked : .off
        case .off:
            latches[modifier] = .once
        }
        lastTap[modifier] = now
    }

    private func toggleCapsLock() {
        latches[.shift] = latch(.shift) == .locked ? .off : .locked
    }

    /// Sends `key` with the modifiers that apply now, then clears the once modifiers and marks
    /// the held ones used.
    private func send(_ key: FullKey, repeated: Bool) {
        let modifiers = FullKeyModifiers(shift: applies(.shift), ctrl: applies(.control), alt: applies(.option))
        onPress(key, modifiers, repeated)
        for modifier in FullKeyModifier.allCases where latch(modifier) == .once {
            latches[modifier] = .off
        }
        for entry in tracked.values where !entry.cancelled {
            if case .modifier = Self.slots[entry.slot].key { entry.used = true }
        }
        refresh()
    }

    /// VoiceOver's activation: a tap on the key.
    private func activate(_ index: Int) -> Bool {
        guard isActive else { return false }
        let key = Self.slots[index].key
        switch key {
        case .modifier(let modifier):
            tapModifier(modifier)
        case .capsLock:
            toggleCapsLock()
        default:
            send(key, repeated: false)
        }
        refresh()
        return true
    }

    // MARK: Drawing

    /// Brings every cap and accessibility element in line with the state.
    private func refresh() {
        let shifted = applies(.shift)
        let pressed = Set(tracked.values.filter { !$0.cancelled }.map(\.slot))
        for (index, slot) in Self.slots.enumerated() {
            var state = FullKeyCapView.State()
            state.pressed = pressed.contains(index)
            state.shifted = shifted
            switch slot.key {
            case .modifier(let modifier):
                state.locked = latch(modifier) == .locked
                state.highlighted = applies(modifier)
            case .capsLock:
                state.locked = latch(.shift) == .locked
                state.highlighted = state.locked
            default:
                break
            }
            caps[index].state = state
            accessibilityKeys[index].update(key: slot.key, state: state, enabled: isActive)
        }
    }
}

// MARK: - A key cap

/// One key's cap on the block: never touched itself, the block follows the fingers.
private final class FullKeyCapView: UIView {
    struct State: Equatable {
        var pressed = false
        /// ⇧ applies: letters upper case, the shifted character large.
        var shifted = false
        /// A modifier that applies (once, held or locked): drawn inverted.
        var highlighted = false
        /// A locked modifier (or ⇪ while ⇧ is locked): inverted with a bar under the glyph.
        var locked = false
    }

    var state = State() {
        didSet {
            guard state != oldValue else { return }
            apply()
        }
    }

    let key: FullKey
    /// The key's glyph or word; on a number or symbol key, the unshifted character.
    private let main = UILabel()
    /// A number or symbol key's shifted character, above `main`.
    private let alternate = UILabel()
    /// Under a locked modifier's glyph.
    private let lockBar = UIView()

    private static let input = UIColor(Theme.input)
    private static let function = UIColor(Theme.secondarySurface)
    private static let border = UIColor(Theme.border)
    private static let foreground = UIColor(Theme.foreground)
    private static let muted = UIColor(Theme.mutedForeground)
    private static let primary = UIColor(Theme.primary)
    private static let primaryForeground = UIColor(Theme.primaryForeground)

    init(key: FullKey) {
        self.key = key
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        layer.cornerRadius = FullKeyBlockView.keyRadius
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        for label in [main, alternate] {
            label.textAlignment = .center
            label.adjustsFontSizeToFitWidth = true
            label.minimumScaleFactor = 0.6
            addSubview(label)
        }
        alternate.isHidden = true
        lockBar.layer.cornerRadius = 1.25
        lockBar.isHidden = true
        addSubview(lockBar)
        switch key {
        case .character:
            alternate.isHidden = false
        case .space:
            main.text = "space"
            main.font = Theme.Fonts.FullKeyboard.function
        case .tab:
            main.text = "tab"
            main.font = Theme.Fonts.FullKeyboard.function
        case .modifier(.control):
            main.text = "ctrl"
            main.font = Theme.Fonts.FullKeyboard.function
        default:
            main.text = Self.glyph(key)
            main.font = Theme.Fonts.FullKeyboard.symbol
        }
        apply()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// A one-glyph key's cap.
    private static func glyph(_ key: FullKey) -> String {
        switch key {
        case .enter: "⏎"
        case .backspace: "⌫"
        case .capsLock: "⇪"
        case .modifier(.shift): "⇧"
        case .modifier(.option): "⌥"
        case .arrow(.up): "↑"
        case .arrow(.down): "↓"
        case .arrow(.left): "←"
        case .arrow(.right): "→"
        default: ""
        }
    }

    private var isFunction: Bool {
        switch key {
        case .character, .letter, .space, .enter: false
        default: true
        }
    }

    private func apply() {
        let inverted = state.highlighted || state.locked || key == .enter
        let fill: UIColor
        let stroke: UIColor
        let ink: UIColor
        if inverted {
            fill = Self.primary
            stroke = .clear
            ink = Self.primaryForeground
        } else {
            fill = isFunction ? Self.function : Self.input
            stroke = Self.border
            ink = key == .space ? Self.muted : Self.foreground
        }
        backgroundColor = fill
        layer.borderColor = stroke.cgColor
        main.textColor = ink
        lockBar.backgroundColor = ink
        lockBar.isHidden = !state.locked

        switch key {
        case .letter(let letter):
            main.text = state.shifted ? letter.uppercased() : letter
            main.font = Theme.Fonts.FullKeyboard.letter
        case .character(let base, let shifted):
            // The shifted character stays above the base one; ⇧ swaps which one is large.
            alternate.text = shifted
            main.text = base
            alternate.font = state.shifted ? Theme.Fonts.FullKeyboard.character : Theme.Fonts.FullKeyboard.alternate
            alternate.textColor = state.shifted ? Self.foreground : Self.muted
            main.font = state.shifted ? Theme.Fonts.FullKeyboard.alternate : Theme.Fonts.FullKeyboard.character
            main.textColor = state.shifted ? Self.muted : Self.foreground
        default:
            break
        }

        UIView.animate(withDuration: 0.08, delay: 0, options: [.beginFromCurrentState, .curveEaseOut]) {
            self.alpha = self.state.pressed ? FullKeyBlockView.pressedAlpha : 1
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inset = bounds.insetBy(dx: 4, dy: 2)
        switch key {
        case .character:
            let top = alternate.sizeThatFits(inset.size)
            let bottom = main.sizeThatFits(inset.size)
            let gap: CGFloat = 3
            let total = top.height + gap + bottom.height
            let y = bounds.midY - total / 2
            alternate.frame = CGRect(x: inset.minX, y: y, width: inset.width, height: top.height)
            main.frame = CGRect(x: inset.minX, y: y + top.height + gap, width: inset.width, height: bottom.height)
        default:
            main.frame = inset
        }
        lockBar.frame = CGRect(x: bounds.midX - 8, y: bounds.maxY - 7 - 2.5, width: 16, height: 2.5)
    }
}

// MARK: - Accessibility

/// One key for VoiceOver: its frame on the block, its name, and a tap as its activation.
private final class FullKeyAccessibilityElement: UIAccessibilityElement {
    var onActivate: () -> Bool = { false }

    override func accessibilityActivate() -> Bool {
        onActivate()
    }

    func update(key: FullKey, state: FullKeyCapView.State, enabled: Bool) {
        accessibilityLabel = Self.label(key, shifted: state.shifted)
        accessibilityTraits = enabled ? [.keyboardKey] : [.keyboardKey, .notEnabled]
        switch key {
        case .modifier, .capsLock:
            accessibilityValue = state.locked ? "已锁定" : state.highlighted ? "生效一次" : nil
            if state.highlighted { accessibilityTraits.insert(.selected) }
        default:
            accessibilityValue = nil
        }
    }

    private static func label(_ key: FullKey, shifted: Bool) -> String {
        switch key {
        case .letter(let letter): shifted ? letter.uppercased() : letter
        case .character(let base, let alternate): shifted ? alternate : base
        case .tab: "Tab"
        case .enter: "回车"
        case .backspace: "删除"
        case .space: "空格"
        case .arrow(.up): "上"
        case .arrow(.down): "下"
        case .arrow(.left): "左"
        case .arrow(.right): "右"
        case .modifier(.shift): "Shift"
        case .modifier(.control): "Control"
        case .modifier(.option): "Option"
        case .capsLock: "大写锁定"
        }
    }
}
