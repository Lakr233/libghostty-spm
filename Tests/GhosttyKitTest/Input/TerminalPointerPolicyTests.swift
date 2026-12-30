import GhosttyKit
@testable import GhosttyTerminal
import Testing

struct TerminalPointerPolicyTests {
    /// UIKit reports the release of a modifier with its own flag still set.
    @Test(arguments: [
        (0xE0, TerminalInputModifiers.ctrl), (0xE4, .ctrl), (0xE1, .shift), (0xE5, .shift),
        (0xE2, .alt), (0xE6, .alt), (0xE3, .super_), (0xE7, .super_),
    ] as [(UInt16, TerminalInputModifiers)])
    func `a released modifier is no longer held`(usage: UInt16, own: TerminalInputModifiers) {
        let all: TerminalInputModifiers = [.ctrl, .shift, .alt, .super_, .caps]
        #expect(TerminalPointerPolicy.heldModifiers(own, afterKey: usage, isRelease: false) == own)
        #expect(TerminalPointerPolicy.heldModifiers(own, afterKey: usage, isRelease: true) == [])
        #expect(TerminalPointerPolicy.heldModifiers(all, afterKey: usage, isRelease: true) == all.subtracting(own))
    }

    @Test
    func `other keys and Caps Lock leave the held modifiers alone`() {
        // Cmd+- : the minus goes up while Command is still down.
        #expect(TerminalPointerPolicy.heldModifiers(.super_, afterKey: 0x2D, isRelease: true) == .super_)
        // Caps Lock's flag says that it is locked, whatever its key does.
        #expect(TerminalPointerPolicy.heldModifiers(.caps, afterKey: 0x39, isRelease: false) == .caps)
        #expect(TerminalPointerPolicy.heldModifiers(.caps, afterKey: 0x39, isRelease: true) == .caps)
    }

    @Test
    func `maps secondary middle extra and primary`() {
        #expect(GHOSTTY_MOUSE_LEFT.rawValue == 1)
        #expect(GHOSTTY_MOUSE_RIGHT.rawValue == 2)
        #expect(GHOSTTY_MOUSE_MIDDLE.rawValue == 3)
        #expect(GHOSTTY_MOUSE_FOUR.rawValue == 4)
        #expect(GHOSTTY_MOUSE_ELEVEN.rawValue == 11)

        #expect(
            TerminalPointerPolicy.ghosttyButton(secondary: true, middle: false)
                == GHOSTTY_MOUSE_RIGHT,
        )
        #expect(
            TerminalPointerPolicy.ghosttyButton(secondary: false, middle: true)
                == GHOSTTY_MOUSE_MIDDLE,
        )
        #expect(
            TerminalPointerPolicy.ghosttyButton(
                secondary: false,
                middle: false,
                extraButtonNumber: 4,
            ) == GHOSTTY_MOUSE_FOUR,
        )
        #expect(
            TerminalPointerPolicy.ghosttyButton(
                secondary: false,
                middle: false,
                extraButtonNumber: 11,
            ) == GHOSTTY_MOUSE_ELEVEN,
        )
        #expect(
            TerminalPointerPolicy.ghosttyButton(secondary: false, middle: false)
                == GHOSTTY_MOUSE_LEFT,
        )
        #expect(
            TerminalPointerPolicy.ghosttyButton(
                secondary: false,
                middle: false,
                extraButtonNumber: 3,
            ) == GHOSTTY_MOUSE_LEFT,
        )
        #expect(
            TerminalPointerPolicy.ghosttyButton(
                secondary: true,
                middle: true,
                extraButtonNumber: 4,
            ) == GHOSTTY_MOUSE_RIGHT,
        )
    }

    @Test(arguments: [
        (0, GHOSTTY_MOUSE_LEFT), (1, GHOSTTY_MOUSE_RIGHT), (2, GHOSTTY_MOUSE_MIDDLE),
        (3, GHOSTTY_MOUSE_EIGHT), (4, GHOSTTY_MOUSE_NINE), (5, GHOSTTY_MOUSE_SIX),
        (6, GHOSTTY_MOUSE_SEVEN), (7, GHOSTTY_MOUSE_FOUR), (8, GHOSTTY_MOUSE_FIVE),
        (9, GHOSTTY_MOUSE_TEN), (10, GHOSTTY_MOUSE_ELEVEN),
        (-1, GHOSTTY_MOUSE_UNKNOWN), (11, GHOSTTY_MOUSE_UNKNOWN),
    ] as [(Int, ghostty_input_mouse_button_e)])
    func `AppKit button numbers map as in Ghostty's macOS app`(number: Int, button: ghostty_input_mouse_button_e) {
        #expect(TerminalPointerPolicy.ghosttyButton(appKitButtonNumber: number) == button)
    }

    @Test
    func `host secondary menu is blocked while the mouse is captured`() {
        #expect(
            TerminalPointerPolicy.shouldPresentHostSecondaryMenu(mouseCaptured: false),
        )
        #expect(
            !TerminalPointerPolicy.shouldPresentHostSecondaryMenu(mouseCaptured: true),
        )
    }

    @Test
    func `press and cancel pair once`() {
        var session = TerminalPointerButtonSession()
        #expect(session.press(GHOSTTY_MOUSE_LEFT) == GHOSTTY_MOUSE_LEFT)
        #expect(session.reported == GHOSTTY_MOUSE_LEFT)
        #expect(session.cancel() == GHOSTTY_MOUSE_LEFT)
        #expect(session.reported == nil)
        #expect(session.cancel() == nil)
    }

    @Test
    func `a second press is ignored until finish`() {
        var session = TerminalPointerButtonSession()
        #expect(session.press(GHOSTTY_MOUSE_LEFT) == GHOSTTY_MOUSE_LEFT)
        #expect(session.press(GHOSTTY_MOUSE_RIGHT) == nil)
        #expect(session.reported == GHOSTTY_MOUSE_LEFT)
        #expect(session.finish() == GHOSTTY_MOUSE_LEFT)
        #expect(session.finish() == nil)
        #expect(session.press(GHOSTTY_MOUSE_RIGHT) == GHOSTTY_MOUSE_RIGHT)
    }
}
