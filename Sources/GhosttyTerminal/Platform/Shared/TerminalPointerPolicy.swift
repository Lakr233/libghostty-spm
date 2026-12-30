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

    /// `NSEvent.buttonNumber`, mapped as Ghostty's own macOS app does.
    static func ghosttyButton(appKitButtonNumber number: Int) -> ghostty_input_mouse_button_e {
        switch number {
        case 0: GHOSTTY_MOUSE_LEFT
        case 1: GHOSTTY_MOUSE_RIGHT
        case 2: GHOSTTY_MOUSE_MIDDLE
        case 3: GHOSTTY_MOUSE_EIGHT
        case 4: GHOSTTY_MOUSE_NINE
        case 5: GHOSTTY_MOUSE_SIX
        case 6: GHOSTTY_MOUSE_SEVEN
        case 7: GHOSTTY_MOUSE_FOUR
        case 8: GHOSTTY_MOUSE_FIVE
        case 9: GHOSTTY_MOUSE_TEN
        case 10: GHOSTTY_MOUSE_ELEVEN
        default: GHOSTTY_MOUSE_UNKNOWN
        }
    }

    /// The modifiers a tap or a click takes as held after a hardware key
    /// (HID usage). UIKit's event for a modifier's release still carries that
    /// modifier's flag. Caps Lock's flag is the lock, not the key, and stays.
    /// Left and right are not told apart: with both down, letting go of one
    /// drops the modifier until the next key.
    static func heldModifiers(
        _ flags: TerminalInputModifiers,
        afterKey usage: UInt16,
        isRelease: Bool,
    ) -> TerminalInputModifiers {
        guard isRelease else { return flags }
        return switch usage {
        case 0xE0, 0xE4: flags.subtracting(.ctrl)
        case 0xE1, 0xE5: flags.subtracting(.shift)
        case 0xE2, 0xE6: flags.subtracting(.alt)
        case 0xE3, 0xE7: flags.subtracting(.super_)
        default: flags
        }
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
