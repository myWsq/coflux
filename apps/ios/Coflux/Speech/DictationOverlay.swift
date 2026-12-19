import CofluxClientCore
import SwiftUI
import UIKit

/// The dictation overlay's targets (plan 068/070 → plan 20261219-ios-floating-voice-key): 取消 and
/// 发送, laid out around the floating voice key the finger holds. Lifting on the key goes to the
/// confirm state; lifting on a target does what the target says.
///
/// The targets used to be measured from the container's bottom edge, for a finger resting at
/// bottom centre. The voice key sits at the terminal's bottom-trailing corner, so everything is
/// now measured from the key's centre: 取消 to its left, 发送 above it, a thumb's sweep away.
/// Drawing (the overlay, in its own coordinates) and hit testing (the page, in global
/// coordinates) build the same `Geometry` from the key's centre and the overlay's frame, so the
/// drawn targets and the hit zones coincide at every window size.
enum DictationZone: Equatable {
    /// On the key, or nowhere in particular: lifting goes to the confirm state.
    case none
    case cancel
    case send

    /// Where the targets are, for a key centred at `key` inside the rectangle `area` the overlay
    /// may use. Any coordinate space, as long as both are in the same one.
    struct Geometry {
        let key: CGPoint
        let area: CGRect

        /// A target's diameter.
        var diameter: CGFloat { 60 }

        /// The targets' distance from the key's centre: a thumb's sweep, shortened where the
        /// window is too small for 取消 or 发送 (with its label) to stay inside it.
        var reach: CGFloat {
            let room = [
                (key.x - area.minX - diameter / 2 - 8) / abs(cos(Self.cancelAngle)),
                (key.y - area.minY - diameter / 2 - Self.labelRoom - 8) / sin(Self.sendAngle),
            ].min() ?? Self.fullReach
            return max(Self.shortestReach, min(Self.fullReach, room))
        }

        /// The angles the targets lie at, counter-clockwise from the trailing direction: 取消
        /// to the left and a little up, 发送 above and a little to the left — the arc a thumb
        /// draws from the bottom-trailing corner.
        private static let cancelAngle = 168.0 * Double.pi / 180
        private static let sendAngle = 100.0 * Double.pi / 180
        /// Half the width of a target's wedge.
        private static let wedge = 33.0 * Double.pi / 180
        private static let fullReach: CGFloat = 118
        private static let shortestReach: CGFloat = 84
        /// The height a target's label takes above it.
        static let labelRoom: CGFloat = 30

        private func angle(_ zone: DictationZone) -> Double? {
            switch zone {
            case .cancel: Self.cancelAngle
            case .send: Self.sendAngle
            case .none: nil
            }
        }

        /// The distance from the key at which a target begins: its boundary is drawn here, and
        /// a finger beyond it (inside the target's wedge) is on the target.
        var threshold: CGFloat { reach - diameter / 2 - diameter * 0.36 }

        /// The angles a target's wedge spans, counter-clockwise from the trailing direction.
        func span(_ zone: DictationZone) -> ClosedRange<Double>? {
            angle(zone).map { ($0 - Self.wedge)...($0 + Self.wedge) }
        }

        /// Points along a target's wedge at `radius` from the key, from one side to the other.
        func arc(_ zone: DictationZone, radius: CGFloat) -> [CGPoint] {
            guard let span = span(zone) else { return [] }
            let steps = 40
            return (0...steps).map { step in
                let angle = span.lowerBound + (span.upperBound - span.lowerBound) * Double(step) / Double(steps)
                return CGPoint(x: key.x + cos(angle) * radius, y: key.y - sin(angle) * radius)
            }
        }

        /// The unit vector from the key toward a target, in screen coordinates (y grows down).
        func direction(_ zone: DictationZone) -> CGVector {
            guard let angle = angle(zone) else { return .zero }
            return CGVector(dx: cos(angle), dy: -sin(angle))
        }

        /// A target's centre.
        func center(_ zone: DictationZone) -> CGPoint {
            let direction = direction(zone)
            return CGPoint(x: key.x + direction.dx * reach, y: key.y + direction.dy * reach)
        }

        /// The target under `point`. A target's zone is a wedge that opens from the key toward
        /// it and runs on to the window's edge: a finger that overshoots the drawn circle, or
        /// slides on toward the screen's edge, still has it ("slide outward" must not miss).
        /// The key itself and the ring around it belong to no target: a finger resting where
        /// it went down is `.none`.
        func zone(at point: CGPoint) -> DictationZone {
            let dx = point.x - key.x
            let dy = point.y - key.y
            let distance = (dx * dx + dy * dy).squareRoot()
            guard distance >= threshold else { return .none }
            let angle = atan2(-dy, dx)
            for zone in [DictationZone.cancel, .send] {
                guard let target = self.angle(zone) else { continue }
                var difference = angle - target
                while difference > .pi { difference -= 2 * .pi }
                while difference < -.pi { difference += 2 * .pi }
                if abs(difference) <= Self.wedge { return zone }
            }
            return .none
        }
    }
}

/// 蒙层交互相位（plan 068）
enum DictationStage: Equatable {
    /// 手指还按在语音键上：按钮是轻量角标，蒙层一概不拦触摸
    case listening
    /// 松手后等 session.finish() 落定的窗口：不出按钮，杜绝终稿到手前的误触
    case finalizing
    /// 终稿落定、手指已离屏：有字 = 确认态（实体按钮 + 可点草稿），
    /// 无字 = 权限被拒 / 失败的留驻示错态（点任意处关闭，064 语义）
    case settled
}

/// The dictation overlay (plan 064/068/070 → plan 20261219-ios-floating-voice-key): it spreads
/// out from the floating voice key once a hold begins, and lies under the key — the key is the
/// page's own view and keeps the finger.
/// - Listening: the orb's glow over a dimmed page, the transcript, and 取消 / 发送 around the
///   key as two faint arcs; past an arc, the band beyond it fills with the target's colour and
///   its name comes up.
///   It takes no touches (the finger is on the key, tracked by its gesture).
/// - Confirm: lifted on the key with text. The transcript holds and can be tapped (edit in the
///   compose layer); the arcs go, and a row of three capsules — 取消, 编辑, 发送 — comes in
///   where the key was. Dictated
///   text always passes this gate before it reaches the terminal: recognition has no undo.
/// - Error / permission: denied, no key configured, or a failure with nothing to show; a tap
///   anywhere dismisses.
struct DictationOverlay: View {
    @ObservedObject var session: DictationSession
    /// The target under the finger: lights it here, and decides what a lift does.
    let zone: DictationZone
    let stage: DictationStage
    /// The voice key's centre, in global coordinates: everything is laid out around it.
    let keyCenter: CGPoint
    /// 确认态点「取消」/ 留驻示错点任意处：同一个动作——弃稿拆层。
    let onDiscard: () -> Void
    /// 确认态点「发送」：调用方把终稿落终端（文字 + 回车）。
    let onSend: () -> Void
    /// 确认态点草稿文字或「编辑」：调用方把文字落 draft 并打开成文层。
    let onEdit: () -> Void
    /// 未配置 Key 时的「去设置」：调用方关掉浮层并打开语音识别设置。
    let onOpenSettings: () -> Void

    private var text: String {
        session.displayText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 确认态：手指已离屏、终稿落定且有字可确认。失败但已转写出文字并入此态（多一条错误标注）。
    private var confirming: Bool { stage == .settled && !text.isEmpty }

    /// 留驻示错/引导：手指已离屏但没字可确认，背景可点关闭。
    private var resting: Bool { stage == .settled && text.isEmpty }

    private var failedMessage: String? {
        if case .failed(let message) = session.phase { return message }
        return nil
    }

    var body: some View {
        GeometryReader { proxy in
            // The same geometry the page hit-tests with, moved into this view's coordinates.
            let origin = proxy.frame(in: .global).origin
            let geometry = DictationZone.Geometry(
                key: CGPoint(x: keyCenter.x - origin.x, y: keyCenter.y - origin.y),
                area: CGRect(origin: .zero, size: proxy.size)
            )
            ZStack {
                scrim
                if !resting {
                    OrbGlow(
                        meter: session.meter,
                        tint: tint(zone),
                        center: geometry.key,
                        listening: stage == .listening
                    )
                }
                content(geometry)
                if stage == .listening {
                    boundary(.cancel, icon: "xmark", label: "取消", geometry: geometry)
                    boundary(.send, icon: "arrow.up", label: "发送", geometry: geometry)
                }
                if confirming {
                    confirmBar(geometry)
                }
            }
            .animation(.spring(response: 0.32, dampingFraction: 0.72), value: zone)
            .animation(.smooth(duration: 0.2), value: stage)
        }
        // hit-testing 两态（plan 066 老坑）：进行中蒙层一概不拦触摸——手指还按在语音键上，
        // DragGesture 在跟踪它；确认态必须收按钮与草稿的点击。finalizing 期间也关着。新视图不单独
        // 加手势或 allowsHitTesting，一概走这一条（landmine）。
        .allowsHitTesting(stage == .settled)
        // 手指压在按钮上会挡住高亮，进出给一记轻触觉（触发值就是命中区本身）
        .sensoryFeedback(.selection, trigger: zone)
        .transition(.opacity)
    }

    /// The colour of a target, and of the orb's light while the finger is on it.
    private func tint(_ zone: DictationZone) -> Color {
        switch zone {
        case .cancel: Theme.destructive
        case .send: Theme.primary
        case .none: Theme.microphone
        }
    }

    // MARK: - Transcript

    /// The transcript with its status line, in the part of the overlay the targets
    /// leave free: above 发送 where the window is tall enough, otherwise beside it, above 取消.
    private func content(_ geometry: DictationZone.Geometry) -> some View {
        let size = geometry.area.size
        let labelled = geometry.diameter / 2 + DictationZone.Geometry.labelRoom + 12
        let aboveSend = geometry.center(.send).y - labelled
        let stacked = aboveSend >= 240
        let floor = stacked ? aboveSend : geometry.center(.cancel).y - labelled
        let trailing = stacked ? 16 : size.width - (geometry.center(.send).x - geometry.diameter / 2) + 12
        return VStack(spacing: 16) {
            Spacer(minLength: 12)
            if !resting { bubble }
            if confirming, let failedMessage {
                Text(failedMessage)
                    .font(Theme.Fonts.meta)
                    .foregroundStyle(Theme.destructive)
                    .multilineTextAlignment(.center)
            }
            if stage == .listening {
                Text(hint)
                    .font(Theme.Fonts.label.weight(.medium))
                    .foregroundStyle(zone == .none ? Theme.mutedForeground : tint(zone))
                    .contentTransition(.opacity)
            }
            if resting {
                Spacer(minLength: 12)
                restingFooter
                    .padding(.bottom, 48)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.leading, 16)
        .padding(.trailing, resting ? 16 : trailing)
        .padding(.bottom, resting ? 0 : max(0, size.height - floor))
    }

    /// What lifting the finger does right now, in two words (owner's call, 2026-12-19: keep
    /// these, drop the longer how-to).
    private var hint: String {
        switch zone {
        case .cancel: "松开取消"
        case .send: "松开发送"
        case .none: "松开确认"
        }
    }

    private var scrim: some View {
        ZStack {
            VariableBlurView(intensity: 0.45)
            Theme.terminal.opacity(0.66)
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
        // 确认态背景不吞稿：弃稿只走显式的「取消」按钮
        .onTapGesture { if resting { onDiscard() } }
    }

    /// The transcript: no card and no field — the words stand on the dimmed page, beside a thin
    /// line of the orb's light that fades out at both ends, as the targets' arcs do. A status
    /// line sits above them. While listening it is display only; in the confirm state a tap on
    /// the words opens the compose layer to edit them.
    /// The status line stays outside the edit button so the 看原文 / 看整理后 toggle is its own
    /// control (plan 20261109-dictation-refine).
    private var bubble: some View {
        let accent = confirming ? Theme.foreground.opacity(0.5) : tint(zone)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle()
                    .fill(status.tint)
                    .frame(width: 6, height: 6)
                    .shadow(color: status.tint.opacity(0.9), radius: 4)
                Text(status.text)
                    .font(Theme.Fonts.meta.weight(.semibold))
                    .foregroundStyle(status.tint)
                    .lineLimit(1)
                if let detail = status.detail {
                    Text(detail)
                        .font(Theme.Fonts.meta)
                        .foregroundStyle(Theme.mutedForeground)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if confirming, session.result?.hasDistinctRefinement == true {
                    Button(session.showsOriginal ? "看整理后" : "看原文") {
                        session.showsOriginal.toggle()
                    }
                    .buttonStyle(.plain)
                    .font(Theme.Fonts.meta.weight(.semibold))
                    .foregroundStyle(Theme.primary)
                    .lineLimit(1)
                    .fixedSize()
                }
            }
            if confirming {
                Button(action: onEdit) { transcript.contentShape(Rectangle()) }
                    .buttonStyle(.plain)
            } else {
                transcript
            }
        }
        .padding(.leading, 16)
        .padding(.vertical, 4)
        .overlay(alignment: .leading) {
            Capsule()
                .fill(
                    LinearGradient(
                        colors: [accent.opacity(0), accent, accent, accent.opacity(0)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(width: 2)
                .shadow(color: accent.opacity(0.8), radius: 6)
        }
        .frame(maxWidth: 560, alignment: .leading)
        .padding(.horizontal, 8)
    }

    /// While listening the live text; in the confirm state the version on screen (corrected or
    /// original).
    private var transcript: some View {
        let shown = confirming ? session.shownText : session.displayText
        return Text(shown.isEmpty ? "请说话…" : shown)
            .font(.title2.weight(.medium))
            .foregroundStyle(
                shown.isEmpty
                    ? Theme.mutedForeground
                    : (session.isVolatile && !confirming ? Theme.foreground.opacity(0.62) : Theme.foreground)
            )
            // The words lie straight on the blurred terminal: a soft shadow keeps them legible.
            .shadow(color: .black.opacity(0.7), radius: 8)
            .lineSpacing(4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// The status line: what the overlay is doing. It does not name the engine (owner's call,
    /// 2026-12-19: it read as noise).
    private var status: (text: String, detail: String?, tint: Color) {
        if confirming {
            switch session.result?.outcome {
            case .refined:
                return (session.showsOriginal ? "原文" : "已整理", "点按文字可编辑", Theme.foreground)
            case .notRefined: return ("未整理", "点按文字可编辑", Theme.foreground)
            case .off, nil: return ("识别结果", "点按文字可编辑", Theme.foreground)
            }
        }
        if stage == .finalizing {
            return (session.isRefining ? "正在整理…" : "正在识别…", nil, Theme.mutedForeground)
        }
        switch session.phase {
        case .active:
            return ("正在聆听", nil, Theme.microphone)
        case .connecting: return ("连接中…", nil, Theme.mutedForeground)
        case .unavailable: return ("语音输入不可用", nil, Theme.warning)
        case .permissionDenied, .failed: return ("正在聆听", nil, Theme.mutedForeground)
        }
    }

    // MARK: - Targets (listening)

    /// A target: not a button but a boundary — a faint arc around the key that fades out at
    /// both ends, with a small mark beyond it. The arc lies exactly where the hit zone begins
    /// (`Geometry.threshold`).
    /// Once the finger is past the arc, the band beyond it fills with the target's colour, as a
    /// lit margin along the line, and the target's name comes up in it. The arcs are for a
    /// finger that is down; the confirm state has buttons instead (`confirmBar`).
    private func boundary(
        _ target: DictationZone,
        icon: String,
        label: String,
        geometry: DictationZone.Geometry
    ) -> some View {
        let active = zone == target
        let lit = active
        let tint = tint(target)
        let inner = geometry.arc(target, radius: geometry.threshold)
        let depth: CGFloat = 96
        let outer = geometry.arc(target, radius: geometry.threshold + depth)
        let width = max(geometry.area.width, 1)
        let height = max(geometry.area.height, 1)
        let keyPoint = UnitPoint(x: geometry.key.x / width, y: geometry.key.y / height)
        // SwiftUI measures angles clockwise on screen; the geometry counter-clockwise.
        let span = geometry.span(target) ?? 0...0
        let fade = AngularGradient(
            stops: [
                .init(color: .white.opacity(0), location: 0),
                .init(color: .white, location: 0.3),
                .init(color: .white, location: 0.7),
                .init(color: .white.opacity(0), location: 1),
            ],
            center: keyPoint,
            startAngle: .radians(-span.upperBound),
            endAngle: .radians(-span.lowerBound)
        )
        let band = Path { path in
            guard let first = inner.first else { return }
            path.move(to: first)
            for point in inner.dropFirst() { path.addLine(to: point) }
            for point in outer.reversed() { path.addLine(to: point) }
            path.closeSubpath()
        }
        return ZStack {
            // The lit margin beyond the line.
            band
                .fill(
                    RadialGradient(
                        colors: [tint.opacity(0.6), tint.opacity(0.18), tint.opacity(0)],
                        center: keyPoint,
                        startRadius: geometry.threshold,
                        endRadius: geometry.threshold + depth
                    )
                )
                .mask(Rectangle().fill(fade))
                .blur(radius: 6)
                .blendMode(.plusLighter)
                .opacity(active ? 1 : 0)
            // The line itself.
            Path { path in
                guard let first = inner.first else { return }
                path.move(to: first)
                for point in inner.dropFirst() { path.addLine(to: point) }
            }
            .stroke(lit ? tint : Theme.foreground.opacity(0.3), style: StrokeStyle(lineWidth: active ? 2.5 : 1.5, lineCap: .round))
            .mask(Rectangle().fill(fade))
            .shadow(color: lit ? tint.opacity(0.9) : .clear, radius: 8)
            // The mark, and the name that comes up with the colour.
            VStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: lit ? 20 : 15, weight: .semibold))
                if lit {
                    Text(label)
                        .font(Theme.Fonts.label.weight(.semibold))
                        .fixedSize()
                        .transition(.opacity.combined(with: .scale(scale: 0.8)))
                }
            }
            .foregroundStyle(lit ? (target == .send ? Theme.primary : tint) : Theme.mutedForeground.opacity(0.8))
            .position(geometry.center(target))
        }
        .accessibilityHidden(true)
        .transition(.opacity)
    }

    // MARK: - Buttons (confirm)

    /// The confirm state's actions: a row of three capsules on the key's line, ending where the
    /// key was — 取消, 编辑, 发送. The arcs meant "slide here"; with the finger off the screen
    /// these must read as things to tap, so they are closed shapes with a name each, in the
    /// arcs' thin lit line. 发送 is the filled one.
    private func confirmBar(_ geometry: DictationZone.Geometry) -> some View {
        let height: CGFloat = 48
        let trailing = max(12, geometry.area.width - geometry.key.x - 28)
        return HStack(spacing: 10) {
            confirmCapsule("取消", icon: "xmark", tint: Theme.destructive, filled: false, height: height, action: onDiscard)
            confirmCapsule("编辑", icon: "pencil", tint: Theme.foreground, filled: false, height: height, action: onEdit)
            confirmCapsule("发送", icon: "arrow.up", tint: Theme.primary, filled: true, height: height, action: onSend)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .padding(.trailing, trailing)
        .padding(.top, max(0, geometry.key.y - height / 2))
        .transition(.scale(scale: 0.7, anchor: .trailing).combined(with: .opacity))
    }

    private func confirmCapsule(
        _ label: String,
        icon: String,
        tint: Color,
        filled: Bool,
        height: CGFloat,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                Text(label)
                    .font(Theme.Fonts.label.weight(.semibold))
                    .fixedSize()
            }
            .foregroundStyle(filled ? Theme.primaryForeground : tint)
            .padding(.horizontal, filled ? 22 : 16)
            .frame(height: height)
            .background(Capsule().fill(filled ? tint : Theme.terminal.opacity(0.55)))
            .overlay(Capsule().strokeBorder(tint.opacity(filled ? 0 : 0.75), lineWidth: 1.5))
            .shadow(color: tint.opacity(filled ? 0.45 : 0.35), radius: filled ? 12 : 7)
            .contentShape(Capsule())
        }
        .buttonStyle(KeyPressStyle())
    }

    /// 留驻态（没有底座与按钮）：权限引导、Key 未配置、无字失败。
    @ViewBuilder
    private var restingFooter: some View {
        switch session.phase {
        case .unavailable(.notConfigured(let provider)):
            VStack(spacing: 8) {
                Text("语音输入不可用：未配置 \(provider.displayName) API Key")
                    .font(Theme.Fonts.label)
                    .foregroundStyle(Theme.foreground)
                    .multilineTextAlignment(.center)
                Button("去设置", action: onOpenSettings)
                    .font(Theme.Fonts.label.weight(.semibold))
                    .foregroundStyle(Theme.primary)
            }
        case .unavailable(.outdatedServer):
            Text("语音输入不可用：服务器版本过旧，不支持语音识别设置")
                .font(Theme.Fonts.label)
                .foregroundStyle(Theme.foreground)
                .multilineTextAlignment(.center)
        case .permissionDenied:
            VStack(spacing: 8) {
                Text("需要麦克风权限")
                    .font(Theme.Fonts.label)
                    .foregroundStyle(Theme.foreground)
                Button("前往设置") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .font(Theme.Fonts.label.weight(.semibold))
                .foregroundStyle(Theme.primary)
            }
        case .failed(let message):
            // 走到这里 = 失败且无字可看（有字的并入确认态，标注在气泡下）
            Text(message)
                .font(Theme.Fonts.label)
                .foregroundStyle(Theme.destructive)
        default:
            EmptyView()
        }
    }
}

/// The orb's light on the dimmed page: a glow centred on the voice key that widens and
/// brightens with the microphone's level, so the overlay reads as coming out of the orb.
private struct OrbGlow: View {
    let meter: DictationLevelMeter
    let tint: Color
    let center: CGPoint
    let listening: Bool

    var body: some View {
        let level = listening ? meter.value : 0
        let radius = 190 + 170 * level
        Circle()
            .fill(
                RadialGradient(
                    colors: [tint.opacity(0.34 + 0.3 * level), tint.opacity(0.1), tint.opacity(0)],
                    center: .center,
                    startRadius: 0,
                    endRadius: radius
                )
            )
            .frame(width: radius * 2, height: radius * 2)
            .position(center)
            .blendMode(.plusLighter)
            .opacity(listening ? 1 : 0.45)
            .animation(.easeOut(duration: 0.16), value: level)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
