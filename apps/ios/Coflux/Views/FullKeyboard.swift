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
/// - Five Mac rows, one UIKit touch surface (`FullKeyBlockView`), so several fingers can press at
///   once (hold ctrl, tap c) and keys send the moment a finger lands. esc leads the number row,
///   which has no ` or = (the owner dropped them), and 粘贴 sits in the corner above →. There is no row of shortcuts above them (it went on
///   2026-12-20: ^C and ⇧⇥ are chords here, writing is the voice key's tap).
/// - A drag down anywhere on it pushes it back into the dock.
/// - `/` held opens Claude's command panel while the terminal runs Claude.
struct FullTerminalKeyboard: View {
    let client: CofluxClient
    let task: Coflux_V1_Task?
    /// A downward drag on the keys: the page moves the keyboard with the finger (translation),
    /// and settles it when the drag ends (predicted end translation).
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

    /// The whole keyboard's height: the five Mac rows.
    static var height: CGFloat {
        topPadding + FullKeyBlockView.height(keyHeight: keyHeight) + bottomPadding
    }

    private var sender: TerminalKeySender {
        TerminalKeySender(client: client, task: task)
    }

    private var running: Bool {
        sender.sessionID != nil
    }

    var body: some View {
        FullKeyBlock(
            sender: sender,
            keyHeight: Self.keyHeight,
            onSent: onKeySent,
            onSlashHold: commandsEnabled ? onCommands : nil,
            onPullDrag: onPullDrag,
            onPullDragEnd: onPullDragEnd
        )
        .frame(height: FullKeyBlockView.height(keyHeight: Self.keyHeight))
        .padding(.horizontal, TerminalInputArea.sideInset)
        .padding(.top, Self.topPadding)
        .padding(.bottom, Self.bottomPadding)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.background)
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
        view.onLand = {
            Self.haptic.impactOccurred()
            Self.haptic.prepare()
        }
        view.onSlashHold = onSlashHold
        view.onPullDrag = onPullDrag
        view.onPullDragEnd = onPullDragEnd
    }

    static func dismantleUIView(_ view: FullKeyBlockView, coordinator: ()) {
        view.cancelAllTouches()
    }

    /// One generator for the block, kept prepared and played as a finger lands (`onLand`): a
    /// generator made at the press wakes the Taptic Engine late, so the tap is felt after the key
    /// (2026-11-30).
    private static let haptic = UIImpactFeedbackGenerator(style: .light)

    /// Encodes with the active terminal's modes as they are now, then sends.
    private static func press(
        _ key: FullKey,
        modifiers: FullKeyModifiers,
        repeated: Bool,
        sender: TerminalKeySender
    ) {
        let registry = TerminalModeRegistry.shared
        let taskID = sender.task?.id
        if key == .paste {
            guard sender.sessionID != nil, !sender.uploading else { return }
            sender.paste()
            return
        }
        guard let sessionID = sender.sessionID,
              let bytes = FullKeyEncoder.bytes(
                  for: key,
                  modifiers: modifiers,
                  applicationCursor: taskID.map { registry.applicationCursor(taskID: $0) } ?? false,
                  keyboardEnhanced: taskID.map { registry.keyboardEnhanced(taskID: $0) } ?? false
              ) else { return }
        sender.client.sendInput(sessionID: sessionID, bytes)
    }
}

// MARK: - The key block (UIKit touch surface)

/// The keyboard's five Mac rows as one multi-touch surface (D3): it lays the keys out on a grid of
/// 58 columns and follows every finger itself, so a modifier held by one finger applies to a key
/// tapped by another, as on a hardware keyboard.
///
///     esc 1 2 3 4 5 6 7 8 9 0 - ⌫
///     tab q w e r t y u i o p [ ] \
///     ⇪ a s d f g h j k l ; ' ⏎
///     ⇧ z x c v b n m , . / ↑ 粘贴
///     ctrl ⌥ space ← ↓ →
///
/// - A key sends when its finger lifts, or sooner, the moment another finger lands, so fast
///   typing and thumb rolls keep their order (the system keyboard's rule). Its haptic and its
///   pressed look come on landing. Sliding sideways never cancels a key. (Until 2026-12-20 keys
///   sent on landing, which typed a character at the start of every drag that puts the keyboard
///   away; before 2026-11-30 they sent on release only and dropped a key whose finger slid 6 pt.)
/// - A flick up on a letter, number or symbol key types its shifted character.
/// - A drag down anywhere puts the keyboard away (`onPullDrag`) and types nothing.
/// - ⌫ and the arrows send on lift too and, held for 0.35 s, start repeating every 80 ms
///   (`RepeatKey`'s timing).
/// - Modifiers (D7): each is off, once or locked, and held while a finger is on it. A tap turns
///   off into once; a second tap within 300 ms locks; a later tap, or a tap on a lock, turns it
///   off. A key sent while a modifier is held applies it and uses that hold, and lifting a used
///   hold leaves the modifier as it was. Every key sent clears the once modifiers.
/// - Space only types a space; talking is the page's floating voice key.
/// - `/` (with `onSlashHold` set) held for `SlashKey.holdDelay` calls `onSlashHold` and types
///   nothing.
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
        // No ` or = (dropped by the owner on 2026-12-20): esc takes the corner, as wide as tab.
        [.key(.escape, span: 6)] + characters([
            ("1", "!"), ("2", "@"), ("3", "#"), ("4", "$"), ("5", "%"), ("6", "^"),
            ("7", "&"), ("8", "*"), ("9", "("), ("0", ")"), ("-", "_"),
        ]) + [.key(.backspace, span: 8)],
        [.key(.tab, span: 6)] + letters("qwertyuiop") + characters([("[", "{"), ("]", "}"), ("\\", "|")]),
        [.key(.capsLock, span: 7)] + letters("asdfghjkl") + characters([(";", ":"), ("'", "\"")])
            + [.key(.enter, span: 7)],
        // ↑ straight above ↓; no right ⇧, so the corner above → takes 粘贴.
        [.key(.modifier(.shift), span: 8)] + letters("zxcvbnm")
            + characters([(",", "<"), (".", ">"), ("/", "?")])
            + [.key(.arrow(.up), span: 5), .key(.paste, span: 5)],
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
        /// A key that has landed and not sent yet.
        var pending = false
        /// The modifiers that applied when the key landed: the ones it sends with.
        var modifiers = FullKeyModifiers()
        /// Where the finger landed, for the flick up.
        var start = CGPoint.zero
        /// Landing order: pending keys send in it.
        var order = 0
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
    /// A finger landed on a key that will send: the haptic.
    var onLand: () -> Void = {}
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

    /// How far up a finger travels before its key types the shifted character.
    private static let flickDistance: CGFloat = 16

    /// A finger that slides is still on its key. A slide up far enough is a flick: the key sends
    /// its shifted character now.
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            guard let entry = tracked[ObjectIdentifier(touch)], entry.pending, !entry.cancelled else { continue }
            switch Self.slots[entry.slot].key {
            case .letter, .character:
                let point = touch.location(in: self)
                let rise = entry.start.y - point.y
                guard rise > Self.flickDistance, rise > abs(point.x - entry.start.x) * 1.2 else { continue }
                commit(entry, shifted: true)
            default:
                continue
            }
        }
    }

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
            // The key under the finger has not sent yet, and now never will.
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

    /// A finger lands. The keys still waiting send first, so order is the order of landing; then
    /// this one waits for its lift (a modifier and ⇪ act on lift as before).
    private func begin(_ touch: UITouch) {
        guard isActive, let index = slotIndex(at: touch.location(in: self)) else { return }
        commitPending()
        let entry = TrackedTouch(slot: index)
        tracked[ObjectIdentifier(touch)] = entry
        let key = Self.slots[index].key
        switch key {
        case .modifier, .capsLock:
            return
        default:
            break
        }
        landings += 1
        entry.order = landings
        entry.start = touch.location(in: self)
        entry.pending = true
        entry.modifiers = FullKeyModifiers(
            shift: applies(.shift), ctrl: applies(.control), alt: applies(.option)
        )
        // The held modifiers are spent on this key, even if they lift before it does.
        for other in tracked.values where !other.cancelled {
            if case .modifier = Self.slots[other.slot].key { other.used = true }
        }
        onLand()
        if key == Self.slashKey, onSlashHold != nil {
            scheduleSlashHold(entry)
        } else if key.repeats {
            scheduleRepeat(entry, key: key)
        }
    }

    private var landings = 0

    /// Sends every key that is still waiting, in landing order.
    private func commitPending() {
        for entry in tracked.values.filter({ $0.pending && !$0.cancelled }).sorted(by: { $0.order < $1.order }) {
            commit(entry)
        }
    }

    /// Sends a waiting key, once. `shifted` is the flick up.
    private func commit(_ entry: TrackedTouch, shifted: Bool = false) {
        guard entry.pending, !entry.cancelled else { return }
        entry.pending = false
        entry.stopTimers()
        var modifiers = entry.modifiers
        if shifted { modifiers.shift = true }
        send(Self.slots[entry.slot].key, modifiers: modifiers, repeated: false)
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

    /// A finger lifts: a modifier or ⇪ takes its tap, a key still waiting sends.
    private func end(_ entry: TrackedTouch) {
        guard !entry.cancelled else {
            entry.stopTimers()
            return
        }
        switch Self.slots[entry.slot].key {
        case .modifier(let modifier):
            if !entry.used { tapModifier(modifier) }
        case .capsLock:
            toggleCapsLock()
        default:
            commit(entry)
        }
        entry.stopTimers()
    }

    /// ⌫ or an arrow held past the hold delay starts repeating until the finger lifts; lifted
    /// before that, it sends once like any key.
    private func scheduleRepeat(_ entry: TrackedTouch, key: FullKey) {
        let interval = Duration.seconds(RepeatKey.repeatInterval)
        entry.timers.append(Task { [weak self, weak entry] in
            try? await Task.sleep(for: RepeatKey.holdDelay)
            while !Task.isCancelled, let self, let entry, !entry.cancelled {
                let first = entry.pending
                entry.pending = false
                self.send(key, modifiers: entry.modifiers, repeated: !first)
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

    /// Sends `key` with the modifiers that apply now (VoiceOver's activation).
    private func send(_ key: FullKey, repeated: Bool) {
        let modifiers = FullKeyModifiers(shift: applies(.shift), ctrl: applies(.control), alt: applies(.option))
        send(key, modifiers: modifiers, repeated: repeated)
    }

    /// Sends `key`, then clears the once modifiers and marks the held ones used.
    private func send(_ key: FullKey, modifiers: FullKeyModifiers, repeated: Bool) {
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
        case .escape:
            main.text = "esc"
            main.font = Theme.Fonts.FullKeyboard.function
        case .paste:
            // The outline clipboard, drawn in the label's colour.
            let symbol = UIImage(
                systemName: "clipboard",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .regular)
            )
            if let symbol {
                main.attributedText = NSAttributedString(attachment: NSTextAttachment(image: symbol))
            } else {
                main.text = "粘贴"
                main.font = Theme.Fonts.FullKeyboard.function
            }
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
        case .escape: "Escape"
        case .paste: "粘贴"
        }
    }
}
