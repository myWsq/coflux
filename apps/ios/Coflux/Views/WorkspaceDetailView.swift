import CofluxClientCore
import CofluxProtocol
import SwiftUI
import UIKit

/// The terminal page (plan 049 → Duo redesign, plan D3/D13/D16): the active terminal fills the
/// content area down to the resting dock; every terminal of the workspace stays mounted in a
/// horizontal pager (swipe to switch, each attached and kept alive; leaving the page unmounts
/// them). A cluster of round avatars in the terminal's top-right corner switches between them
/// (tap one, or swipe the pager; tap the active one for the list with names and states). The
/// title names the active terminal (project · branch · device below); the toolbar carries 新建终端 and
/// 更多, plus 附件 and 粘贴 on the rail's lower end — inside 更多 elsewhere. Status banners float
/// over the terminal's bottom rows, and the voice key (hold to talk) over its bottom-trailing
/// corner.
///
/// 新建终端沿 mobile 语义：taskCreate 无请求-响应关联，记录发送前已知 id 集合，快照增量新出现的
/// 任务即自建、自动激活并启动。
struct WorkspaceDetailView: View {
    let client: CofluxClient
    let workspace: Coflux_V1_Workspace
    /// The window's navigation: the active terminal lives there (per workspace), so a layout
    /// switch that rebuilds this page lands on the same terminal, and cards / sidebar / list can
    /// request one.
    @Environment(SceneNavigation.self) private var navigation
    /// Which window owns each terminal (plan D12): only owned terminals get a terminal view.
    @Environment(TerminalOwnership.self) private var ownership
    @Environment(\.shellLayout) private var layout
    /// This mounted page's claims; released when SwiftUI tears the page down.
    @State private var claims = TerminalClaimHolder()
    @State private var termCols: UInt32 = 80
    @State private var termRows: UInt32 = 24
    @State private var confirmingRemove = false
    @State private var knownTaskIDsBeforeCreate: Set<String>?
    /// 成文层叠在页面之上、随系统键盘升起：底下的终端与 dock 完全冻结不动
    /// （2026-07-26 用户最终定案，冻结基座手感最好；打字时不触发 resize）
    @State private var composing = false
    @State private var draft = ""
    /// 长按对讲会话（plan 064）：非 nil = 已在采音；松手分发完清空。
    @State private var dictationSession: DictationSession?
    /// 蒙层可见性（plan 069）：与 session 生命周期解耦——预热期 session 已在采音而蒙层还不显示。
    @State private var dictationOverlayVisible = false
    /// 手指当前命中的按钮（plan 068）：蒙层拿它做高亮/提示，松手也按它分发。
    @State private var dictationZone: DictationZone = .none
    /// 蒙层在全局坐标系里的框：按钮位置由它推出，命中判定与按钮绘制同源。
    @State private var dictationBounds: CGRect = .zero
    /// 蒙层相位（plan 068）：listening → finalizing → settled。
    @State private var dictationStage: DictationStage = .listening
    /// The floating voice key's centre, in global coordinates: the dictation overlay's targets
    /// are drawn and hit-tested around it.
    @State private var voiceKeyCenter: CGPoint = .zero
    /// The compose layer is on its way out (its blur fading, the keyboard falling): the voice
    /// key comes back with the keyboard's fall, not after the layer is gone.
    @State private var composeClosing = false
    /// Where the voice key rests (`VoiceKeyAnchor.stored`): the edge it was last dropped near.
    @AppStorage("voiceKeyAnchor") private var voiceKeyAnchorStored = VoiceKeyAnchor.initial.stored
    /// The key's centre while it is being dragged, in the page's frame; nil at rest.
    @State private var voiceKeyDragPoint: CGPoint?
    /// Where the key's centre was when the drag began.
    @State private var voiceKeyDragStart: CGPoint?
    /// The voice key as drawn: it follows `voiceKeyShown` on an animation of its own, because
    /// the compose layer comes up inside a transaction with animations disabled.
    @State private var voiceKeyVisible = false
    /// 逐任务离底态（plan 056）：true = 在底部。未上报（无输出/未滚动）视为在底
    @State private var atBottomByTask: [String: Bool] = [:]
    /// The dock's resting height (the key rows, never the notice bar): the terminal ends above
    /// it, so neither the notice bar nor the keyboard resizes the terminal (D13).
    @State private var restingDockHeight: CGFloat = 0
    /// The page's content size: decides where the toolbar items go.
    @State private var pageSize: CGSize = .zero
    /// The page's widest side safe-area inset: the system's rail, when it draws one.
    @State private var railInset: CGFloat = 0
    /// The page's size pinned while the compose layer is up (see `base`).
    @State private var frozenPageSize: CGSize?

    /// The size the page lays out at: pinned while composing, otherwise the live one.
    private var laidOutSize: CGSize { frozenPageSize ?? pageSize }
    /// The terminal's size as laid out, and the size it is pinned to while composing.
    @State private var liveTerminalSize: CGSize = .zero
    @State private var frozenTerminalSize: CGSize?
    @State private var showingPhotoPicker = false
    @State private var showingFilePicker = false
    @State private var secretSheet: SecretSheetTarget?
    /// 「语音识别」 settings, opened from the dictation overlay's 「去设置」.
    @State private var showingSpeechSettings = false
    /// The tall layout's keyboard, which the system presents as the terminal's input view.
    @State private var keyboardPanel = TerminalKeyboardPanel()
    /// How the tall layout's keyboard lies over the page, once it settles, and the slide that
    /// takes it there. Held while the compose layer or a sheet is up: their keyboards are not
    /// this one. The page only floats its overlays above it; every terminal view lifts itself
    /// clear of it (`TerminalLiftView`).
    @State private var keyboardCover = TerminalKeyboardCover.none

    /// How far the tall layout's keyboard reaches up over the page. Zero in every other layout.
    private var keyboardOverlap: CGFloat { keyboardCover.height }
    /// The tall layout's keyboard was up when the compose layer or a sheet came up: it comes
    /// back when they go.
    @State private var keyboardWasUp = false
    /// The list of every terminal, opened from the active avatar.
    @State private var showingTerminalList = false
    /// Claude's command panel (plan 20261118-ios-claude-command-panel).
    @State private var showingCommands = false

    private var activeTaskID: String? {
        get { navigation.activeTaskID(in: workspace.id) }
        nonmutating set { navigation.setActiveTask(newValue, in: workspace.id) }
    }

    /// Where the pager stands. Kept in step with `activeTaskID` both ways by hand (see `pager`):
    /// a bound `scrollPosition(id:)` dropped the first request when the page appeared on a
    /// terminal other than the first, and a width change left the pager on another page, so
    /// the title named one terminal while the pager showed another.
    @State private var pagerPosition = ScrollPosition(idType: String.self)

    /// 页序 = 创建序（createdAt 升序）
    private var members: [Coflux_V1_Task] {
        client.tasks
            .filter { $0.workspaceID == workspace.id }
            .sorted { $0.createdAt < $1.createdAt }
    }

    private var activeTask: Coflux_V1_Task? {
        members.first { $0.id == activeTaskID }
    }

    /// 附件 and 粘贴 go to the bottom bar (the lower end of the rail on the outer display and in
    /// the split detail) where the bars are on the rail; with horizontal bars they stay in 更多.
    private var bottomBarItems: Bool {
        barsOnRail
    }

    /// The system draws this page's bars as a vertical rail (the outer display — in landscape
    /// too —, a Split View half, the split detail column). Read from where the system put them:
    /// a rail takes a wide safe-area inset at the leading or trailing edge. The window's aspect
    /// does not tell: the outer display in landscape (678×466) keeps its rail (seen on the Duo,
    /// 2026-11-08).
    private var barsOnRail: Bool {
        layout != .tall && railInset > 40
    }

    /// The avatars' diameter: the outer display and the other compact windows, the tall layout.
    private var avatarSize: CGFloat {
        layout == .tall ? 34 : 30
    }

    // MARK: - Titles

    /// A directory workspace (no repository) is the device's terminal: the device names the page.
    /// 「目录工作区由设备命名」是工作区种类的属性而不是调用方偏好，故在此解析。
    private var deviceLabel: String {
        client.deviceName(workspace.daemonID)
    }

    /// What the terminal is doing (its title, as on the desktop tab), else its agent, else its
    /// own name.
    private func terminalName(_ task: Coflux_V1_Task) -> String {
        if let title = client.terminalTitle(forTask: task) { return title }
        if let agent = client.agent(forTask: task), !agent.agent.isEmpty { return agent.agent }
        return taskTitle(task)
    }

    private var titleText: String {
        if isDirWorkspace(workspace) {
            let label = deviceLabel
            return label.isEmpty ? workspace.name : label
        }
        return activeTask.map(terminalName) ?? workspace.displayTitle
    }

    /// project · branch · device; the terminal for a directory workspace (the title is the
    /// device).
    private var subtitleText: String {
        if isDirWorkspace(workspace) { return activeTask.map(terminalName) ?? "" }
        let project = client.projects.first { $0.id == workspace.projectID }?.name ?? ""
        return [project, workspace.displayTitle, deviceLabel].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func taskTitle(_ task: Coflux_V1_Task) -> String {
        task.title.isEmpty ? "终端 \(task.id.prefix(6))" : task.title
    }

    // MARK: - Body

    var body: some View {
        // The compose layer sits in the same view tree, over the page: presenting it as a
        // fullScreenCover took the toolbar off the rail and re-laid the page out in another
        // container (the terminal jumped 522 → 761 pt and back, seen in the Duo's log). The page
        // ignores the keyboard (frozen base, 2026-07-26); the layer above it rides on it.
        ZStack {
            base
            if composing {
                TerminalComposeOverlay(
                    draft: $draft,
                    ready: terminalReady,
                    placeholder: composerPlaceholder,
                    onSend: { sendDraft() },
                    onPhoto: { data, type in keySender.uploadImage(data: data, typeIdentifier: type, prefix: "photo") },
                    onClosing: { composeClosing = true },
                    onDismiss: { setComposing(false) }
                )
            }
        }
        // Nothing on this page follows the keyboard; the compose layer lifts its card itself.
        .ignoresSafeArea(.keyboard)
        .navigationTitle(titleText)
        .navigationSubtitle(subtitleText)
        .navigationBarTitleDisplayMode(.inline)
        // The page draws its title itself, always on the leading side (mockup
        // `wiki/plans/20261108-ios-terminal-facepile-mockup.html`, user's call 2026-11-08): the
        // system's inline title centres a short name and moves a long one to the side, and on
        // the rail it takes ~80 pt for one line. The navigation title stays for the back menu.
        .toolbar(removing: .title)
        // The bottom of the rail belongs to this page's toolbar, not the tab bar.
        .toolbar(.hidden, for: .tabBar)
        .toolbar { toolbarContent }
        // On the outermost container, not under the frozen page size: a presentation attached
        // inside `base` would be laid out against the pinned frame.
        .sheet(isPresented: $showingSpeechSettings) {
            SpeechSettingsSheet(client: client)
        }
        .sheet(isPresented: $showingCommands) { commandsSheet }
    }

    /// The page itself, immune to the system keyboard, with its sheets and lifecycle hooks.
    private var base: some View {
        pageContent
            // Pinned, top-aligned, while the compose layer is up: with the keyboard showing the
            // page's frame grows past the screen (620 → 797 pt on the outer display, seen in the
            // Duo's log) and everything bottom-aligned slid away under the keyboard.
            // Top-aligned, like the unpinned page: where the content runs into the vertical safe
            // areas it reports itself 10 pt taller than the frame, and a centred pin moved the
            // whole page up 5 pt until the pin let go, 0.45 s after the keyboard (the Duo's
            // log, 2026-12-19: dock top 553 pinned, 558 at rest).
            .frame(width: frozenPageSize?.width, height: frozenPageSize?.height, alignment: .top)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Theme.terminal)
            // 基座对系统键盘免疫（冻结）：键盘只属于叠在上面的成文层
            .ignoresSafeArea(.keyboard)
            .overlay {
                // 对讲浮层：不涉及系统键盘，纯 .overlay 铺满即可，叠在其它层之上
                if dictationOverlayVisible, let dictationSession {
                    DictationOverlay(
                        session: dictationSession,
                        zone: dictationZone,
                        stage: dictationStage,
                        keyCenter: voiceKeyCenter,
                        onDiscard: { closeDictationOverlay() },
                        onSend: { sendDictation() },
                        onEdit: { editDictation() },
                        onOpenSettings: {
                            closeDictationOverlay()
                            showingSpeechSettings = true
                        }
                    )
                    // Above the tall layout's keyboard (`dictationArea`).
                    .padding(.bottom, keyboardOverlap)
                }
            }
            // The voice key, over the dictation overlay: the overlay spreads out beneath it
            // while the finger stays on this one view. Always mounted and only ever hidden —
            // an `if` here would tear the pressed view down and end the hold.
            .overlay {
                GeometryReader { proxy in
                    let area = voiceKeyArea(in: proxy)
                    voiceKey(area: area)
                        .position(voiceKeyDragPoint ?? voiceKeyAnchor.point(in: area))
                }
            }
            // 按钮几何真相源：蒙层就铺在这个框里，按钮由 DictationZone.Geometry 从语音键圆心和这个框
            // 推出，命中判定（全局坐标）与蒙层绘制（对齐自身）同源
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .global)
            } action: { frame in
                dictationBounds = frame
                pageSize = frame.size
            }
            .onGeometryChange(for: CGFloat.self) { proxy in
                max(proxy.safeAreaInsets.leading, proxy.safeAreaInsets.trailing)
            } action: { inset in
                railInset = inset
            }
            .animation(.easeOut(duration: 0.15), value: dictationOverlayVisible)
            .sheet(isPresented: $showingPhotoPicker) {
                PhotoPicker(isPresented: $showingPhotoPicker) { data, typeIdentifier in
                    keySender.uploadImage(data: data, typeIdentifier: typeIdentifier, prefix: "photo")
                }
            }
            .sheet(isPresented: $showingFilePicker) {
                FilePicker(isPresented: $showingFilePicker) { url in
                    keySender.uploadFile(url: url)
                }
            }
            .sheet(item: $secretSheet) { target in
                SecretRequestSheet(client: client, taskID: target.taskID)
            }
            .confirmationDialog("删除终端？", isPresented: $confirmingRemove, titleVisibility: .visible) {
                Button("停止并删除", role: .destructive) {
                    if let task = activeTask {
                        Task { await client.closeTask(task) }
                    }
                }
            } message: {
                Text("正在运行的会话会被停止，终端将从列表中移除")
            }
            .onAppear {
                if activeTaskID == nil || !members.contains(where: { $0.id == activeTaskID }) {
                    activeTaskID = members.first?.id
                }
                claims.attach(ownership)
                claimTerminals(activating: activeTaskID)
                // The tall layout opens with its keyboard up.
                showKeyboard()
            }
            // Activating a terminal (swipe, list, card, sidebar) takes it from another window.
            .onChange(of: activeTaskID) { _, id in
                claimTerminals(activating: id)
                // The keyboard stays up on the terminal swapped to.
                if keyboardOverlap > 0 { showKeyboard() }
            }
            // The tall layout's keyboard: its keys follow the active terminal; it comes up on
            // entering the tall layout, and the terminal stops making room for it on leaving.
            .onChange(of: activeTask, initial: true) { _, _ in refreshKeyboardPanel() }
            .onChange(of: runsClaude) { _, _ in refreshKeyboardPanel() }
            .onChange(of: layout) { _, layout in
                resetKeyboardInset()
                refreshKeyboardPanel()
                if layout == .tall { showKeyboard() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) {
                keyboardChanged($0)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) {
                keyboardChanged($0, hiding: true)
            }
            // A sheet or the floating sidebar takes the keyboard away while it is up, and gives it
            // back when it goes.
            .onChange(of: keyboardObscured) { _, obscured in
                guard layout == .tall, !composing else { return }
                if obscured {
                    keyboardWasUp = keyboardOverlap > 0
                    TerminalKeyboardPanel.dismiss()
                } else if keyboardWasUp {
                    keyboardWasUp = false
                    showKeyboard()
                }
            }
            .onChange(of: activeTaskID, initial: true) { _, _ in updateSeenFinished() }
            .onChange(of: finishedTaskIDs) { _, _ in updateSeenFinished() }
            // Terminals nobody owns (new ones, or ones another window let go) are taken quietly.
            .onChange(of: unownedTaskIDs) { _, _ in
                claimTerminals(activating: nil)
            }
            .onChange(of: members.map(\.id)) { _, ids in
                // 自建任务识别：差集而非"下一个新任务"（workspace-detail.tsx:188，防它端并发建任务误认）
                if let known = knownTaskIDsBeforeCreate,
                   let mine = ids.first(where: { !known.contains($0) }) {
                    activeTaskID = mine
                    knownTaskIDsBeforeCreate = nil
                    // 自建任务直接启动：新任务无 session，TerminalHostView.bind 只对 RUNNING 任务发
                    // attach，不补这发会停在「任务尚未启动」横幅等手动点启动
                    client.startTask(taskID: mine, cols: termCols, rows: termRows)
                }
                // 激活任务被删除（本端或它端）：收敛到仍存在的页
                if let active = activeTaskID, !ids.contains(active) {
                    activeTaskID = ids.last
                }
                if activeTaskID == nil { activeTaskID = ids.first }
            }
    }

    @ViewBuilder
    private var pageContent: some View {
        if members.isEmpty {
            emptyState
        } else if layout == .tall {
            // The keyboard is the terminal's input view: the system brings it up and takes it
            // away, and each terminal lifts itself clear of it only as far as its content needs
            // (`TerminalLiftView`).
            terminalColumn()
        } else {
            ZStack(alignment: .top) {
                ZStack(alignment: .bottom) {
                    terminalColumn()
                    dock
                }
                .padding(.top, barsOnRail ? Self.railTitleHeight : 0)
                // With the bars on the rail the title row is the page's own: the name on the
                // left, the avatars on the right, over the terminal.
                if barsOnRail {
                    HStack(spacing: 12) {
                        pageTitle
                        Spacer(minLength: 0)
                        terminalAvatars
                    }
                    .padding(.leading, 14)
                    .padding(.trailing, 10)
                    .frame(height: 44)
                    .padding(.top, 6)
                    .background(Theme.terminal)
                }
            }
            .clipped()
            // With the bars on the rail nothing is drawn across the top or the bottom (status,
            // camera and home indicator sit on the rail), yet the safe area keeps ~30 pt at each:
            // the title row and the keys take them.
            .ignoresSafeArea(.container, edges: barsOnRail ? .vertical : [])
        }
    }

    /// The terminals of this workspace as a pile of round avatars (mockup F4,
    /// `wiki/plans/20261108-ios-terminal-facepile-mockup.html`; the user's design, 2026-11-08):
    /// beside the title — in the rail's title row, or in the top bar.
    /// Each earlier avatar lies over the next; the active one is raised above its neighbours
    /// with a white ring. No pad behind them: each avatar carries its own shadow. A tap opens
    /// the list with every terminal's name and state, and 新建终端; a swipe of the pager also
    /// switches.
    private var terminalAvatars: some View {
        let tasks = members
        // One button: a tap anywhere on the pile opens the list, where the terminal is chosen
        // (user's call, 2026-11-08: no switching from the pile itself).
        return Button {
            withAnimation(.smooth(duration: 0.2)) { showingTerminalList.toggle() }
        } label: {
            HStack(spacing: -Self.avatarOverlap) {
                ForEach(Array(tasks.enumerated()), id: \.element.id) { index, task in
                    let active = task.id == activeTaskID
                    terminalAvatar(task, active: active)
                        .zIndex(active ? Double(tasks.count + 1) : Double(tasks.count - index))
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .animation(.smooth(duration: 0.25), value: activeTaskID)
        .accessibilityLabel("终端")
        .accessibilityValue(activeTask.map { "\(tabName($0))，共 \(tasks.count) 个" } ?? "")
        .accessibilityHint("显示全部终端")
    }

    private static let avatarOverlap: CGFloat = 10
    /// The rail layouts' own title row: 6 pt above a 44 pt row.
    private static let railTitleHeight: CGFloat = 50

    /// The pile's width, rings included.
    private var avatarsWidth: CGFloat {
        guard !members.isEmpty else { return 0 }
        return avatarSize + CGFloat(members.count - 1) * (avatarSize - Self.avatarOverlap) + 6
    }

    /// A round avatar: the agent's mark and a white ring on the active terminal (faint on the
    /// others; none when the workspace has one terminal). No state dot (user's call,
    /// 2026-11-08): the list shows the states.
    private func terminalAvatar(_ task: Coflux_V1_Task, active: Bool, size: CGFloat? = nil) -> some View {
        let size = size ?? avatarSize
        // The ring is an outer border, 1 pt off the face (user's call, 2026-11-08): thin, so
        // the face and its glyph keep the whole diameter.
        // A lone terminal needs no marking: no ring at all.
        let ringWidth: CGFloat = members.count < 2 ? 0 : active ? 1.5 : 1
        let ring = active ? Theme.foreground : Theme.foreground.opacity(0.18)
        return Circle()
            .fill(Theme.card)
            .frame(width: size, height: size)
            .overlay { avatarGlyph(task, size: size * 0.68) }
            .overlay(Circle().stroke(ring, lineWidth: ringWidth).padding(-(1 + ringWidth / 2)))
            // Overlapping avatars stay apart: a band of the terminal's colour around each ring.
            .background(Circle().fill(Theme.terminal).padding(-(1 + ringWidth + 1.5)))
            .compositingGroup()
            .shadow(color: .black.opacity(0.6), radius: 4, y: 3)
            .contentShape(Circle())
    }

    /// The agent's mark: Clawd for claude (its state's pose, the error cross when it stopped on
    /// an error), >_ for codex, an initial for another agent, the terminal symbol for a shell.
    @ViewBuilder
    private func avatarGlyph(_ task: Coflux_V1_Task, size: CGFloat) -> some View {
        let agent = task.status == .running ? client.agent(forTask: task) : nil
        switch agent?.agent.lowercased() {
        case "claude":
            if agent?.state == "error" {
                Image(systemName: "xmark")
                    .font(.system(size: size * 0.7, weight: .bold))
                    .foregroundStyle(Theme.destructive)
            } else {
                ClawdGlyph(
                    pose: ClawdPose(state: agent?.state ?? "", seen: navigation.isTurnSeen(taskID: task.id, centreSeen: agent?.seen ?? false)),
                    size: min(size, ClawdSheet.renderedGlyphSize)
                )
            }
        case "codex":
            Text(">_")
                .font(.system(size: size * 0.62, weight: .bold, design: .monospaced))
                .foregroundStyle(Theme.foreground)
        case .some(let name) where !name.isEmpty:
            Text(String(name.prefix(1)).uppercased())
                .font(.system(size: size * 0.72, weight: .bold))
                .foregroundStyle(Theme.foreground)
        default:
            Image(systemName: "terminal")
                .font(.system(size: size * 0.6, weight: .semibold))
                .foregroundStyle(Theme.mutedForeground)
        }
    }

    /// Every terminal with its name and state line (the home rows' tones), the active one
    /// checked, then 新建终端. Scrolls when the terminals outgrow the page.
    private var terminalList: some View {
        let rows = VStack(spacing: 2) {
            ForEach(members, id: \.id) { task in
                terminalListRow(task)
            }
            Rectangle()
                .fill(Theme.border)
                .frame(height: 1)
                .padding(.vertical, 4)
            Button {
                showingTerminalList = false
                createTerminal()
            } label: {
                Label("新建终端", systemImage: "plus")
                    .font(Theme.Fonts.rowTitle)
                    .foregroundStyle(Theme.mutedForeground)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 9)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(6)
        return ViewThatFits(in: .vertical) {
            rows
            ScrollView { rows }
                .scrollIndicators(.hidden)
        }
        .frame(width: min(320, max(240, laidOutSize.width - 32)))
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Theme.foreground.opacity(0.09), lineWidth: 1))
        .shadow(color: .black.opacity(0.55), radius: 18, y: 10)
    }

    private func terminalListRow(_ task: Coflux_V1_Task) -> some View {
        let active = task.id == activeTaskID
        let activity = TerminalActivity(task, client: client)
        return Button {
            showingTerminalList = false
            withAnimation(.smooth(duration: 0.25)) { activeTaskID = task.id }
        } label: {
            HStack(spacing: 10) {
                terminalAvatar(task, active: false, size: 32)
                VStack(alignment: .leading, spacing: 1) {
                    Text(tabName(task))
                        .font(Theme.Fonts.rowTitle)
                        .foregroundStyle(Theme.foreground)
                    Text(activity.text)
                        .font(Theme.Fonts.label)
                        .foregroundStyle(activity.tone.color)
                }
                .lineLimit(1)
                Spacer(minLength: 4)
                if active {
                    Image(systemName: "checkmark")
                        .font(Theme.Fonts.label.weight(.bold))
                        .foregroundStyle(Theme.foreground)
                }
            }
            .padding(8)
            .background(active ? Theme.accentSurface : .clear, in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Finished turns the user has looked at

    /// Terminals whose agent finished its turn: they throw confetti until the user looks at them.
    private var finishedTaskIDs: [String] {
        members.filter { task in
            let state = client.agent(forTask: task)?.state
            return state == "done" || state == "waiting"
        }.map(\.id)
    }

    /// A finished terminal counts as seen once it is the active one (the shell forgets it when
    /// its agent starts another turn), here at once and, through the centre, on every client of
    /// the account.
    private func updateSeenFinished() {
        guard let active = activeTaskID, finishedTaskIDs.contains(active),
              !navigation.seenFinishedTaskIDs.contains(active) else { return }
        navigation.seenFinishedTaskIDs.insert(active)
        if let task = members.first(where: { $0.id == active }), task.hasSessionID {
            client.markSessionSeen(sessionID: task.sessionID)
        }
    }

    /// The agent's name, or the terminal's title when another terminal here shows the same name.
    private func tabName(_ task: Coflux_V1_Task) -> String {
        let name = terminalName(task)
        let clash = members.contains { $0.id != task.id && terminalName($0) == name }
        return clash ? taskTitle(task) : name
    }

    /// Status strip + the pager. The terminal ends above the dock. In the tall layout it fills the
    /// page whatever the keyboard does, and nothing here moves for the keyboard: each terminal
    /// view lifts its own terminal inside its frame (`TerminalLiftView`). An `.offset` here did
    /// not work: the pager ignores the keyboard's safe area, so SwiftUI stretched the moved pager
    /// back down to the page's bottom and the terminal grew by the offset — a PTY resize on
    /// every move, and its new last rows behind the keyboard (seen on the Duo, 2026-11-30). The
    /// secret-request bar floats over the terminal's bottom rows here, above the keyboard.
    private func terminalColumn() -> some View {
        pager
            // Floating over the terminal's bottom rows, never below them: a banner that comes and
            // goes (another device takes over, the session exits) must not resize the terminal.
            // It sits at the bottom, under the scroll-to-bottom button, to leave the top-right
            // corner to the avatars.
            .overlay(alignment: .bottom) {
                // The voice key holds the bottom of the trailing edge (it is drawn by `base`,
                // over the dictation overlay). The banners lie beside it and the
                // scroll-to-bottom button above it, so nothing here is under the thumb's key.
                ZStack(alignment: .bottomTrailing) {
                    VStack(alignment: .trailing, spacing: 0) {
                        if let task = activeTask {
                            statusStrip(task)
                        }
                        if layout == .tall {
                            SecretRequestNotice(client: client, task: activeTask, onOpen: { openSecretSheet() })
                                .padding(.horizontal, TerminalInputArea.sideInset)
                                .padding(.bottom, 6)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, voiceKeyAnchor.inBottomTrailingCorner ? VoiceKey.columnWidth - 8 : 0)
                    scrollToBottomButton
                        .padding(.trailing, 8)
                        .padding(.bottom, voiceKeyAnchor.inBottomTrailingCorner ? VoiceKey.columnHeight - 8 : 0)
                }
                .animation(.smooth(duration: 0.2), value: pendingSecretName)
                // Above the tall layout's keyboard, wherever the terminal is lifted to.
                .padding(.bottom, layout == .tall ? keyboardOverlap : 0)
            }
            .overlay(alignment: .topTrailing) {
                ZStack(alignment: .topTrailing) {
                    // A tap anywhere else closes the list.
                    if showingTerminalList {
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture {
                                withAnimation(.smooth(duration: 0.2)) { showingTerminalList = false }
                            }
                    }
                    VStack(alignment: .trailing, spacing: 8) {
                        // The avatars sit with the title (the rail's row, or the top bar); the
                        // list drops down over the terminal's corner.
                        if showingTerminalList {
                            terminalList
                                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .topTrailing)))
                        }
                    }
                    .padding(.top, barsOnRail ? 6 : 10)
                    .padding(.trailing, 10)
                }
            }
            .padding(.bottom, layout == .tall ? 0 : restingDockHeight)
    }

    private var pendingSecretName: String? {
        activeTask.flatMap { client.pendingSecretRequests(taskID: $0.id).first?.name }
    }

    /// 分页容器用 ScrollView：全部任务页同时挂载（各自 attach 保活），左右滑动切换。第一页再往回
    /// 滑不再返回列表（D16）：返回只走系统返回。
    private func alignPager() {
        guard let id = activeTaskID else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { pagerPosition.scrollTo(id: id) }
    }

    private var pager: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 0) {
                ForEach(members, id: \.id) { task in
                    taskPage(task)
                        .containerRelativeFrame(.horizontal)
                        .id(task.id)
                }
            }
            .scrollTargetLayout()
            // The floating sidebar's edge swipe goes before the pager (tall layout only: the
            // split layout's sidebar is always out, the compact one has no split view).
            .background {
                if layout == .tall { SidebarEdgeSwipe() }
            }
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition($pagerPosition)
        // A swipe settles on a page: that terminal becomes the active one.
        .onChange(of: pagerPosition.viewID(type: String.self)) { _, id in
            guard let id, id != activeTaskID else { return }
            activeTaskID = id
        }
        // The active terminal changed elsewhere (list, card, sidebar, a new terminal): go there.
        .onChange(of: activeTaskID) { _, id in
            guard let id, pagerPosition.viewID(type: String.self) != id else { return }
            withAnimation(.smooth(duration: 0.3)) { pagerPosition.scrollTo(id: id) }
        }
        // On appearing, and whenever the page width changes, the pager lands on the active
        // terminal again: a new width moves every page.
        .onChange(of: laidOutSize.width, initial: true) { _, _ in
            alignPager()
        }
        .task(id: members.map(\.id)) {
            // After the first layout pass: a request made before the pages exist is dropped.
            await Task.yield()
            alignPager()
        }
        .scrollIndicators(.hidden)
        .clipped()
        // 终端页与系统键盘绝缘：键盘只属于模态成文层
        .ignoresSafeArea(.keyboard)
    }

    private var dock: some View {
        TerminalInputArea(
            client: client,
            task: activeTask,
            bottomGap: barsOnRail ? TerminalInputArea.railBottomGap : 8,
            onRestingHeight: { restingDockHeight = $0 },
            onOpenSecret: { openSecretSheet() },
            onCompose: {
                guard !dictationOverlayVisible else { return }
                setComposing(true)
            },
            commandsEnabled: runsClaude,
            onCommands: { showingCommands = true },
            noticeTrailingInset: voiceKeyAnchor.inBottomTrailingCorner
                ? VoiceKey.columnWidth - TerminalInputArea.sideInset : 0
        )
    }

    // MARK: - The voice key

    /// The floating voice key (plan 20261219-ios-floating-voice-key): hold to talk, in every
    /// layout; drag it and it comes to rest against the nearest edge of `area`, as the system's
    /// floating controls do. It belongs to the page, not to a keyboard, and never takes room
    /// from the terminal.
    private func voiceKey(area: CGRect) -> some View {
        VoiceKey(
            mode: voiceOrbMode,
            meter: dictationSession?.meter,
            pull: dictationGeometry.direction(dictationZone),
            shown: voiceKeyShown,
            onPrewarm: { prewarmDictation() },
            onBegin: { beginDictation() },
            onMove: { dictationZone = dictationGeometry.zone(at: $0) },
            onEnd: { endDictation() },
            onAbort: { abortDictation() },
            onDrag: { translation in
                let start = voiceKeyDragStart ?? voiceKeyAnchor.point(in: area)
                voiceKeyDragStart = start
                voiceKeyDragPoint = CGPoint(
                    x: min(area.maxX, max(area.minX, start.x + translation.width)),
                    y: min(area.maxY, max(area.minY, start.y + translation.height))
                )
            },
            onDrop: { predicted in
                let start = voiceKeyDragStart ?? voiceKeyAnchor.point(in: area)
                // Where the movement was heading: a flick carries the key to the far edge.
                let landing = CGPoint(x: start.x + predicted.width, y: start.y + predicted.height)
                voiceKeyDragStart = nil
                withAnimation(.spring(response: 0.4, dampingFraction: 0.74)) {
                    voiceKeyAnchorStored = VoiceKeyAnchor.nearest(to: landing, in: area).stored
                    voiceKeyDragPoint = nil
                }
            }
        )
        .onGeometryChange(for: CGPoint.self) { proxy in
            let frame = proxy.frame(in: .global)
            return CGPoint(x: frame.midX, y: frame.midY)
        } action: { center in
            voiceKeyCenter = center
        }
        // Going away it shrinks and fades; coming back it springs up.
        .scaleEffect(voiceKeyVisible ? 1 : 0.3)
        .blur(radius: voiceKeyVisible ? 0 : 6)
        .opacity(voiceKeyVisible ? 1 : 0)
        .onChange(of: voiceKeyShown, initial: true) { _, shown in
            withAnimation(shown ? .spring(response: 0.36, dampingFraction: 0.66) : .easeIn(duration: 0.18)) {
                voiceKeyVisible = shown
            }
        }
        // Under the confirm and error states the overlay takes the touches; a hold must not
        // start a second session over the one being confirmed.
        .allowsHitTesting(voiceKeyShown && !composing && (voiceOrbMode == .rest || dictationStage == .listening))
        .accessibilityHidden(!voiceKeyShown || voiceOrbMode == .away)
    }

    /// The key shows whenever the page shows a terminal, except under the compose layer, a
    /// sheet or the floating sidebar.
    private var voiceKeyShown: Bool {
        !members.isEmpty && (!composing || composeClosing) && !keyboardObscured
    }

    private var voiceKeyAnchor: VoiceKeyAnchor {
        VoiceKeyAnchor(stored: voiceKeyAnchorStored)
    }

    /// The rectangle the key's centre may lie in, in the page's frame: from under the title
    /// down to the dock, or to the tall layout's keyboard. Worked out from the page's height
    /// (the pinned one while it is pinned), the bottom safe area and the dock's resting height,
    /// which hold still around the compose layer; the frame's own bottom edge does not — it
    /// runs past the screen with the system keyboard.
    private func voiceKeyArea(in proxy: GeometryProxy) -> CGRect {
        let height = frozenPageSize?.height ?? proxy.size.height
        let floor: CGFloat
        if layout == .tall {
            floor = height - keyboardOverlap
        } else {
            // With the bars on the rail the dock runs down through the bottom safe area.
            floor = height + (barsOnRail ? proxy.safeAreaInsets.bottom : 0) - restingDockHeight
        }
        let radius = VoiceKey.diameter / 2
        // On the rail the page draws its own title row across the top.
        let top = (barsOnRail ? 34 : 8) + radius
        let bottom = max(top, floor - VoiceKey.bottomMargin - radius)
        let leading = VoiceKey.sideMargin + radius
        let trailing = max(leading, proxy.size.width - VoiceKey.sideMargin - radius)
        return CGRect(x: leading, y: top, width: trailing - leading, height: bottom - top)
    }

    private var voiceOrbMode: VoiceOrbMode {
        guard dictationOverlayVisible else { return .rest }
        switch dictationStage {
        case .listening: return .listening(dictationZone)
        case .finalizing: return .finalizing
        case .settled: return .away
        }
    }

    /// 取消 / 发送 around the voice key, in global coordinates: the overlay draws from the same
    /// key centre and the same frame, so what lights up is what a lift does.
    private var dictationGeometry: DictationZone.Geometry {
        DictationZone.Geometry(key: voiceKeyCenter, area: dictationArea)
    }

    /// The tall layout's keyboard, wired like the dock, for `keyboardPanel`.
    private var fullKeyboard: FullTerminalKeyboard {
        FullTerminalKeyboard(
            client: client,
            task: activeTask,
            onCompose: {
                guard !dictationOverlayVisible else { return }
                setComposing(true)
            },
            onDismiss: { TerminalKeyboardPanel.dismiss() },
            commandsEnabled: runsClaude,
            onCommands: { showingCommands = true },
            // The keys skip SwiftTerm's own send, which would bring the cursor into view.
            onKeySent: {
                guard let id = activeTaskID, atBottomByTask[id] == false else { return }
                TerminalModeRegistry.shared.scrollToBottom(taskID: id)
            }
        )
    }

    /// Where the dictation overlay lies, in global coordinates: the page above the tall layout's
    /// keyboard, which the system draws over the page — the overlay's 发送 / 取消 must not lie
    /// under it.
    private var dictationArea: CGRect {
        var area = dictationBounds
        area.size.height = max(0, area.height - keyboardOverlap)
        return area
    }

    // MARK: - The tall layout's keyboard

    /// Gives the panel the keyboard for the active terminal, in the tall layout.
    private func refreshKeyboardPanel() {
        guard layout == .tall else { return }
        keyboardPanel.show(fullKeyboard)
    }

    /// The keyboard moved: in the tall layout the page notes how far it reaches over it, and the
    /// terminals lift themselves clear on the keyboard's own duration and curve. Held while the
    /// compose layer or a sheet is up — their keyboards are not this one.
    ///
    /// The terminal never changes size for the keyboard. It used to ride up and then shrink once
    /// at rest, and every raise or lower cost a PTY resize that made Claude repaint the whole
    /// screen a beat after the keyboard stopped (2026-11-30).
    private func keyboardChanged(_ note: Notification, hiding: Bool = false) {
        guard layout == .tall, !composing, !keyboardObscured else { return }
        let info = note.userInfo
        let end = (info?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect) ?? .zero
        let overlap = hiding ? 0 : max(0, dictationBounds.maxY - keyboardFrameInWindow(end, note: note).minY)
        guard overlap != keyboardOverlap else { return }
        let cover = TerminalKeyboardCover(
            height: overlap,
            duration: (info?[UIResponder.keyboardAnimationDurationUserInfoKey] as? TimeInterval) ?? 0.25,
            curve: (info?[UIResponder.keyboardAnimationCurveUserInfoKey] as? UInt) ?? 7
        )
        // The page's own overlays follow on a spring close to the keyboard's.
        withAnimation(Self.keyboardCurve) { keyboardCover = cover }
    }

    /// The keyboard's frame in the page's window: the notification reports it in its screen's
    /// coordinate space, the page measures itself in its window's. (On the Duo's inner display
    /// the two coincide: the keyboard ends at y 617 in both, 300 pt over a page that ends at
    /// 917.)
    private func keyboardFrameInWindow(_ frame: CGRect, note: Notification) -> CGRect {
        guard let screen = note.object as? UIScreen,
              let window = CofluxTerminalView.focused?.window else { return frame }
        return window.convert(frame, from: screen.coordinateSpace)
    }

    /// The system keyboard's slide, closely enough for the overlays to move with it.
    private static let keyboardCurve = Animation.interpolatingSpring(mass: 3, stiffness: 1000, damping: 500)

    /// Puts the terminals back at once: on leaving the tall layout.
    private func resetKeyboardInset() {
        keyboardCover = .none
    }

    /// The active terminal takes first responder, so the system brings the keyboard up.
    private func showKeyboard() {
        guard layout == .tall, let id = activeTaskID else { return }
        TerminalModeRegistry.shared.focus(taskID: id)
    }

    /// Something covers the tall layout's terminal and should take its keyboard away for a
    /// while: a sheet, or the floating sidebar.
    private var keyboardObscured: Bool {
        secretSheet != nil || showingPhotoPicker || showingFilePicker || showingSpeechSettings || showingCommands
            || (layout == .tall && navigation.overlayVisibility != .detailOnly)
    }

    /// 键盘 in the top bar: brings the keyboard up, or puts it away.
    private var keyboardButton: some View {
        Button {
            if keyboardOverlap > 0 {
                TerminalKeyboardPanel.dismiss()
            } else {
                showKeyboard()
            }
        } label: {
            if keyboardOverlap > 0 {
                Label("收起键盘", systemImage: "keyboard.chevron.compact.down")
            } else {
                Label("键盘", systemImage: "keyboard")
            }
        }
    }

    /// Transient: shown while the active terminal is scrolled away from its bottom.
    @ViewBuilder
    private var scrollToBottomButton: some View {
        ZStack {
            if let taskID = activeTask?.id, atBottomByTask[taskID] == false {
                Button {
                    TerminalModeRegistry.shared.scrollToBottom(taskID: taskID)
                } label: {
                    Image(systemName: "arrow.down.to.line")
                        .font(Theme.Fonts.label.weight(.semibold))
                        .foregroundStyle(Theme.foreground)
                        .frame(width: 40, height: 40)
                        .background(Theme.card, in: Circle())
                        .overlay(Circle().strokeBorder(Theme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("滚动到底部")
                .transition(.scale.combined(with: .opacity))
            }
        }
        .padding(12)
        .animation(.smooth(duration: 0.2), value: atBottomByTask)
    }

    // MARK: - Toolbar

    /// The page's title: the active terminal, and project · branch · device below it, on the
    /// leading side. The rail's title row holds it; otherwise the top bar's leading slot.
    private var pageTitle: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(titleText)
                .font(Theme.Fonts.rowTitle)
                .foregroundStyle(Theme.foreground)
            if !subtitleText.isEmpty {
                Text(subtitleText)
                    .font(Theme.Fonts.meta)
                    .foregroundStyle(Theme.mutedForeground)
            }
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if layout == .tall {
            // Where the compact layout's back button sits: the floating sidebar's button.
            ToolbarItem(placement: .topBarLeading) {
                SidebarToggleButton(client: client)
            }
        }
        if !barsOnRail {
            // The rail's title row, in the top bar: the title on the left; the avatars right
            // before 新建终端 and 更多, solid (no shared glass). The title gets a fixed width — the
            // room left by the back button, the trailing items and the status bar's corner:
            // offered its ideal size, the bar squeezed it to a sliver; too wide, the bar folded
            // the trailing items into its overflow button.
            ToolbarItem(placement: .topBarLeading) {
                pageTitle
                    .frame(
                        width: max(120, laidOutSize.width - 392 - avatarsWidth - (layout == .tall ? 52 : 0)),
                        alignment: .leading
                    )
            }
            .sharedBackgroundVisibility(.hidden)
            if !members.isEmpty {
                ToolbarItem(placement: .topBarTrailing) { terminalAvatars }
                    .sharedBackgroundVisibility(.hidden)
            }
        }
        if members.isEmpty {
            ToolbarItem(placement: .topBarTrailing) { newTerminalButton }
        } else if bottomBarItems {
            // The avatars list and switch the terminals, so the rail only adds one.
            ToolbarItem(placement: .topBarTrailing) { newTerminalButton }
                .visibilityPriority(.high)
            ToolbarItem(placement: .topBarTrailing) { moreMenu }
                .visibilityPriority(.high)
            ToolbarItem(placement: .bottomBar) { attachMenu }
                .visibilityPriority(.low)
            ToolbarItem(placement: .bottomBar) { pasteButton }
        } else {
            // The tall layout's keyboard: the one way to bring it back (a tap on the terminal
            // does not, it kept doing so by accident).
            if layout == .tall {
                ToolbarItem(placement: .topBarTrailing) { keyboardButton }
                    .visibilityPriority(.high)
            }
            // One 更多 holds 粘贴 and 附件 too: a top bar that runs out of room folds items into
            // the system's own overflow menu, which put 更多 inside another 更多.
            ToolbarItem(placement: .topBarTrailing) { newTerminalButton }
                .visibilityPriority(.high)
            ToolbarItem(placement: .topBarTrailing) { moreMenu }
                .visibilityPriority(.high)
        }
    }

    private var newTerminalButton: some View {
        Button {
            createTerminal()
        } label: {
            Label("新建终端", systemImage: "plus")
        }
    }

    // MARK: - Claude's commands (plan 20261118-ios-claude-command-panel)

    /// The active terminal is running and its agent is Claude: the command panel applies.
    private var runsClaude: Bool {
        guard keySender.sessionID != nil, let task = activeTask, let agent = client.agent(forTask: task) else {
            return false
        }
        return DictationTranscript.agent(of: agent.agent) == .claude
    }

    /// The panel as a system sheet: the system draws it above the rail, animates it, and closes it
    /// on a swipe down or a tap outside. (Drawn by the page itself beside the rail, it slid under
    /// the rail's glass and could not be closed from the rail's side — seen on the Duo.) Half
    /// height first, with scrolling taking precedence over resizing so the list and the index
    /// strip keep their drags. Opened by holding `/` (the dock's, or the tall keyboard's).
    private var commandsSheet: some View {
        ClaudeCommandPanel(
            client: client,
            workspaceID: workspace.id,
            onPick: { pickCommand($0) },
            onClose: { showingCommands = false }
        )
        .presentationDetents([.medium, .large])
        .presentationContentInteraction(.scrolls)
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.surface)
    }

    /// Types `/name ` into the terminal, without Enter: arguments follow, or ⏎.
    private func pickCommand(_ command: ClaudeCommand) {
        showingCommands = false
        keySender.press("/" + command.name + " ")
    }

    private var attachMenu: some View {
        Menu {
            Button("相册", systemImage: "photo") { showingPhotoPicker = true }
            Button("文件", systemImage: "folder") { showingFilePicker = true }
        } label: {
            Label("附件", systemImage: "paperclip")
        }
        .disabled(keySender.sessionID == nil || keySender.uploading)
        .accessibilityLabel("上传文件到终端")
    }

    /// 粘贴: plan 071's behaviour — an image on the clipboard is uploaded, text is pasted.
    private var pasteButton: some View {
        Button {
            keySender.paste()
        } label: {
            Label("粘贴", systemImage: "doc.on.clipboard")
        }
        .disabled(keySender.sessionID == nil || keySender.uploading)
    }

    private var moreMenu: some View {
        Menu {
            if !bottomBarItems {
                Section {
                    Button("粘贴", systemImage: "doc.on.clipboard") { keySender.paste() }
                    Button("从相册上传", systemImage: "photo") { showingPhotoPicker = true }
                    Button("上传文件", systemImage: "folder") { showingFilePicker = true }
                }
                .disabled(keySender.sessionID == nil || keySender.uploading)
            }
            if let task = activeTask {
                if !client.pendingSecretRequests(taskID: task.id).isEmpty {
                    Button("提供 Agent 请求的输入", systemImage: "key") { openSecretSheet() }
                }
                // 复制终端标识（plan 20260914）：曾挂在终端 tab chip 的长按上
                if let handle = EntityHandle.make(.terminal, id: task.id) {
                    Button("复制终端 ID", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = handle
                    }
                }
                Button("停止并删除终端", systemImage: "trash", role: .destructive) {
                    confirmingRemove = true
                }
            }
        } label: {
            Label("更多", systemImage: "ellipsis")
        }
    }

    private func openSecretSheet() {
        guard let task = activeTask else { return }
        secretSheet = SecretSheetTarget(taskID: task.id)
    }

    // MARK: - Window ownership (plan D12)

    private var unownedTaskIDs: [String] {
        members.map(\.id).filter { ownership.owner(of: $0) == nil }
    }

    private func ownsTerminal(_ taskID: String) -> Bool {
        ownership.isOwned(taskID, by: navigation.sceneID)
    }

    /// Claims every terminal of this page that nobody owns, and `activating` even when another
    /// window owns it.
    private func claimTerminals(activating: String?) {
        for task in members {
            ownership.claim(task.id, scene: navigation.sceneID, holder: claims.id, force: task.id == activating)
        }
    }

    /// Stand-in for a terminal bound in another window; "在这里打开" moves it here.
    private func elsewherePlaceholder(_ task: Coflux_V1_Task) -> some View {
        ContentUnavailableView {
            Label("已在另一个窗口打开", systemImage: "macwindow.on.rectangle")
        } description: {
            Text(taskTitle(task))
        } actions: {
            Button("在此窗口打开") {
                ownership.claim(task.id, scene: navigation.sceneID, holder: claims.id, force: true)
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.primary)
            .foregroundStyle(Theme.primaryForeground)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.terminal)
    }

    // MARK: - 任务页（逐任务保活）

    @ViewBuilder
    private func taskPage(_ task: Coflux_V1_Task) -> some View {
        if !ownsTerminal(task.id) {
            elsewherePlaceholder(task)
        } else {
            TerminalHostView(
                client: client,
                taskID: task.id,
                sessionID: task.hasSessionID ? task.sessionID : nil,
                onSizeChanged: { cols, rows in
                    termCols = cols
                    termRows = rows
                },
                onAtBottomChanged: { atBottomByTask[task.id] = $0 },
                keyboard: layout == .tall ? keyboardPanel.inputView : nil,
                keyboardCover: layout == .tall ? keyboardCover : .none
            )
            // Pinned while the compose layer is up: whatever the page does under the keyboard,
            // the terminal keeps its size, so it never reflows for typing.
            .frame(width: frozenTerminalSize?.width, height: frozenTerminalSize?.height)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .clipped()
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                if !composing { liveTerminalSize = size }
            }
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label {
                Text("暂无终端")
            } icon: {
                Image("square-terminal")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 42, height: 42)
            }
        } description: {
            Text("新建一个终端开始")
        } actions: {
            Button("新建终端") { createTerminal() }
                .buttonStyle(.borderedProminent)
                .tint(Theme.primary)
                .foregroundStyle(Theme.primaryForeground)
        }
        .background(Theme.background)
    }

    private func createTerminal() {
        knownTaskIDsBeforeCreate = Set(members.map(\.id))
        client.createTask(workspaceID: workspace.id, title: "终端 \(members.count + 1)")
    }

    // MARK: - Sending

    private var keySender: TerminalKeySender {
        TerminalKeySender(client: client, task: activeTask)
    }

    private var composerPlaceholder: String {
        guard let task = activeTask, let agent = client.agent(forTask: task), !agent.agent.isEmpty else {
            return "输入命令…"
        }
        return "回复 \(agent.agent)…"
    }

    /// 成文层自己做淡入淡出，挂载/拆除不带系统过渡
    private func setComposing(_ on: Bool) {
        if on, liveTerminalSize.width > 0 { frozenTerminalSize = liveTerminalSize }
        if on, pageSize.width > 0 { frozenPageSize = pageSize }
        // The tall layout's keyboard gives way to the system keyboard, and comes back after.
        if on { keyboardWasUp = keyboardOverlap > 0 }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { composing = on }
        composeClosing = false
        if !on, keyboardWasUp {
            keyboardWasUp = false
            showKeyboard()
        }
        if !on {
            // Let go once the keyboard is down and the page is back to its size.
            Task {
                try? await Task.sleep(for: .milliseconds(450))
                if !composing {
                    frozenTerminalSize = nil
                    frozenPageSize = nil
                }
            }
        }
    }

    /// 发送的前置条件：任务在跑且有 session。不满足时什么都不发，调用方自己兜底（成文层留驻
    /// 提示「终端未运行」，对讲落地退到草稿，不让话凭空丢）。
    private var terminalReady: Bool {
        guard let task = activeTask else { return false }
        return task.status == .running && task.hasSessionID
    }

    /// Writes `text` to the active terminal as one input, without Enter — the user presses Enter
    /// themselves (2026-11-08). The compose layer and dictation's send both come through here.
    /// Returns whether anything was sent.
    @discardableResult
    private func sendText(_ text: String) -> Bool {
        guard terminalReady, let task = activeTask,
              let payload = ComposerPayload.bytes(text, withEnter: false) else { return false }
        client.sendInput(sessionID: task.sessionID, payload)
        return true
    }

    private func sendDraft() -> Bool {
        guard sendText(draft) else { return false }
        draft = ""
        return true
    }

    // MARK: - 长按对讲（plan 064 → 066 确认态 → 067 松手直发 → plan 068 复议恢复确认关卡 →
    // plan 069 乐观启动 → plan 20261219 悬浮语音键）：按住语音键开始，蒙层在语音键周围摆两颗按钮
    // （左取消 / 上发送）。按住期间滑进哪颗，
    // 松手就直接执行哪个；原地松手则进确认态，草稿定格等用户点发送/点文字编辑。转写文字落终端
    // 必经显式确认：coflux 是纯转文字，识别错误没有兜底。

    /// 按下即采音（plan 069）：touch down 去抖后起 session，蒙层不显示。长按判定通过时
    /// beginDictation 直接接管这个 session——不得丢弃重建。未授权时整段跳过：否则首次轻点一下
    /// 语音键就弹麦克风权限框；账号没配语音识别 Key 时也跳过（没有可连的引擎）。
    private func prewarmDictation() {
        guard dictationSession == nil, DictationSession.permissionsGranted,
              DictationSession.isAvailable(on: client) else { return }
        startDictation()
    }

    /// 长按判定通过：显示蒙层。session 通常已在预热中（复用）；未授权/预热被跳过时此刻才起，
    /// 走完整 start()（含权限请求）。
    private func beginDictation() {
        if dictationSession == nil { startDictation() }
        dictationOverlayVisible = true
    }

    /// 未达长按就松手（plan 069）：静默拆预热 session——麦克风必须在这条路径上释放，否则悬挂
    /// tap 让下次长按静音或崩溃（AudioCapture landmine）。蒙层已显示 = 正常松手分发，不插手。
    private func abortDictation() {
        guard !dictationOverlayVisible, let session = dictationSession else { return }
        dictationSession = nil
        session.cancel()
    }

    private func startDictation() {
        // The active terminal's agent conversation becomes the recognition context.
        let session = DictationSession(
            client: client,
            workspaceID: workspace.id,
            sessionID: activeTask.flatMap { $0.hasSessionID ? $0.sessionID : nil }
        )
        dictationSession = session
        dictationZone = .none
        dictationStage = .listening
        session.begin()
    }

    private func closeDictationOverlay() {
        dictationSession = nil
        dictationOverlayVisible = false
        dictationZone = .none
        dictationStage = .listening
    }

    /// 松手分发：按松手瞬间命中的按钮决定去向。
    /// - 取消：立即弃稿拆层，不等终稿；
    /// - 其余：finalizing 短暂留驻等 session.finish() 落定拿终稿（finish() 在松手瞬间就跑，松手
    ///   即释放麦克风；落定前不得拆 session/蒙层，也不得用 volatile 文本抢跑）。终稿到手后：
    ///   滑入发送 → 直接落终端（文字 + 回车）并拆层；原地松手 → 停在确认态；空转写 → 直接拆层；
    ///   权限被拒 / 无字可看的失败留驻示错，失败带字则并入确认态。
    private func endDictation() {
        guard let session = dictationSession else { return }
        let zone = dictationZone
        dictationZone = .none
        if zone == .cancel {
            closeDictationOverlay()
            session.cancel()
            return
        }
        dictationStage = .finalizing
        Task {
            let result = await session.finish()
            guard dictationSession === session else { return }
            dictationStage = .settled
            if result.raw.isEmpty {
                switch session.phase {
                case .permissionDenied, .unavailable, .failed:
                    return  // 留驻示错/引导，点任意处关闭
                default:
                    closeDictationOverlay()  // 空转写：无字可落
                }
                return
            }
            if zone == .send {
                closeDictationOverlay()
                deliver(result.preferred)  // the corrected text when accepted
            }
            // zone == .none：停在确认态，等用户点发送 / 点草稿编辑 / 点取消
        }
    }

    /// 确认态点「发送」：终稿已落定，直接取屏上那一版（整理后或原文）落地。
    private func sendDictation() {
        guard let session = dictationSession else { return }
        let text = session.shownText
        closeDictationOverlay()
        deliver(text)
    }

    /// 确认态点草稿文字：落 draft 开成文层继续编辑。
    private func editDictation() {
        guard let session = dictationSession else { return }
        let text = session.shownText
        closeDictationOverlay()
        draft = text
        setComposing(true)
    }

    /// 对讲成稿落地：走与成文层同一条「只发文字」路径；落不下去（任务已退出/无 session）
    /// 退到草稿，用户的话不能凭空消失。
    private func deliver(_ text: String) {
        guard !text.isEmpty else { return }
        if !sendText(text) {
            draft = text
        }
    }

    // MARK: - 逐任务横幅（语义同 plan 046：接管/可启动/输入缓冲满）

    @ViewBuilder
    private func statusStrip(_ task: Coflux_V1_Task) -> some View {
        if client.detachedTaskIDs.contains(task.id) {
            banner(
                text: "此终端正在其他设备上使用",
                icon: "eye",
                tint: Theme.warning,
                actionLabel: "在此使用"
            ) {
                client.startTask(taskID: task.id, cols: termCols, rows: termRows, force: true)
            }
        } else if task.status != .running {
            banner(
                text: task.status == .exited ? "会话已退出" : "终端尚未启动",
                icon: "play.circle",
                tint: Theme.mutedForeground,
                actionLabel: "启动"
            ) {
                client.startTask(taskID: task.id, cols: termCols, rows: termRows)
            }
        } else if task.hasSessionID, client.blockedSessionIDs.contains(task.sessionID) {
            banner(text: "输入过多，正在等待终端处理", icon: "hourglass", tint: Theme.warning, actionLabel: nil, action: nil)
        }
    }

    @ViewBuilder
    private func banner(text: String, icon: String, tint: Color, actionLabel: String?, action: (() -> Void)?) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(Theme.Fonts.label)
            Text(text)
                .font(Theme.Fonts.label.weight(.medium))
                .lineLimit(1)
            Spacer()
            if let actionLabel, let action {
                Button(action: action) {
                    Text(actionLabel)
                        .font(Theme.Fonts.label.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(tint.opacity(0.22)))
                }
            }
        }
        .foregroundStyle(tint)
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 7)
        // Floats over terminal text: an opaque card, tinted.
        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(tint.opacity(0.25), lineWidth: 1))
        .padding(.horizontal, 8)
        .padding(.bottom, 8)
    }
}
