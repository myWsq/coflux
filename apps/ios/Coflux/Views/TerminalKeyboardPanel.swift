import SwiftUI
import UIKit

/// The tall layout's keyboard as the terminal's input view (research
/// `wiki/plans/20261117-ios-in-app-keyboard-research.md`): the terminal view that is first
/// responder hands this view to the system, which presents it in the keyboard's place — with
/// the keyboard's slide, across the whole width, only inside Coflux — and takes it away when
/// the terminal resigns. The page owns one panel and gives it to every terminal view of the
/// tall layout; its keys always go to the page's active terminal, whichever terminal view is
/// first responder.
///
/// The view is made on first use, so a page outside the tall layout never builds it.
@MainActor
final class TerminalKeyboardPanel {
    private var hosting: UIHostingController<AnyView>?
    private var panel: UIInputView?

    /// The view the terminal views give the system as their `inputView`.
    var inputView: UIInputView {
        if let panel { return panel }
        let hosting = UIHostingController(rootView: AnyView(EmptyView()))
        // The panel sits above the home indicator already: no safe area inside it.
        hosting.safeAreaRegions = []
        hosting.view.backgroundColor = .clear
        hosting.overrideUserInterfaceStyle = .dark
        let panel = UIInputView(
            frame: CGRect(x: 0, y: 0, width: 0, height: FullTerminalKeyboard.height),
            inputViewStyle: .default
        )
        panel.allowsSelfSizing = false
        panel.backgroundColor = UIColor(Theme.background)
        panel.overrideUserInterfaceStyle = .dark
        hosting.view.frame = panel.bounds
        hosting.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        panel.addSubview(hosting.view)
        self.hosting = hosting
        self.panel = panel
        return panel
    }

    /// Shows `keyboard` in the panel (made on first use).
    func show(_ keyboard: FullTerminalKeyboard) {
        _ = inputView
        hosting?.rootView = AnyView(keyboard)
    }

    /// Puts the keyboard away: the terminal view holding first responder (the active one, or one
    /// the pager swiped away from) resigns it. Addressed directly: a nil-targeted action sent
    /// from the keyboard did not reach it.
    static func dismiss() {
        _ = CofluxTerminalView.focused?.resignFirstResponder()
    }
}
