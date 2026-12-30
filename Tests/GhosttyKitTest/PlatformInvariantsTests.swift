#if canImport(UIKit)
    import CoreGraphics
    import GhosttyTerminal
    import UIKit

    /// Compile-time enforcement that `UITerminalView`'s documented subclass hooks
    /// stay `open` in the class body and that a subclass may conform to
    /// `UIScrollViewDelegate` without colliding with `UITerminalView`.
    private final class UITerminalViewSubclassProbe: UITerminalView, UIScrollViewDelegate {
        override func toggleSoftwareKeyboard() {}
        override func openWebLinkFromTap(at point: CGPoint) -> Bool {
            super.openWebLinkFromTap(at: point)
        }

        override func touchMenuItems(for context: TerminalTouchMenuContext) -> [UIMenuElement] {
            super.touchMenuItems(for: context)
        }

        override func touchSelectionMenuItems(for context: TerminalTouchSelectionMenuContext) -> [UIMenuElement] {
            super.touchSelectionMenuItems(for: context)
        }

        override func touchSelectionLoupeCaretRect(forEndpointCell cellRect: CGRect, isStart: Bool) -> CGRect {
            super.touchSelectionLoupeCaretRect(forEndpointCell: cellRect, isStart: isStart)
        }

        func scrollViewDidScroll(_: UIScrollView) {}
    }
#endif
