import GhosttyKit

enum TerminalPointerPolicy {
    /// Matches `ghostty.h` FOUR=4...ELEVEN=11 and UIKit's one-based `UIEvent.ButtonMask.button(n)`.
    static let extraButtonRange = 4 ... 11

    static func ghosttyButton(
        secondary: Bool,
        middle: Bool,
        extraButtonNumber: Int? = nil,
    ) -> ghostty_input_mouse_button_e {
        if secondary { return GHOSTTY_MOUSE_RIGHT }
        if middle { return GHOSTTY_MOUSE_MIDDLE }
        if let extra = extraButtonNumber, extraButtonRange.contains(extra) {
            return ghostty_input_mouse_button_e(rawValue: UInt32(extra))
        }
        return GHOSTTY_MOUSE_LEFT
    }

    static func shouldPresentHostSecondaryMenu(mouseCaptured: Bool) -> Bool {
        !mouseCaptured
    }
}

/// Tracks at most one Ghostty-visible mouse button so cancels never leave a stuck press.
struct TerminalPointerButtonSession: Equatable {
    private(set) var reported: ghostty_input_mouse_button_e?

    mutating func press(_ button: ghostty_input_mouse_button_e) -> ghostty_input_mouse_button_e? {
        guard reported == nil else { return nil }
        reported = button
        return button
    }

    mutating func finish() -> ghostty_input_mouse_button_e? {
        guard let button = reported else { return nil }
        reported = nil
        return button
    }

    mutating func cancel() -> ghostty_input_mouse_button_e? {
        finish()
    }
}
