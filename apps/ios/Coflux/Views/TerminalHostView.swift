import CofluxClientCore
import SwiftUI
import SwiftTerm

/// 激活终端的能力注册表：输入板据此决定方向键序列（DECCKM，plan 053）；
/// 滚到底浮键经此触达激活任务的 TerminalView（plan 056）。The full keyboard also reads whether
/// the program pushed kitty keyboard flags, which changes what ⇧⏎ and ⌥⏎ send.
///
/// Process-wide and keyed by task id, so with several windows two terminal views of one task can
/// overlap for a moment: SwiftUI does not order one window's `dismantleUIView` against another
/// window's `updateUIView`. Every entry therefore carries its registrant's token, the same way
/// `CofluxClient` guards its session consumers: a view that lost the terminal cannot unregister
/// (or overwrite) the entry of the view that now owns it (plan D12).
@MainActor
final class TerminalModeRegistry {
    static let shared = TerminalModeRegistry()

    private struct Entry {
        let token: UUID
        let applicationCursor: () -> Bool
        let keyboardEnhanced: () -> Bool
        let scrollToBottom: () -> Void
        let focus: () -> Void
    }

    private var entries: [String: Entry] = [:]
    /// A terminal asked to take first responder before its view registered.
    private var pendingFocus: String?

    func register(
        taskID: String,
        token: UUID,
        applicationCursor: @escaping () -> Bool,
        keyboardEnhanced: @escaping () -> Bool,
        scrollToBottom: @escaping () -> Void,
        focus: @escaping () -> Void
    ) {
        entries[taskID] = Entry(
            token: token,
            applicationCursor: applicationCursor,
            keyboardEnhanced: keyboardEnhanced,
            scrollToBottom: scrollToBottom,
            focus: focus
        )
        if pendingFocus == taskID {
            pendingFocus = nil
            focusSoon(focus)
        }
    }

    /// Makes the terminal's view first responder, so the system presents its input view (the
    /// tall layout's keyboard). A view that has not registered yet takes it when it does.
    func focus(taskID: String) {
        if let entry = entries[taskID] {
            pendingFocus = nil
            focusSoon(entry.focus)
        } else {
            pendingFocus = taskID
        }
    }

    /// Outside the current SwiftUI update: taking first responder posts the keyboard's
    /// notifications at once, and the page sets its state from them.
    private func focusSoon(_ focus: @escaping () -> Void) {
        DispatchQueue.main.async { focus() }
    }

    /// Removes the entry only while it is still the caller's.
    func unregister(taskID: String, token: UUID) {
        guard entries[taskID]?.token == token else { return }
        entries[taskID] = nil
    }

    func applicationCursor(taskID: String) -> Bool {
        entries[taskID]?.applicationCursor() ?? false
    }

    /// Whether the terminal's program pushed any kitty keyboard enhancement flags.
    func keyboardEnhanced(taskID: String) -> Bool {
        entries[taskID]?.keyboardEnhanced() ?? false
    }

    func scrollToBottom(taskID: String) {
        entries[taskID]?.scrollToBottom()
    }
}

/// SwiftTerm TerminalView 的 SwiftUI 宿主。职责：
/// - 按 task.sessionID 绑定/换绑 session consumer（replace 帧先 resetToInitialState 再 feed）
/// - 硬件键盘输入 → client.sendInput；布局变化 → client.resizeSession + 上报 dims 给详情页
/// - RUNNING 任务在绑定时以终端实际 dims 发起 attach（client.startTask 内部路由）
struct TerminalHostView: UIViewRepresentable {
    let client: CofluxClient
    /// The window this view lives in, checked against the ownership registry: a view whose window
    /// no longer owns the terminal (it is about to be replaced by a placeholder) neither binds,
    /// registers, nor resizes the PTY. Absent outside a scene shell, where the view always owns.
    @Environment(TerminalOwnership.self) private var ownership: TerminalOwnership?
    @Environment(SceneNavigation.self) private var navigation: SceneNavigation?
    let taskID: String
    let sessionID: String?
    var onSizeChanged: ((UInt32, UInt32) -> Void)?
    /// 离底态变化上报（plan 056）：true = 已在底部。详情页据此显隐滚到底浮键
    var onAtBottomChanged: ((Bool) -> Void)?
    /// The keyboard the system presents while this view is first responder (the tall layout's
    /// `TerminalKeyboardPanel`); nil keeps the system keyboard away (plan 053).
    var keyboard: UIView?
    /// The empty height under the terminal's lowest written row (or its cursor's row, if lower),
    /// as displayed: the tall layout pushes the terminal up only as far as its keyboard would
    /// cover that row. Reported at most once per run-loop turn, and only while set, so the
    /// terminals the page does not need never copy their screen.
    var onContentGapChanged: ((CGFloat) -> Void)?

    /// ANSI 16 色对齐 web xterm theme（terminal-pane.tsx:197-211）。web 未指定的
    /// bright 位沿用 normal 同色（brightBlack/brightWhite 例外），保持双端观感一致。
    private static let webAnsiPalette: [SwiftTerm.Color] = [
        0x1A1A1A, 0xE05C6A, 0x4FAE6E, 0xC9A227, 0x6B9BD1, 0xB07CC6, 0x56B6C2, 0xD4D4D4,
        0x6A6A6A, 0xE05C6A, 0x4FAE6E, 0xC9A227, 0x6B9BD1, 0xB07CC6, 0x56B6C2, 0xFFFFFF,
    ].map { (rgb: UInt32) in
        SwiftTerm.Color(
            red: UInt16((rgb >> 16) & 0xFF) * 257,
            green: UInt16((rgb >> 8) & 0xFF) * 257,
            blue: UInt16(rgb & 0xFF) * 257
        )
    }

    func makeUIView(context: Context) -> TerminalView {
        let view = CofluxTerminalView(frame: .zero)
        // 纯显示化（plan 053）：inputView 置空视图挡系统键盘（点按不再弹）、
        // 置 nil 去内置快捷条；保留 firstResponder → 长按选择/拷贝、外接硬件
        // 键盘直通不受影响。软键盘输入一律走 TerminalInputArea。The tall layout gives its
        // own keyboard instead (`keyboard`), which the system presents in the keyboard's place.
        view.inputView = keyboard ?? context.coordinator.blankInput
        view.inputAccessoryView = nil
        // 点状态栏回顶是 UIScrollView 系统默认，终端场景纯误触源（plan 056）；
        // 反向的滚到底走右下浮键
        view.scrollsToTop = false
        // No rubber band: a flick that reaches the bottom switches SwiftTerm back to following
        // the output, and it then pins the offset to the bottom while the bounce animation pulls
        // the other way — the view knocks against the bottom several times (seen on the Duo).
        view.bounces = false
        view.terminalDelegate = context.coordinator
        // 字体/光标/配色对齐 web 终端（bar 光标；iOS 的 monospacedSystemFont
        // 即 SF Mono，与 web 首选字体同族）。字号 13 而非 web 的 12：
        // 手机阅读距离更远，用户实测 12 偏小（2026-07-26）
        view.font = UIFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        view.backgroundColor = Theme.terminalUIColor
        view.nativeBackgroundColor = Theme.terminalUIColor
        view.nativeForegroundColor = Theme.terminalForegroundUIColor
        view.caretColor = Theme.terminalForegroundUIColor
        view.installColors(Self.webAnsiPalette)
        view.setCursorStyle(.blinkBar)
        context.coordinator.terminalView = view
        context.coordinator.isOwner = ownerCheck()
        return view
    }

    func updateUIView(_ uiView: TerminalView, context: Context) {
        let coordinator = context.coordinator
        coordinator.taskID = taskID
        coordinator.isOwner = ownerCheck()
        coordinator.bind(sessionID: sessionID)
        coordinator.onContentGapChanged = onContentGapChanged
        // The layout changed into or out of the tall one: swap the keyboard, at once if it shows.
        let input = keyboard ?? coordinator.blankInput
        if uiView.inputView !== input {
            uiView.inputView = input
            if uiView.isFirstResponder { uiView.reloadInputViews() }
        }
        guard coordinator.isOwner() else { return }
        TerminalModeRegistry.shared.register(
            taskID: taskID,
            token: coordinator.registryToken,
            applicationCursor: { [weak uiView] in uiView?.terminalInputStateSnapshot()?.applicationCursor ?? false },
            keyboardEnhanced: { [weak uiView] in
                !(uiView?.terminalInputStateSnapshot()?.keyboardEnhancementFlags.isEmpty ?? true)
            },
            scrollToBottom: { [weak uiView] in
                guard let uiView else { return }
                // A flick may still be decelerating: stop it first, or the momentum carries on
                // after the jump and the view bounces against the bottom a few times.
                uiView.setContentOffset(uiView.contentOffset, animated: false)
                uiView.scroll(toPosition: 1.0)
            },
            focus: { [weak uiView] in
                (uiView as? CofluxTerminalView)?.takeFocus()
            }
        )
    }

    /// Whether this view's window owns the terminal right now.
    private func ownerCheck() -> @MainActor () -> Bool {
        guard let ownership, let scene = navigation?.sceneID else { return { true } }
        let taskID = taskID
        return { [weak ownership] in ownership?.isOwned(taskID, by: scene) ?? true }
    }

    static func dismantleUIView(_ uiView: TerminalView, coordinator: Coordinator) {
        coordinator.release()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            client: client,
            taskID: taskID,
            onSizeChanged: onSizeChanged,
            onAtBottomChanged: onAtBottomChanged
        )
    }

    @MainActor
    final class Coordinator: NSObject, TerminalViewDelegate {
        private let client: CofluxClient
        var taskID: String
        private let onSizeChanged: ((UInt32, UInt32) -> Void)?
        private let onAtBottomChanged: ((Bool) -> Void)?
        private var lastAtBottom: Bool?
        weak var terminalView: TerminalView?
        /// The input view that keeps the system keyboard away; one per view, so a swap compares
        /// by identity.
        let blankInput = UIView()
        /// This view's token in `TerminalModeRegistry`.
        let registryToken = UUID()
        var isOwner: @MainActor () -> Bool = { true }
        private var boundSessionID: String?
        private var releaseConsumer: (@MainActor () -> Void)?

        init(
            client: CofluxClient,
            taskID: String,
            onSizeChanged: ((UInt32, UInt32) -> Void)?,
            onAtBottomChanged: ((Bool) -> Void)?
        ) {
            self.client = client
            self.taskID = taskID
            self.onSizeChanged = onSizeChanged
            self.onAtBottomChanged = onAtBottomChanged
        }

        func bind(sessionID: String?) {
            guard sessionID != boundSessionID else { return }
            // A view whose window lost the terminal must not take the session's single consumer
            // slot back from the owning window (it is about to be dismantled anyway).
            guard isOwner() else { return }
            releaseConsumer?()
            releaseConsumer = nil
            boundSessionID = sessionID
            guard let sessionID, let terminalView else { return }
            releaseConsumer = client.registerSessionConsumer(sessionID: sessionID) { [weak self] data, replace in
                guard let self, let terminalView = self.terminalView else { return }
                if replace { terminalView.resetToInitialState() }
                terminalView.feed(byteArray: ArraySlice([UInt8](data)))
                // feed 后补刷离底态：新输出/replace 会改变 scrollback 与 yDisp，
                // 而 scrolled 回调只保证用户拖动路径（plan 056 landmine）
                self.reportScrollState()
                self.scheduleContentGap()
            }
            let dims = terminalView.terminalDimensions
            client.startTask(taskID: taskID, cols: UInt32(dims.cols), rows: UInt32(dims.rows))
        }

        func release() {
            TerminalModeRegistry.shared.unregister(taskID: taskID, token: registryToken)
            releaseConsumer?()
            releaseConsumer = nil
            boundSessionID = nil
        }

        // MARK: - TerminalViewDelegate

        func send(source: TerminalView, data: ArraySlice<UInt8>) {
            guard let sessionID = boundSessionID,
                  let text = String(bytes: data, encoding: .utf8) else { return }
            client.sendInput(sessionID: sessionID, text)
        }

        private var resizeDebounce: Task<Void, Never>?

        func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
            guard newCols > 0, newRows > 0 else { return }
            let cols = UInt32(newCols)
            let rows = UInt32(newRows)
            onSizeChanged?(cols, rows)
            scheduleContentGap()
            guard let sessionID = boundSessionID, isOwner() else { return }
            // 尾沿去抖：布局连续变化（窗口缩放、折叠姿态切换、状态横幅出现）只把最终
            // 尺寸发给 daemon，避免 SIGWINCH 风暴让远端 TUI 重画闪动（plan 053）
            resizeDebounce?.cancel()
            resizeDebounce = Task { [client] in
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled else { return }
                client.resizeSession(sessionID: sessionID, cols: cols, rows: rows)
            }
        }

        /// 离底判定：无 scrollback（含 alternate buffer 全屏 TUI）视为在底——
        /// scrollPosition 对空 scrollback 返回 0，单看 >= 1 会误报离底
        private func reportScrollState() {
            guard let view = terminalView else { return }
            let atBottom = !view.canScroll || view.scrollPosition >= 1
            guard atBottom != lastAtBottom else { return }
            lastAtBottom = atBottom
            onAtBottomChanged?(atBottom)
        }

        // MARK: - Content gap

        var onContentGapChanged: ((CGFloat) -> Void)? {
            didSet {
                guard (onContentGapChanged == nil) != (oldValue == nil) else { return }
                // Asked again (this terminal became the active one): report afresh.
                lastContentGap = nil
                scheduleContentGap()
            }
        }
        private var lastContentGap: CGFloat?
        private var contentGapScheduled = false

        /// Coalesces a burst of output into one look at the screen, after the run-loop turn
        /// that fed it — and outside SwiftTerm's lock, which the snapshot takes.
        func scheduleContentGap() {
            guard onContentGapChanged != nil, !contentGapScheduled else { return }
            contentGapScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.contentGapScheduled = false
                self.reportContentGap()
            }
        }

        private func reportContentGap() {
            guard let report = onContentGapChanged, let view = terminalView,
                  let snapshot = view.terminalContentSnapshot(region: .viewport),
                  !snapshot.rows.isEmpty else { return }
            // The lowest displayed row with anything visible on it; spaces and unwritten cells
            // do not count.
            var lowest = snapshot.rows.lastIndex { row in
                row.cells.contains { cell in cell.text.contains { !$0.isWhitespace && $0 != "\u{0}" } }
            } ?? -1
            let cursor = snapshot.cursorRow - snapshot.capturedRange.lowerBound
            if snapshot.rows.indices.contains(cursor) { lowest = max(lowest, cursor) }
            // The caret is one cell; before it exists, the rows share the height evenly.
            let caret = view.caretFrame.height
            let rowHeight = caret > 0 ? caret : view.bounds.height / CGFloat(snapshot.rows.count)
            let gap = max(0, view.bounds.height - CGFloat(lowest + 1) * rowHeight)
            guard gap != lastContentGap else { return }
            lastContentGap = gap
            report(gap)
        }

        func setTerminalTitle(source: TerminalView, title: String) {}
        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
        func scrolled(source: TerminalView, position: Double) {
            reportScrollState()
            scheduleContentGap()
        }
        func requestOpenLink(source: TerminalView, request: TerminalLinkRequest) {
            if let url = URL(string: request.link), url.scheme == "https" || url.scheme == "http" {
                UIApplication.shared.open(url)
            }
        }
        func bell(source: TerminalView) {}
        func clipboardCopy(source: TerminalView, content: Data) {
            if let text = String(data: content, encoding: .utf8) {
                UIPasteboard.general.string = text
            }
        }
        /// OSC 52 的读方向永远不答：那是远端机器上跑的程序在要你的剪贴板内容，
        /// 而剪贴板里常常是密码、token 之类的东西。写方向（clipboardCopy）保持不变。
        func clipboardRead(source: TerminalView) -> Data? {
            nil
        }
        func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
        func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    }
}

/// SwiftTerm's terminal view, with its program-scroll drag kept to vertical swipes.
///
/// While a full-screen application runs (an alternate screen, or any mouse tracking, as Claude
/// Code's full-screen mode has), SwiftTerm adds a one-finger pan that reports the drag to the
/// application as wheel presses. That pan begins in any direction, so it took every horizontal
/// swipe too: the pager stopped switching terminals, the floating sidebar's edge swipe and the
/// outer display's swipe back stopped working (seen on the Duo, 2026-11-10). Here that pan only
/// begins when the drag is mostly vertical; a horizontal one fails it and goes to the containers.
///
/// SwiftTerm adds and removes the pan as the mode changes and does not expose it, so it is
/// recognised as it is added: a plain `UIPanGestureRecognizer` capped at one touch with no
/// delegate of its own. If a later SwiftTerm changes that shape nothing is touched and the pan
/// behaves as it always did.
final class CofluxTerminalView: TerminalView {
    private let verticalOnly = VerticalPanDelegate()
    /// Asked to take first responder before it was in a window: it takes it on arriving.
    private var focusOnWindow = false
    /// The terminal view that took first responder last: the one that puts the keyboard away.
    private(set) static weak var focused: CofluxTerminalView?

    /// A tap while the tall layout's keyboard is away brings it up, and does nothing else: it
    /// is not a click for a program that takes the mouse (Claude Code's full screen), which
    /// SwiftTerm otherwise sends a first tap to, leaving the keyboard to a double tap. Every
    /// tap of SwiftTerm's waits for this one to fail, which it does at once wherever it does not
    /// apply: the keyboard is up, or the view has no keyboard of its own (the other layouts).
    private lazy var keyboardTap = UITapGestureRecognizer(target: self, action: #selector(keyboardTapped))

    override init(frame: CGRect) {
        super.init(frame: frame)
        addGestureRecognizer(keyboardTap)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        addGestureRecognizer(keyboardTap)
    }

    @objc private func keyboardTapped() {
        _ = becomeFirstResponder()
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === keyboardTap {
            return !isFirstResponder && inputView is UIInputView
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { Self.focused = self }
        return became
    }

    /// Takes first responder now, or as soon as the view is in a window.
    func takeFocus() {
        guard window != nil else {
            focusOnWindow = true
            return
        }
        focusOnWindow = false
        if !isFirstResponder { _ = becomeFirstResponder() }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil, focusOnWindow {
            focusOnWindow = false
            _ = becomeFirstResponder()
        }
    }

    override func addGestureRecognizer(_ gestureRecognizer: UIGestureRecognizer) {
        if let tap = gestureRecognizer as? UITapGestureRecognizer, tap !== keyboardTap {
            tap.require(toFail: keyboardTap)
        }
        if type(of: gestureRecognizer) == UIPanGestureRecognizer.self,
           let pan = gestureRecognizer as? UIPanGestureRecognizer,
           pan.maximumNumberOfTouches == 1,
           pan.delegate == nil {
            pan.delegate = verticalOnly
        }
        super.addGestureRecognizer(gestureRecognizer)
    }

    private final class VerticalPanDelegate: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.y) > abs(velocity.x)
        }
    }
}
