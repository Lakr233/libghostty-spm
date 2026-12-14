import GhosttyKit

enum TerminalHardwareKeyRouter {
    // Every key travels through `ghostty_surface_key` so core owns encoding
    // (DECCKM, kitty protocol, modifier escapes).

    static func ghosttyKey(forUIKitUsage usage: UInt16) -> ghostty_input_key_e {
        uiKitMap[usage] ?? GHOSTTY_KEY_UNIDENTIFIED
    }

    static func ghosttyKey(forAppKitKeyCode keyCode: UInt16) -> ghostty_input_key_e {
        appKitMap[keyCode] ?? GHOSTTY_KEY_UNIDENTIFIED
    }

    /// Out-of-range sentinel for keys with no 8-bit macOS virtual keycode;
    /// `0` would collide with AppKit's `A` key.
    static let unidentifiedAppKitKeyCode: UInt32 = 0x10000

    static func appKitKeyCode(for ghosttyKey: ghostty_input_key_e) -> UInt32 {
        ghosttyKeyToAppKitCode[ghosttyKey.rawValue].map(UInt32.init) ?? unidentifiedAppKitKeyCode
    }

    /// Translates a UIKit USB HID usage to a macOS virtual keycode because
    /// libghostty's keycode table uses macOS keycodes on both macOS and iOS.
    static func appKitKeyCodeForUIKit(usage: UInt16) -> UInt32 {
        if let macKeyCode = uiKitToAppKitKeyCodeOverrides[usage] {
            return UInt32(macKeyCode)
        }
        guard let ghosttyKey = uiKitMap[usage] else { return unidentifiedAppKitKeyCode }
        return appKitKeyCode(for: ghosttyKey)
    }

    private static let ghosttyKeyToAppKitCode: [UInt32: UInt16] = Dictionary(
        uniqueKeysWithValues: appKitMap.map { ($1.rawValue, $0) },
    )

    /// Physical keys whose UIKit and AppKit logical Ghostty enums diverge.
    private static let uiKitToAppKitKeyCodeOverrides: [UInt16: UInt16] = [
        0x53: 0x47, // keyboardNumLock -> kVK_ANSI_KeypadClear
        0x64: 0x0A, // keyboardNonUSBackslash -> kVK_ISO_Section
        0x75: 0x72, // keyboardHelp -> kVK_Help (libghostty resolves as Insert)
    ]

    private static let uiKitMap: [UInt16: ghostty_input_key_e] = {
        let runs: [(UInt16, [ghostty_input_key_e])] = [
            (0x04, [
                GHOSTTY_KEY_A, GHOSTTY_KEY_B, GHOSTTY_KEY_C, GHOSTTY_KEY_D,
                GHOSTTY_KEY_E, GHOSTTY_KEY_F, GHOSTTY_KEY_G, GHOSTTY_KEY_H,
                GHOSTTY_KEY_I, GHOSTTY_KEY_J, GHOSTTY_KEY_K, GHOSTTY_KEY_L,
                GHOSTTY_KEY_M, GHOSTTY_KEY_N, GHOSTTY_KEY_O, GHOSTTY_KEY_P,
                GHOSTTY_KEY_Q, GHOSTTY_KEY_R, GHOSTTY_KEY_S, GHOSTTY_KEY_T,
                GHOSTTY_KEY_U, GHOSTTY_KEY_V, GHOSTTY_KEY_W, GHOSTTY_KEY_X,
                GHOSTTY_KEY_Y, GHOSTTY_KEY_Z,
                GHOSTTY_KEY_DIGIT_1, GHOSTTY_KEY_DIGIT_2, GHOSTTY_KEY_DIGIT_3, GHOSTTY_KEY_DIGIT_4,
                GHOSTTY_KEY_DIGIT_5, GHOSTTY_KEY_DIGIT_6, GHOSTTY_KEY_DIGIT_7, GHOSTTY_KEY_DIGIT_8,
                GHOSTTY_KEY_DIGIT_9, GHOSTTY_KEY_DIGIT_0,
                GHOSTTY_KEY_ENTER, GHOSTTY_KEY_ESCAPE, GHOSTTY_KEY_BACKSPACE, GHOSTTY_KEY_TAB,
                GHOSTTY_KEY_SPACE, GHOSTTY_KEY_MINUS, GHOSTTY_KEY_EQUAL, GHOSTTY_KEY_BRACKET_LEFT,
                GHOSTTY_KEY_BRACKET_RIGHT, GHOSTTY_KEY_BACKSLASH,
            ]),
            (0x33, [
                GHOSTTY_KEY_SEMICOLON, GHOSTTY_KEY_QUOTE, GHOSTTY_KEY_BACKQUOTE, GHOSTTY_KEY_COMMA,
                GHOSTTY_KEY_PERIOD, GHOSTTY_KEY_SLASH, GHOSTTY_KEY_CAPS_LOCK,
                GHOSTTY_KEY_F1, GHOSTTY_KEY_F2, GHOSTTY_KEY_F3, GHOSTTY_KEY_F4,
                GHOSTTY_KEY_F5, GHOSTTY_KEY_F6, GHOSTTY_KEY_F7, GHOSTTY_KEY_F8,
                GHOSTTY_KEY_F9, GHOSTTY_KEY_F10, GHOSTTY_KEY_F11, GHOSTTY_KEY_F12,
                GHOSTTY_KEY_PRINT_SCREEN, GHOSTTY_KEY_SCROLL_LOCK, GHOSTTY_KEY_PAUSE, GHOSTTY_KEY_INSERT,
                GHOSTTY_KEY_HOME, GHOSTTY_KEY_PAGE_UP, GHOSTTY_KEY_DELETE, GHOSTTY_KEY_END,
                GHOSTTY_KEY_PAGE_DOWN, GHOSTTY_KEY_ARROW_RIGHT, GHOSTTY_KEY_ARROW_LEFT, GHOSTTY_KEY_ARROW_DOWN,
                GHOSTTY_KEY_ARROW_UP, GHOSTTY_KEY_NUM_LOCK, GHOSTTY_KEY_NUMPAD_DIVIDE, GHOSTTY_KEY_NUMPAD_MULTIPLY,
                GHOSTTY_KEY_NUMPAD_SUBTRACT, GHOSTTY_KEY_NUMPAD_ADD, GHOSTTY_KEY_NUMPAD_ENTER,
                GHOSTTY_KEY_NUMPAD_1, GHOSTTY_KEY_NUMPAD_2, GHOSTTY_KEY_NUMPAD_3, GHOSTTY_KEY_NUMPAD_4,
                GHOSTTY_KEY_NUMPAD_5, GHOSTTY_KEY_NUMPAD_6, GHOSTTY_KEY_NUMPAD_7, GHOSTTY_KEY_NUMPAD_8,
                GHOSTTY_KEY_NUMPAD_9, GHOSTTY_KEY_NUMPAD_0, GHOSTTY_KEY_NUMPAD_DECIMAL,
                GHOSTTY_KEY_INTL_BACKSLASH, GHOSTTY_KEY_CONTEXT_MENU,
            ]),
            (0x67, [
                GHOSTTY_KEY_NUMPAD_EQUAL,
                GHOSTTY_KEY_F13, GHOSTTY_KEY_F14, GHOSTTY_KEY_F15, GHOSTTY_KEY_F16,
                GHOSTTY_KEY_F17, GHOSTTY_KEY_F18, GHOSTTY_KEY_F19, GHOSTTY_KEY_F20,
                GHOSTTY_KEY_F21, GHOSTTY_KEY_F22, GHOSTTY_KEY_F23, GHOSTTY_KEY_F24,
            ]),
            (0x75, [GHOSTTY_KEY_HELP]),
            (0x7B, [GHOSTTY_KEY_CUT, GHOSTTY_KEY_COPY, GHOSTTY_KEY_PASTE]),
            (0x7F, [GHOSTTY_KEY_AUDIO_VOLUME_MUTE, GHOSTTY_KEY_AUDIO_VOLUME_UP, GHOSTTY_KEY_AUDIO_VOLUME_DOWN]),
            (0xE0, [
                GHOSTTY_KEY_CONTROL_LEFT, GHOSTTY_KEY_SHIFT_LEFT, GHOSTTY_KEY_ALT_LEFT, GHOSTTY_KEY_META_LEFT,
                GHOSTTY_KEY_CONTROL_RIGHT, GHOSTTY_KEY_SHIFT_RIGHT, GHOSTTY_KEY_ALT_RIGHT, GHOSTTY_KEY_META_RIGHT,
            ]),
        ]
        var map: [UInt16: ghostty_input_key_e] = [:]
        for (start, keys) in runs {
            for (offset, key) in keys.enumerated() {
                map[start + UInt16(offset)] = key
            }
        }
        return map
    }()

    /// Matches the mac column of libghostty's `src/input/keycodes.zig` (`code_to_key`);
    /// omitting unmapped rows keeps `hasPlatformKeycode` truthful.
    private static let appKitMap: [UInt16: ghostty_input_key_e] = [
        0x00: GHOSTTY_KEY_A, 0x01: GHOSTTY_KEY_S, 0x02: GHOSTTY_KEY_D,
        0x03: GHOSTTY_KEY_F, 0x04: GHOSTTY_KEY_H, 0x05: GHOSTTY_KEY_G,
        0x06: GHOSTTY_KEY_Z, 0x07: GHOSTTY_KEY_X, 0x08: GHOSTTY_KEY_C,
        0x09: GHOSTTY_KEY_V, 0x0B: GHOSTTY_KEY_B, 0x0C: GHOSTTY_KEY_Q,
        0x0D: GHOSTTY_KEY_W, 0x0E: GHOSTTY_KEY_E, 0x0F: GHOSTTY_KEY_R,
        0x10: GHOSTTY_KEY_Y, 0x11: GHOSTTY_KEY_T, 0x12: GHOSTTY_KEY_DIGIT_1,
        0x13: GHOSTTY_KEY_DIGIT_2, 0x14: GHOSTTY_KEY_DIGIT_3, 0x15: GHOSTTY_KEY_DIGIT_4,
        0x16: GHOSTTY_KEY_DIGIT_6, 0x17: GHOSTTY_KEY_DIGIT_5, 0x18: GHOSTTY_KEY_EQUAL,
        0x19: GHOSTTY_KEY_DIGIT_9, 0x1A: GHOSTTY_KEY_DIGIT_7, 0x1B: GHOSTTY_KEY_MINUS,
        0x1C: GHOSTTY_KEY_DIGIT_8, 0x1D: GHOSTTY_KEY_DIGIT_0, 0x1E: GHOSTTY_KEY_BRACKET_RIGHT,
        0x1F: GHOSTTY_KEY_O, 0x20: GHOSTTY_KEY_U, 0x21: GHOSTTY_KEY_BRACKET_LEFT,
        0x22: GHOSTTY_KEY_I, 0x23: GHOSTTY_KEY_P, 0x24: GHOSTTY_KEY_ENTER,
        0x25: GHOSTTY_KEY_L, 0x26: GHOSTTY_KEY_J, 0x27: GHOSTTY_KEY_QUOTE,
        0x28: GHOSTTY_KEY_K, 0x29: GHOSTTY_KEY_SEMICOLON, 0x2A: GHOSTTY_KEY_BACKSLASH,
        0x2B: GHOSTTY_KEY_COMMA, 0x2C: GHOSTTY_KEY_SLASH, 0x2D: GHOSTTY_KEY_N,
        0x2E: GHOSTTY_KEY_M, 0x2F: GHOSTTY_KEY_PERIOD, 0x30: GHOSTTY_KEY_TAB,
        0x31: GHOSTTY_KEY_SPACE, 0x32: GHOSTTY_KEY_BACKQUOTE, 0x33: GHOSTTY_KEY_BACKSPACE,
        0x35: GHOSTTY_KEY_ESCAPE, 0x36: GHOSTTY_KEY_META_RIGHT, 0x37: GHOSTTY_KEY_META_LEFT,
        0x38: GHOSTTY_KEY_SHIFT_LEFT, 0x39: GHOSTTY_KEY_CAPS_LOCK, 0x3A: GHOSTTY_KEY_ALT_LEFT,
        0x3B: GHOSTTY_KEY_CONTROL_LEFT, 0x3C: GHOSTTY_KEY_SHIFT_RIGHT, 0x3D: GHOSTTY_KEY_ALT_RIGHT,
        0x3E: GHOSTTY_KEY_CONTROL_RIGHT, 0x40: GHOSTTY_KEY_F17, 0x41: GHOSTTY_KEY_NUMPAD_DECIMAL,
        0x43: GHOSTTY_KEY_NUMPAD_MULTIPLY, 0x45: GHOSTTY_KEY_NUMPAD_ADD, 0x47: GHOSTTY_KEY_NUM_LOCK,
        0x48: GHOSTTY_KEY_AUDIO_VOLUME_UP, 0x49: GHOSTTY_KEY_AUDIO_VOLUME_DOWN,
        0x4A: GHOSTTY_KEY_AUDIO_VOLUME_MUTE, 0x4B: GHOSTTY_KEY_NUMPAD_DIVIDE,
        0x4C: GHOSTTY_KEY_NUMPAD_ENTER, 0x4E: GHOSTTY_KEY_NUMPAD_SUBTRACT,
        0x4F: GHOSTTY_KEY_F18, 0x50: GHOSTTY_KEY_F19, 0x51: GHOSTTY_KEY_NUMPAD_EQUAL,
        0x52: GHOSTTY_KEY_NUMPAD_0, 0x53: GHOSTTY_KEY_NUMPAD_1, 0x54: GHOSTTY_KEY_NUMPAD_2,
        0x55: GHOSTTY_KEY_NUMPAD_3, 0x56: GHOSTTY_KEY_NUMPAD_4, 0x57: GHOSTTY_KEY_NUMPAD_5,
        0x58: GHOSTTY_KEY_NUMPAD_6, 0x59: GHOSTTY_KEY_NUMPAD_7, 0x5A: GHOSTTY_KEY_F20,
        0x5B: GHOSTTY_KEY_NUMPAD_8, 0x5C: GHOSTTY_KEY_NUMPAD_9, 0x60: GHOSTTY_KEY_F5,
        0x61: GHOSTTY_KEY_F6, 0x62: GHOSTTY_KEY_F7, 0x63: GHOSTTY_KEY_F3,
        0x64: GHOSTTY_KEY_F8, 0x65: GHOSTTY_KEY_F9, 0x67: GHOSTTY_KEY_F11,
        0x69: GHOSTTY_KEY_F13, 0x6A: GHOSTTY_KEY_F16, 0x6B: GHOSTTY_KEY_F14,
        0x6D: GHOSTTY_KEY_F10, 0x6E: GHOSTTY_KEY_CONTEXT_MENU, 0x6F: GHOSTTY_KEY_F12,
        0x71: GHOSTTY_KEY_F15, 0x72: GHOSTTY_KEY_INSERT, 0x73: GHOSTTY_KEY_HOME,
        0x74: GHOSTTY_KEY_PAGE_UP, 0x75: GHOSTTY_KEY_DELETE, 0x76: GHOSTTY_KEY_F4,
        0x77: GHOSTTY_KEY_END, 0x78: GHOSTTY_KEY_F2, 0x79: GHOSTTY_KEY_PAGE_DOWN,
        0x7A: GHOSTTY_KEY_F1, 0x7B: GHOSTTY_KEY_ARROW_LEFT, 0x7C: GHOSTTY_KEY_ARROW_RIGHT,
        0x7D: GHOSTTY_KEY_ARROW_DOWN, 0x7E: GHOSTTY_KEY_ARROW_UP,
    ]
}
