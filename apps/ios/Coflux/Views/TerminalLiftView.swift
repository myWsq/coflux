import SwiftTerm
import UIKit

/// How the tall layout's keyboard lies over the terminal: the height of the terminal's bottom
/// it covers once it has settled, and the slide that takes it there. The page reads it from the
/// keyboard's notification (`WorkspaceDetailView.keyboardChanged`) and gives it to every terminal
/// view it shows; each one moves on it by itself (`TerminalLiftView`).
struct TerminalKeyboardCover: Equatable {
    var height: CGFloat
    /// The keyboard's own animation, as its notification reports it: the terminal moves on the
    /// same clock and curve.
    var duration: TimeInterval
    var curve: UInt

    static let none = TerminalKeyboardCover(height: 0, duration: 0, curve: 0)
}

/// Holds a terminal view and lifts it clear of the tall layout's keyboard, without ever changing
/// its size.
///
/// The terminal is this view's only subview. It always has this view's size and sits `lift`
/// points above it; this view clips what goes off its top. SwiftUI lays out this view alone, and
/// nothing SwiftUI sees moves for the keyboard. That is the point: the lift used to be a SwiftUI
/// `.offset` on the pager, and the pager's own `.ignoresSafeArea(.keyboard)` stretched the moved
/// pager back down to the page's bottom — the terminal grew by exactly the offset (52 → 70 rows
/// on the Duo, 2026-11-30), the PTY was resized, the new last rows lay behind the keyboard, and
/// the offset, computed from a height that depended on it, never came to rest.
///
/// The lift is the smallest that brings the lowest written row (or the cursor's row, if lower)
/// onto the keyboard's top edge, and never more than the keyboard covers. Rows come from
/// SwiftTerm's grid, so it only takes whole-row values.
/// - A keyboard move decides it afresh and animates it with the keyboard.
/// - Content that reaches lower raises it at once, a row at a time, as a scroll would.
/// - Content that got shorter lowers it only after it has stayed shorter for `settleDelay`: a
///   program that redraws by erasing and rewriting (Claude, on every spinner tick) shows a
///   half-empty screen between two chunks of output, and that must not move anything.
/// - While the terminal is scrolled back into its history it stays where it is.
final class TerminalLiftView: UIView {
    let terminal: CofluxTerminalView

    private var cover = TerminalKeyboardCover.none
    /// How far the terminal sits above its resting place.
    private var lift: CGFloat = 0
    /// When the keyboard last moved (`CACurrentMediaTime`).
    private var coverChangedAt: CFTimeInterval = 0
    private var lookScheduled = false
    /// The wait before the terminal comes down to content that got shorter; nil while the
    /// content needs the current lift or more.
    private var drop: Task<Void, Never>?
    /// The highest lift the content needed during that wait: where the terminal comes down to.
    private var dropFloor: CGFloat = 0

    /// How long the content must stay shorter before the terminal comes down to it.
    private static let settleDelay: Duration = .milliseconds(500)
    /// How long after a keyboard move a correction still eases in instead of jumping: the
    /// keyboard may still be sliding.
    private static let slideWindow: CFTimeInterval = 0.5

    init(terminal: CofluxTerminalView) {
        self.terminal = terminal
        super.init(frame: .zero)
        clipsToBounds = true
        addSubview(terminal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        placeTerminal()
    }

    /// The terminal keeps this view's size wherever it is lifted to.
    private func placeTerminal() {
        let frame = CGRect(x: 0, y: -lift, width: bounds.width, height: bounds.height)
        if terminal.frame != frame { terminal.frame = frame }
    }

    // MARK: - Inputs

    /// The keyboard moved (or went): the lift is decided afresh from what the terminal shows now,
    /// and gets there with the keyboard.
    func setCover(_ new: TerminalKeyboardCover) {
        guard new.height != cover.height else { return }
        cover = new
        coverChangedAt = CACurrentMediaTime()
        cancelDrop()
        setLift(new.height > 0 ? (look()?.lift ?? 0) : 0, .keyboard(new))
    }

    /// The terminal's content moved (output, a scroll, a resize). A burst is looked at once,
    /// after the run-loop turn that fed it — and outside SwiftTerm's lock, which the look takes.
    /// Nothing is looked at while the keyboard is away.
    func contentChanged() {
        guard cover.height > 0, !lookScheduled else { return }
        lookScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lookScheduled = false
            self.follow()
        }
    }

    // MARK: - Following the content

    private func follow() {
        guard cover.height > 0, let look = look() else { return }
        guard look.live else {
            // Scrolled back: the rows on display say nothing about where the input line is.
            cancelDrop()
            return
        }
        if look.lift >= lift {
            cancelDrop()
            let sliding = CACurrentMediaTime() - coverChangedAt < Self.slideWindow
            setLift(look.lift, sliding ? .ease : .jump)
        } else if drop == nil {
            dropFloor = look.lift
            drop = Task { [weak self] in
                try? await Task.sleep(for: Self.settleDelay)
                guard !Task.isCancelled else { return }
                self?.settle()
            }
        } else {
            dropFloor = max(dropFloor, look.lift)
        }
    }

    /// The content stayed shorter for the whole wait: come down, once, to the most it needed.
    private func settle() {
        drop = nil
        guard cover.height > 0, let look = look(), look.live else { return }
        let target = max(dropFloor, look.lift)
        setLift(target, target < lift ? .ease : .jump)
    }

    private func cancelDrop() {
        drop?.cancel()
        drop = nil
    }

    private struct Look {
        /// The lift the rows on display need.
        var lift: CGFloat
        /// The terminal shows its live screen, not its history.
        var live: Bool
    }

    /// What the terminal shows now. Nil before the terminal has a screen or this view a size.
    private func look() -> Look? {
        let covered = min(cover.height, bounds.height)
        let rowCount = terminal.terminalDimensions.rows
        guard covered > 0, rowCount > 0,
              let snapshot = terminal.terminalContentSnapshot(region: .viewport),
              !snapshot.rows.isEmpty else { return nil }
        // SwiftTerm's own grid: every row is this high, and the rows start at the view's top.
        let rowHeight = terminal.getOptimalFrameSize().height / CGFloat(rowCount)
        guard rowHeight > 0 else { return nil }
        // The lowest displayed row with anything visible on it; spaces and unwritten cells do
        // not count.
        var lowest = snapshot.rows.lastIndex { row in
            row.cells.contains { cell in cell.text.contains { !$0.isWhitespace && $0 != "\u{0}" } }
        } ?? -1
        let cursor = snapshot.cursorRow - snapshot.capturedRange.lowerBound
        if snapshot.rows.indices.contains(cursor) { lowest = max(lowest, cursor) }
        let visible = bounds.height - covered
        let needed = CGFloat(lowest + 1) * rowHeight - visible
        #if DEBUG
        probeLowest = lowest
        probeCursor = cursor
        probeRowHeight = rowHeight
        #endif
        return Look(
            lift: min(covered, max(0, needed)),
            live: snapshot.capturedRange.lowerBound >= snapshot.liveTopRow
        )
    }

    // MARK: - Moving

    private enum Move {
        /// With the keyboard, on its duration and curve.
        case keyboard(TerminalKeyboardCover)
        /// A short ease of its own.
        case ease
        /// At once, as a scroll.
        case jump
    }

    private func setLift(_ new: CGFloat, _ move: Move) {
        guard new != lift else { return }
        lift = new
        let options: UIView.AnimationOptions = [.beginFromCurrentState, .allowUserInteraction]
        switch move {
        case .keyboard(let cover) where cover.duration > 0:
            // The notification's curve is not one of the public ones; it travels as raw bits.
            let curve = UIView.AnimationOptions(rawValue: cover.curve << 16)
            UIView.animate(withDuration: cover.duration, delay: 0, options: options.union(curve)) {
                self.placeTerminal()
            }
        case .ease:
            UIView.animate(withDuration: 0.25, delay: 0, options: options.union(.curveEaseOut)) {
                self.placeTerminal()
            }
        case .keyboard, .jump:
            UIView.performWithoutAnimation { placeTerminal() }
        }
        #if DEBUG
        probe("lift")
        #endif
    }

    // MARK: - Probe

    #if DEBUG
    // TEMPORARY PROBE (2026-11-30, plan 20261130-ios-tall-keyboard-ride, Revision 1): remove after
    // the Duo walkthrough. One line per lift change and per terminal resize, never per output.
    // Read it with `devicectl device process launch --console … | grep KBLIFT`. With the keyboard
    // up, `terminal` must keep its size and `rows` its count, and `view`'s bottom edge minus
    // `cover` must be the keyboard's top edge on screen.
    private var probeLowest = -1
    private var probeCursor = -1
    private var probeRowHeight: CGFloat = 0

    func probe(_ event: String) {
        let dims = terminal.terminalDimensions
        print(
            "KBLIFT \(event) cover=\(cover.height) lift=\(lift) view=\(convert(bounds, to: nil))"
                + " terminal=\(terminal.frame) rows=\(dims.rows) cols=\(dims.cols)"
                + " rowHeight=\(probeRowHeight) lowest=\(probeLowest) cursor=\(probeCursor)"
                + " inset=\(terminal.adjustedContentInset) offset=\(terminal.contentOffset.y)"
                + " content=\(terminal.contentSize.height)"
        )
    }
    #endif
}
