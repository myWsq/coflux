import SwiftUI
import UIKit

/// What the voice key's orb is doing.
enum VoiceOrbMode: Equatable {
    /// Nobody is talking: a slow, translucent orb.
    case rest
    /// The finger is down and the microphone is open; the zone is the target under the finger.
    case listening(DictationZone)
    /// The finger has lifted and the final text is on its way.
    case finalizing
    /// The dictation overlay has the screen to itself (confirm and error states).
    case away
}

/// The terminal page's floating voice key (plan 20261219-ios-floating-voice-key): hold to talk,
/// drag to move. It floats over the terminal in every layout, resting against the edge it was
/// last dropped near (the bottom-trailing corner at first), and is the one hand-drawn floating
/// button of the app (`AGENTS.md`).
///
/// The page owns exactly one of these and keeps it mounted in one place: this view carries the
/// hold gesture, and a pressed view that is rebuilt or removed ends the hold (`HoldToTalk`).
/// Everything the orb does while talking — growing, swelling with the voice, leaning toward
/// 取消 or 发送 — is drawn inside this fixed frame's `VoiceOrb` and never moves the frame.
struct VoiceKey: View {
    let mode: VoiceOrbMode
    /// The dictation session's level meter while one is open.
    let meter: DictationLevelMeter?
    /// The direction of the target under the finger, as a unit vector; zero for none.
    let pull: CGVector
    /// Whether the key is on screen at all: the orb stops animating when it is not.
    let shown: Bool
    let onPrewarm: () -> Void
    let onBegin: () -> Void
    let onMove: (CGPoint) -> Void
    let onEnd: () -> Void
    let onAbort: () -> Void
    /// The key is being dragged: the finger's translation since it went down.
    let onDrag: (CGSize) -> Void
    /// The drag ended; the translation the movement was heading for.
    let onDrop: (CGSize) -> Void

    @State private var pressed = false
    @State private var moving = false

    /// The key's diameter at rest: the frame the gesture lives in.
    static let diameter: CGFloat = 56
    /// The gap to the page's side edges.
    static let sideMargin: CGFloat = 12
    /// The gap to what lies below it (the dock, the keyboard or the page's bottom) and above.
    static let bottomMargin: CGFloat = 12
    /// The strip of the terminal's trailing edge the key occupies: what floats beside it keeps
    /// out of this width, what floats above it starts above this height.
    static let columnWidth: CGFloat = diameter + sideMargin + 8
    static let columnHeight: CGFloat = diameter + bottomMargin + 4

    var body: some View {
        VoiceOrb(mode: mode, pressed: pressed || moving, meter: meter, pull: pull, animating: shown)
            .frame(width: Self.diameter, height: Self.diameter)
            // A little larger than the orb: the thumb lands on it without looking.
            .contentShape(Circle().inset(by: -8))
            // A tap only answers: talking needs the hold.
            .onTapGesture { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
            .modifier(HoldToTalk(
                onPrewarm: onPrewarm,
                onBegin: onBegin,
                onMove: onMove,
                onEnd: onEnd,
                onAbort: onAbort,
                onPressing: { pressed = $0 }
            ))
            // Moving off at once drags the key; holding still talks. The two exclude each
            // other: the hold's long press fails once the finger has moved 10 pt, and this
            // drag only begins beyond that — and never once a hold has begun.
            .simultaneousGesture(
                DragGesture(minimumDistance: 12, coordinateSpace: .global)
                    .onChanged { value in
                        if !moving {
                            guard mode == .rest else { return }
                            moving = true
                        }
                        onDrag(value.translation)
                    }
                    .onEnded { value in
                        guard moving else { return }
                        moving = false
                        onDrop(value.predictedEndTranslation)
                    }
            )
            .accessibilityElement()
            .accessibilityLabel("说话")
            .accessibilityHint("按住说话")
            .accessibilityAddTraits(.isButton)
    }
}

// MARK: - The orb

/// The fluid orb: a blob of flowing gradient with a glow behind it. Pure drawing, no touches.
///
/// - Rest: black glass with green light flowing through it, translucent, a faint breath.
/// - Listening: it grows, its edge swells with the microphone's level and its glow widens; over
///   取消 it turns red and leans that way, over 发送 it turns white and leans that way.
/// - Finalizing: it settles back, calm, while the final text arrives.
/// - With Reduce Motion the flow stops; the states still cross-fade.
struct VoiceOrb: View {
    let mode: VoiceOrbMode
    let pressed: Bool
    let meter: DictationLevelMeter?
    let pull: CGVector
    let animating: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var dynamics = OrbDynamics()

    private var listening: Bool {
        if case .listening = mode { return true }
        return false
    }

    private var zone: DictationZone {
        if case .listening(let zone) = mode { return zone }
        return .none
    }

    private var paused: Bool {
        reduceMotion || !animating || scenePhase != .active || mode == .away
    }

    var body: some View {
        // At rest the flow is slow: half the frames are enough, and it is on screen for hours.
        TimelineView(.animation(minimumInterval: listening ? nil : 1.0 / 30, paused: paused)) { context in
            let frame = dynamics.advance(
                to: context.date,
                level: listening ? (meter?.value ?? 0) : 0,
                mode: mode,
                still: reduceMotion
            )
            orb(frame)
        }
        .scaleEffect(scale)
        .offset(x: pull.dx * leanDistance, y: pull.dy * leanDistance)
        .opacity(opacity)
        .animation(.spring(response: 0.34, dampingFraction: 0.68), value: mode)
        .animation(.easeOut(duration: 0.12), value: pressed)
        .accessibilityHidden(true)
    }

    /// How far the orb leans toward the target under the finger.
    private var leanDistance: CGFloat { zone == .none ? 0 : 20 }

    private var scale: CGFloat {
        switch mode {
        case .rest: pressed ? 0.9 : 1
        case .listening(let zone): zone == .none ? 1.5 : 1.34
        case .finalizing: 1.12
        case .away: 0.6
        }
    }

    private var opacity: Double {
        switch mode {
        case .rest: pressed ? 1 : 0.72
        case .listening, .finalizing: 1
        case .away: 0
        }
    }

    private func orb(_ frame: OrbDynamics.Frame) -> some View {
        let palette = OrbPalette.blend(rest: frame.rest, cancel: frame.cancel, send: frame.send, calm: frame.calm)
        let blob = OrbBlob(time: frame.flow, amplitude: frame.amplitude)
        return ZStack {
            // The glow: the same blob, blurred and wider the louder the voice.
            blob
                .fill(palette.glow)
                .scaleEffect(1.1 + 0.5 * frame.level)
                .blur(radius: 10 + 16 * frame.level)
                .opacity(0.35 + 0.45 * frame.level + (listening ? 0.15 : 0))
            blob
                .fill(palette.mesh(time: frame.flow))
            // A soft light from above gives the blob its volume.
            blob
                .fill(
                    RadialGradient(
                        // Dimmer at rest: a white sheen would grey the dark orb.
                        colors: [.white.opacity(0.42 - 0.3 * frame.rest), .white.opacity(0)],
                        center: UnitPoint(x: 0.34, y: 0.24),
                        startRadius: 0,
                        endRadius: VoiceKey.diameter * 0.55
                    )
                )
                .blendMode(.plusLighter)
            blob
                .stroke(palette.rim, lineWidth: 0.8 + 0.5 * frame.rest)
            Image(systemName: glyph)
                .font(.system(size: 21, weight: .semibold))
                .foregroundStyle(palette.glyph)
                .contentTransition(.symbolEffect(.replace))
                // The glyph does not grow with the orb: it stays a mark, not a picture.
                .scaleEffect(listening ? 0.8 : 1)
        }
        .scaleEffect(1 + 0.16 * frame.level)
    }

    private var glyph: String {
        switch mode {
        case .listening(.cancel): "xmark"
        case .listening(.send): "arrow.up"
        case .finalizing: "ellipsis"
        default: "mic.fill"
        }
    }
}

/// The orb's outline: a circle whose radius ripples with a few slow waves. `amplitude` is the
/// ripple's depth as a fraction of the radius.
private struct OrbBlob: Shape {
    var time: Double
    var amplitude: Double

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = min(rect.width, rect.height) / 2
        let steps = 96
        var path = Path()
        for step in 0...steps {
            let angle = Double(step) / Double(steps) * 2 * .pi
            let ripple = 0.5 * sin(angle * 2 + time * 1.3)
                + 0.3 * sin(angle * 3 - time * 1.9 + 1.7)
                + 0.2 * sin(angle * 5 + time * 2.6 + 0.6)
            let reach = radius * (1 + amplitude * ripple)
            let point = CGPoint(x: center.x + cos(angle) * reach, y: center.y + sin(angle) * reach)
            if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        return path
    }
}

/// The orb's motion between frames: the flow's clock, the smoothed level and the colour mixes.
/// A plain object the timeline advances once per frame; nothing observes it.
private final class OrbDynamics {
    struct Frame {
        /// The flow's own time: it runs faster while the voice is loud, and never jumps.
        var flow: Double
        /// The microphone's level, eased: quick to rise, slow to fall.
        var level: Double
        /// The outline's ripple depth.
        var amplitude: Double
        /// How far the colours have turned to 取消's, 发送's and the waiting state's.
        var cancel: Double
        var send: Double
        var calm: Double
        /// How far the orb is in its resting look: dark, with green light running through it.
        var rest: Double
    }

    private var last: Date?
    private var flow = 0.0
    private var level = 0.0
    private var cancel = 0.0
    private var send = 0.0
    private var calm = 0.0
    private var rest = 1.0

    func advance(to date: Date, level target: Double, mode: VoiceOrbMode, still: Bool) -> Frame {
        // A long gap (the timeline was paused) is one frame, not a leap.
        let elapsed = min(0.1, max(0, last.map { date.timeIntervalSince($0) } ?? 0))
        last = date

        let listening: Bool
        var zone = DictationZone.none
        if case .listening(let current) = mode {
            listening = true
            zone = current
        } else {
            listening = false
        }

        level = ease(level, toward: target, rate: target > level ? 22 : 5, elapsed: elapsed)
        cancel = ease(cancel, toward: zone == .cancel ? 1 : 0, rate: 12, elapsed: elapsed)
        send = ease(send, toward: zone == .send ? 1 : 0, rate: 12, elapsed: elapsed)
        calm = ease(calm, toward: mode == .finalizing ? 1 : 0, rate: 8, elapsed: elapsed)
        let resting = mode == .rest || mode == .away
        rest = ease(rest, toward: resting ? 1 : 0, rate: 9, elapsed: elapsed)
        if still {
            // Reduce Motion: no flow, and the values land at once.
            level = target
            cancel = zone == .cancel ? 1 : 0
            send = zone == .send ? 1 : 0
            calm = mode == .finalizing ? 1 : 0
            rest = resting ? 1 : 0
        } else {
            flow += elapsed * (listening ? 1.5 + 2.2 * level : 0.55)
        }

        let breath = listening ? 0 : 0.012 * sin(flow * 1.6)
        let amplitude = listening ? 0.05 + 0.15 * level : 0.035 + breath
        return Frame(flow: flow, level: level, amplitude: amplitude, cancel: cancel, send: send, calm: calm, rest: rest)
    }

    /// Exponential approach, independent of the frame rate.
    private func ease(_ value: Double, toward target: Double, rate: Double, elapsed: Double) -> Double {
        value + (target - value) * (1 - exp(-rate * elapsed))
    }
}

/// The orb's colours for one frame: the recording oranges, turned toward the resting black and
/// green, 取消's reds, 发送's whites or the waiting state's greys by the amounts the dynamics
/// give.
private struct OrbPalette {
    /// Nine colours for the mesh, the glow behind it and the glyph on it.
    var stops: [RGB]
    var glowColor: RGB
    var glyphColor: RGB
    /// The outline's colour and opacity.
    var rimColor: RGB
    var rimOpacity: Double

    struct RGB {
        var red: Double
        var green: Double
        var blue: Double

        init(_ red: Double, _ green: Double, _ blue: Double) {
            self.red = red
            self.green = green
            self.blue = blue
        }

        var color: Color { Color(red: red, green: green, blue: blue) }

        func mixed(with other: RGB, by amount: Double) -> RGB {
            RGB(
                red + (other.red - red) * amount,
                green + (other.green - green) * amount,
                blue + (other.blue - blue) * amount
            )
        }
    }

    var glow: Color { glowColor.color }
    var glyph: Color { glyphColor.color }
    var rim: Color { rimColor.color.opacity(rimOpacity) }

    /// `Theme.microphone` and its neighbours: amber, coral and a touch of magenta.
    private static let voice = OrbPalette(
        stops: [
            RGB(1.00, 0.78, 0.28), RGB(1.00, 0.62, 0.04), RGB(1.00, 0.45, 0.16),
            RGB(1.00, 0.62, 0.04), RGB(1.00, 0.86, 0.46), RGB(0.98, 0.34, 0.30),
            RGB(0.96, 0.42, 0.10), RGB(0.94, 0.26, 0.42), RGB(0.78, 0.24, 0.06),
        ],
        glowColor: RGB(1.00, 0.62, 0.04),
        glyphColor: RGB(1, 1, 1),
        rimColor: RGB(1, 1, 1),
        rimOpacity: 0.28
    )

    /// At rest: black glass with green light folding through it, and a green rim.
    private static let rest = OrbPalette(
        stops: [
            RGB(0.02, 0.04, 0.03), RGB(0.03, 0.30, 0.16), RGB(0.01, 0.03, 0.02),
            RGB(0.05, 0.62, 0.32), RGB(0.02, 0.07, 0.05), RGB(0.16, 1.00, 0.52),
            RGB(0.01, 0.03, 0.02), RGB(0.04, 0.42, 0.22), RGB(0.02, 0.05, 0.04),
        ],
        glowColor: RGB(0.10, 0.95, 0.48),
        glyphColor: RGB(0.62, 1.00, 0.78),
        rimColor: RGB(0.20, 1.00, 0.55),
        rimOpacity: 0.7
    )

    /// `Theme.destructive` and its neighbours.
    private static let cancel = OrbPalette(
        stops: [
            RGB(1.00, 0.56, 0.58), RGB(0.88, 0.36, 0.42), RGB(0.74, 0.18, 0.28),
            RGB(0.88, 0.36, 0.42), RGB(1.00, 0.66, 0.66), RGB(0.80, 0.22, 0.34),
            RGB(0.70, 0.16, 0.26), RGB(0.92, 0.30, 0.46), RGB(0.52, 0.10, 0.20),
        ],
        glowColor: RGB(0.88, 0.36, 0.42),
        glyphColor: RGB(1, 1, 1),
        rimColor: RGB(1, 1, 1),
        rimOpacity: 0.28
    )

    /// `Theme.primary` and its neighbours: the send button's near-white, with cool shadows.
    private static let send = OrbPalette(
        stops: [
            RGB(1.00, 1.00, 1.00), RGB(0.93, 0.93, 0.92), RGB(0.78, 0.83, 0.92),
            RGB(0.93, 0.93, 0.92), RGB(1.00, 1.00, 1.00), RGB(0.82, 0.86, 0.94),
            RGB(0.80, 0.84, 0.90), RGB(0.70, 0.76, 0.88), RGB(0.62, 0.68, 0.80),
        ],
        glowColor: RGB(0.93, 0.93, 0.92),
        glyphColor: RGB(0.06, 0.06, 0.06),
        rimColor: RGB(1, 1, 1),
        rimOpacity: 0.28
    )

    /// Waiting for the final text: the oranges, drained.
    private static let calm = OrbPalette(
        stops: [
            RGB(0.62, 0.56, 0.48), RGB(0.52, 0.44, 0.34), RGB(0.44, 0.36, 0.30),
            RGB(0.52, 0.44, 0.34), RGB(0.68, 0.62, 0.54), RGB(0.46, 0.36, 0.34),
            RGB(0.44, 0.36, 0.28), RGB(0.42, 0.32, 0.36), RGB(0.32, 0.26, 0.22),
        ],
        glowColor: RGB(0.62, 0.50, 0.34),
        glyphColor: RGB(1, 1, 1),
        rimColor: RGB(1, 1, 1),
        rimOpacity: 0.28
    )

    static func blend(rest: Double, cancel: Double, send: Double, calm: Double) -> OrbPalette {
        voice.mixed(with: Self.rest, by: rest)
            .mixed(with: Self.calm, by: calm)
            .mixed(with: Self.cancel, by: cancel)
            .mixed(with: Self.send, by: send)
    }

    private func mixed(with other: OrbPalette, by amount: Double) -> OrbPalette {
        guard amount > 0.001 else { return self }
        return OrbPalette(
            stops: zip(stops, other.stops).map { $0.mixed(with: $1, by: amount) },
            glowColor: glowColor.mixed(with: other.glowColor, by: amount),
            glyphColor: glyphColor.mixed(with: other.glyphColor, by: amount),
            rimColor: rimColor.mixed(with: other.rimColor, by: amount),
            rimOpacity: rimOpacity + (other.rimOpacity - rimOpacity) * amount
        )
    }

    /// The flowing fill: a 3×3 mesh whose inner points drift, so the colours fold over each other.
    func mesh(time: Double) -> MeshGradient {
        let drift = Float(0.16)
        let t = Float(time)
        return MeshGradient(
            width: 3,
            height: 3,
            points: [
                [0, 0], [0.5 + drift * sin(t * 0.9), 0], [1, 0],
                [0, 0.5 + drift * cos(t * 0.7)],
                [0.5 + drift * sin(t * 1.1 + 1.3), 0.5 + drift * cos(t * 0.8 + 0.4)],
                [1, 0.5 + drift * sin(t * 0.6 + 2.1)],
                [0, 1], [0.5 + drift * cos(t * 1.0 + 0.9), 1], [1, 1],
            ],
            colors: stops.map(\.color)
        )
    }
}

/// Where the voice key rests: against one edge of the area it may move in, `fraction` of the way
/// along it (top to bottom on the side edges, leading to trailing on the others). Kept as a
/// fraction, so one place holds across layouts and while the keyboard changes the area.
struct VoiceKeyAnchor: Equatable {
    enum Edge: String {
        case leading, trailing, top, bottom
    }

    var edge: Edge
    var fraction: Double

    /// The bottom-trailing corner.
    static let initial = VoiceKeyAnchor(edge: .trailing, fraction: 1)

    /// The key sits in the bottom-trailing corner, where the page's own floating pieces make
    /// room for it.
    var inBottomTrailingCorner: Bool {
        (edge == .trailing || edge == .bottom) && fraction > 0.8
    }

    /// The key's centre in `area`, the rectangle its centre may lie in.
    func point(in area: CGRect) -> CGPoint {
        let along = CGFloat(min(1, max(0, fraction)))
        switch edge {
        case .leading: return CGPoint(x: area.minX, y: area.minY + along * area.height)
        case .trailing: return CGPoint(x: area.maxX, y: area.minY + along * area.height)
        case .top: return CGPoint(x: area.minX + along * area.width, y: area.minY)
        case .bottom: return CGPoint(x: area.minX + along * area.width, y: area.maxY)
        }
    }

    /// The anchor on the edge nearest to `point`.
    static func nearest(to point: CGPoint, in area: CGRect) -> VoiceKeyAnchor {
        let x = min(area.maxX, max(area.minX, point.x))
        let y = min(area.maxY, max(area.minY, point.y))
        let across = area.width > 0 ? Double((x - area.minX) / area.width) : 1
        let down = area.height > 0 ? Double((y - area.minY) / area.height) : 1
        let candidates: [(CGFloat, VoiceKeyAnchor)] = [
            (x - area.minX, VoiceKeyAnchor(edge: .leading, fraction: down)),
            (area.maxX - x, VoiceKeyAnchor(edge: .trailing, fraction: down)),
            (y - area.minY, VoiceKeyAnchor(edge: .top, fraction: across)),
            (area.maxY - y, VoiceKeyAnchor(edge: .bottom, fraction: across)),
        ]
        return candidates.min { $0.0 < $1.0 }?.1 ?? .initial
    }

    // Stored as "edge:fraction".
    init(edge: Edge, fraction: Double) {
        self.edge = edge
        self.fraction = fraction
    }

    init(stored: String) {
        let parts = stored.split(separator: ":")
        if parts.count == 2, let edge = Edge(rawValue: String(parts[0])), let fraction = Double(parts[1]) {
            self.init(edge: edge, fraction: fraction)
        } else {
            self = .initial
        }
    }

    var stored: String { "\(edge.rawValue):\(fraction)" }
}
