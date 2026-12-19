import CofluxClientCore
import SwiftUI
import UIKit

/// The dictation overlay's targets (plan 068/070 → plan 20261219-ios-floating-voice-key): 取消 and
/// 发送, laid out around the floating voice key the finger holds. Lifting on the key goes to the
/// confirm state; lifting on a target does what the target says.
///
/// The targets used to be measured from the container's bottom edge, for a finger resting at
/// bottom centre. The voice key sits wherever it was dragged to (the bottom-trailing corner by
/// default), so everything is measured from the key's centre and opens into the window: 取消
/// sideways, 发送 up or down, a thumb's sweep away.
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
            let across = inward.dx < 0 ? key.x - area.minX : area.maxX - key.x
            let along = inward.dy < 0 ? key.y - area.minY : area.maxY - key.y
            let room = [
                (across - diameter / 2 - 8) / cos(Self.cancelTilt),
                (along - diameter / 2 - Self.labelRoom - 8) / cos(Self.sendTilt),
            ].min() ?? Self.fullReach
            return max(Self.shortestReach, min(Self.fullReach, room))
        }

        /// Which way the window's inside lies from the key, per axis (±1; y grows down). The
        /// key can be dragged to any edge, and the targets always open into the window: for a
        /// key at the bottom-trailing corner, 取消 to its left and 发送 above it.
        var inward: CGVector {
            CGVector(dx: key.x > area.midX ? -1 : 1, dy: key.y > area.midY ? -1 : 1)
        }

        /// How far each target leans off its axis toward the other: the arc a thumb draws.
        private static let cancelTilt = 12.0 * Double.pi / 180
        private static let sendTilt = 10.0 * Double.pi / 180
        /// Half the width of a target's wedge.
        private static let wedge = 33.0 * Double.pi / 180
        private static let fullReach: CGFloat = 118
        private static let shortestReach: CGFloat = 84
        /// The height a target's label takes above it.
        static let labelRoom: CGFloat = 30

        private func angle(_ zone: DictationZone) -> Double? {
            switch zone {
            // Counter-clockwise from the trailing direction, y up: 取消 lies across (sideways
            // into the window), 发送 along (up or down into it).
            case .cancel: atan2(-inward.dy * sin(Self.cancelTilt), inward.dx * cos(Self.cancelTilt))
            case .send: atan2(-inward.dy * cos(Self.sendTilt), inward.dx * sin(Self.sendTilt))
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
///   compose layer); the arcs of 取消 and 发送 stay where they were, lit and named, and their
///   bands take taps; 编辑 is a ring where the key was. Dictated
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
                if stage == .listening || confirming {
                    boundary(.cancel, icon: "xmark", label: "取消", geometry: geometry, action: onDiscard)
                    boundary(.send, icon: "arrow.up", label: "发送", geometry: geometry, action: onSend)
                }
                if confirming {
                    editMark(at: geometry.key)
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

    /// The engine badge, the transcript and the hint, in the part of the overlay the targets
    /// leave free: beyond 发送 (above it for a key in the lower half, below it for one in the
    /// upper half) where the window has the room, otherwise beside it, beyond 取消.
    private func content(_ geometry: DictationZone.Geometry) -> some View {
        let size = geometry.area.size
        let labelled = geometry.diameter / 2 + DictationZone.Geometry.labelRoom + 12
        let keyLow = geometry.inward.dy < 0
        let send = geometry.center(.send)
        let cancel = geometry.center(.cancel)
        // The room beyond 发送, measured from the window's far edge.
        let beyondSend = keyLow ? send.y - labelled : size.height - send.y - labelled
        let stacked = beyondSend >= 240
        let limit = stacked ? beyondSend : (keyLow ? cancel.y - labelled : size.height - cancel.y - labelled)
        let reserved = resting ? 0 : max(0, size.height - limit)
        // Beside 发送, the content keeps to the side the key is not on.
        let keyTrailing = geometry.inward.dx < 0
        let side = stacked || resting
            ? 16
            : (keyTrailing ? size.width - (send.x - geometry.diameter / 2) : send.x + geometry.diameter / 2) + 12
        return VStack(spacing: 16) {
            if keyLow || resting { Spacer(minLength: 12) }
            engineBadge
            bubble
            if confirming, let failedMessage {
                Text(failedMessage)
                    .font(Theme.Fonts.meta)
                    .foregroundStyle(Theme.destructive)
                    .multilineTextAlignment(.center)
            }
            if !resting {
                Text(hint)
                    .font(Theme.Fonts.label.weight(.medium))
                    .foregroundStyle(zone == .none ? Theme.mutedForeground : tint(zone))
                    .contentTransition(.opacity)
            }
            if resting {
                Spacer(minLength: 12)
                restingFooter
                    .padding(.bottom, 48)
            } else if !keyLow {
                Spacer(minLength: 12)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.leading, keyTrailing ? 16 : side)
        .padding(.trailing, keyTrailing ? side : 16)
        .padding(.bottom, keyLow ? reserved : 0)
        .padding(.top, keyLow ? 0 : reserved)
    }

    private var hint: String {
        if confirming { return "确认后发送" }
        if stage == .finalizing { return session.isRefining ? "正在整理…" : "正在识别…" }
        switch zone {
        case .cancel: return "松开取消"
        case .send: return "松开发送"
        case .none: return "松开确认 · 滑到按钮直接执行"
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

    /// 转写气泡：进行中纯展示；确认态可点，点进成文层编辑。
    /// The header stays outside the edit button so the 看原文 / 看整理后 toggle is its own control
    /// (plan 20261109-dictation-refine).
    private var bubble: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Text(header)
                    .font(Theme.Fonts.meta)
                    .foregroundStyle(Theme.mutedForeground)
                    .lineLimit(1)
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
        .padding(18)
        .frame(maxWidth: 560)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 26))
        .overlay(RoundedRectangle(cornerRadius: 26).strokeBorder(Theme.border, lineWidth: 1))
    }

    /// While listening the live text; in the confirm state the version on screen (corrected or
    /// original).
    private var transcript: some View {
        let shown = confirming ? session.shownText : session.displayText
        return Text(shown.isEmpty ? "请说话…" : shown)
            .font(Theme.Fonts.transcript)
            .foregroundStyle(session.isVolatile && !confirming ? Theme.mutedForeground : Theme.foreground)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var header: String {
        guard confirming else { return "正在聆听" }
        switch session.result?.outcome {
        case .refined: return session.showsOriginal ? "识别结果 · 原文" : "识别结果 · 已整理"
        case .notRefined: return "识别结果 · 未整理"
        case .off, nil: return "识别结果 · 点按文字可编辑"
        }
    }

    // MARK: - Targets (listening)

    /// A target: not a button but a boundary — a faint arc around the key that fades out at
    /// both ends, with a small mark beyond it. The arc lies exactly where the hit zone begins
    /// (`Geometry.threshold`).
    /// - While the finger is down: once it is past the arc, the band beyond it fills with the
    ///   target's colour, as a lit margin along the line, and the target's name comes up in it.
    /// - In the confirm state the same arcs stay, softly lit and named, and a tap anywhere in a
    ///   band does what it says.
    private func boundary(
        _ target: DictationZone,
        icon: String,
        label: String,
        geometry: DictationZone.Geometry,
        action: @escaping () -> Void
    ) -> some View {
        let active = stage == .listening && zone == target
        let lit = active || confirming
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
                .opacity(active ? 1 : (confirming ? 0.5 : 0))
            // The line itself.
            Path { path in
                guard let first = inner.first else { return }
                path.move(to: first)
                for point in inner.dropFirst() { path.addLine(to: point) }
            }
            .stroke(lit ? tint : Theme.foreground.opacity(0.3), style: StrokeStyle(lineWidth: active ? 2.5 : (confirming ? 2 : 1.5), lineCap: .round))
            .mask(Rectangle().fill(fade))
            .shadow(color: lit ? tint.opacity(active ? 0.9 : 0.5) : .clear, radius: 8)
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
        // The band is the whole tap target in the confirm state (the overlay takes no touches
        // while the finger is down).
        .contentShape(band)
        .onTapGesture { if confirming { action() } }
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { if confirming { action() } }
        .transition(.opacity)
    }

    // MARK: - Edit (confirm)

    /// 编辑, where the key was: a ring in the arcs' line, not a filled button. The transcript
    /// itself opens the editor too.
    private func editMark(at center: CGPoint) -> some View {
        Button(action: onEdit) {
            VStack(spacing: 3) {
                Image(systemName: "pencil")
                    .font(.system(size: 17, weight: .semibold))
                Text("编辑")
                    .font(Theme.Fonts.meta.weight(.semibold))
                    .fixedSize()
            }
            .foregroundStyle(Theme.foreground)
            .frame(width: 64, height: 64)
            .overlay(Circle().strokeBorder(Theme.foreground.opacity(0.35), lineWidth: 1.5))
            .contentShape(Circle().inset(by: -8))
        }
        .buttonStyle(.plain)
        .position(center)
        .transition(.scale(scale: 0.6).combined(with: .opacity))
    }

    @ViewBuilder
    private var engineBadge: some View {
        switch session.phase {
        case .active(let provider, let withContext):
            badge(withContext ? "\(provider.shortName) · 带语境" : provider.shortName, tint: Theme.success)
        case .connecting:
            badge("连接中…", tint: Theme.mutedForeground)
        case .unavailable:
            // At rest the footer explains it; while the finger is down, say it up front.
            if resting { EmptyView() } else { badge("语音输入不可用", tint: Theme.warning) }
        case .permissionDenied, .failed:
            EmptyView()
        }
    }

    private func badge(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(Theme.Fonts.meta.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Capsule().fill(tint.opacity(0.15)))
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
