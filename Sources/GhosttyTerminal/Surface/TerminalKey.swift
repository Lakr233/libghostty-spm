//
//  TerminalKey.swift
//  libghostty-spm
//

import GhosttyKit

/// A physical key named after the W3C UI Events `KeyboardEvent.code` value,
/// declared in the exact order of `ghostty_input_key_e` after `GHOSTTY_KEY_UNIDENTIFIED`.
///
/// Keys without a macOS virtual keycode (``hasPlatformKeycode`` is false) cannot be
/// pressed programmatically; ``TerminalSurface/sendKey(_:)`` returns false for them.
public enum TerminalKey: Sendable, Hashable, CaseIterable {
    // "Writing System Keys" § 3.1.1
    case backquote, backslash, bracketLeft, bracketRight, comma
    case digit0, digit1, digit2, digit3, digit4, digit5, digit6, digit7, digit8, digit9
    case equal, intlBackslash, intlRo, intlYen
    case a, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p, q, r, s, t, u, v, w, x, y, z
    case minus, period, quote, semicolon, slash

    // "Functional Keys" § 3.1.2
    case altLeft, altRight, backspace, capsLock, contextMenu, controlLeft, controlRight
    case enter, metaLeft, metaRight, shiftLeft, shiftRight, space, tab
    case convert, kanaMode, nonConvert

    // "Control Pad Section" § 3.2
    case delete, end, help, home, insert, pageDown, pageUp

    // "Arrow Pad Section" § 3.3
    case arrowDown, arrowLeft, arrowRight, arrowUp

    // "Numpad Section" § 3.4
    case numLock
    case numpad0, numpad1, numpad2, numpad3, numpad4, numpad5, numpad6, numpad7, numpad8, numpad9
    case numpadAdd, numpadBackspace, numpadClear, numpadClearEntry, numpadComma, numpadDecimal
    case numpadDivide, numpadEnter, numpadEqual
    case numpadMemoryAdd, numpadMemoryClear, numpadMemoryRecall, numpadMemoryStore, numpadMemorySubtract
    case numpadMultiply, numpadParenLeft, numpadParenRight, numpadSubtract, numpadSeparator
    case numpadUp, numpadDown, numpadRight, numpadLeft, numpadBegin, numpadHome, numpadEnd
    case numpadInsert, numpadDelete, numpadPageUp, numpadPageDown

    // "Function Section" § 3.5
    case escape
    case f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11, f12
    case f13, f14, f15, f16, f17, f18, f19, f20, f21, f22, f23, f24, f25
    case fn, fnLock, printScreen, scrollLock, pause

    // "Media Keys" § 3.6
    case browserBack, browserFavorites, browserForward, browserHome, browserRefresh, browserSearch, browserStop
    case eject, launchApp1, launchApp2, launchMail
    case mediaPlayPause, mediaSelect, mediaStop, mediaTrackNext, mediaTrackPrevious
    case power, sleep, audioVolumeDown, audioVolumeMute, audioVolumeUp, wakeUp

    // "Legacy, Non-standard, and Special Keys" § 3.7
    case copy, cut, paste

    // Declaration order mirrors `ghostty_input_key_e` after `GHOSTTY_KEY_UNIDENTIFIED` (0).
    private static let rawValuesByKey: [TerminalKey: UInt32] = Dictionary(
        uniqueKeysWithValues: allCases.enumerated().map { ($1, UInt32($0 + 1)) },
    )

    /// The libghostty key this case names.
    public var ghosttyKey: ghostty_input_key_e {
        ghostty_input_key_e(rawValue: Self.rawValuesByKey[self]!)
    }

    /// The case naming `ghosttyKey`; nil for `GHOSTTY_KEY_UNIDENTIFIED` or unknown values.
    public init?(ghosttyKey: ghostty_input_key_e) {
        guard ghosttyKey.rawValue > 0 else { return nil }
        let index = Int(ghosttyKey.rawValue - 1)
        guard index < Self.allCases.count else { return nil }
        self = Self.allCases[index]
    }

    /// Whether libghostty can resolve this key on Apple platforms via a macOS virtual keycode.
    public var hasPlatformKeycode: Bool {
        TerminalHardwareKeyRouter.appKitKeyCode(for: ghosttyKey) != TerminalHardwareKeyRouter.unidentifiedAppKitKeyCode
    }

    // MARK: - US layout

    /// The unshifted and optional shifted characters this key types on a US (ANSI) layout,
    /// or nil for non-typing and layout-specific international keys.
    public var usLayoutCharacters: (unshifted: Character, shifted: Character?)? {
        Self.usLayoutTable[self]
    }

    private static let usLayoutTable: [TerminalKey: (unshifted: Character, shifted: Character?)] = {
        var table: [TerminalKey: (unshifted: Character, shifted: Character?)] = [
            .backquote: ("`", "~"), .backslash: ("\\", "|"), .bracketLeft: ("[", "{"),
            .bracketRight: ("]", "}"), .comma: (",", "<"), .equal: ("=", "+"),
            .minus: ("-", "_"), .period: (".", ">"), .quote: ("'", "\""),
            .semicolon: (";", ":"), .slash: ("/", "?"), .space: (" ", nil),
            .numpadAdd: ("+", nil), .numpadComma: (",", nil), .numpadDecimal: (".", nil),
            .numpadDivide: ("/", nil), .numpadEqual: ("=", nil), .numpadMultiply: ("*", nil),
            .numpadParenLeft: ("(", nil), .numpadParenRight: (")", nil), .numpadSubtract: ("-", nil),
        ]
        func slice(_ first: TerminalKey, count: Int) -> ArraySlice<TerminalKey> {
            let start = allCases.firstIndex(of: first)!
            return allCases[start ..< start + count]
        }
        for (key, lower) in zip(slice(.a, count: 26), "abcdefghijklmnopqrstuvwxyz") {
            table[key] = (lower, Character(lower.uppercased()))
        }
        for (key, pair) in zip(slice(.digit0, count: 10), zip("0123456789", ")!@#$%^&*(")) {
            table[key] = (pair.0, pair.1)
        }
        for (key, digit) in zip(slice(.numpad0, count: 10), "0123456789") {
            table[key] = (digit, nil)
        }
        return table
    }()

    /// The US-layout key that types `character` and whether it needs Shift,
    /// preferring the main block over the numpad. Nil for characters no US key types.
    public static func usLayoutKey(
        typing character: Character,
    ) -> (key: TerminalKey, shifted: Bool)? {
        usLayoutKeysByCharacter[character]
    }

    private static let usLayoutKeysByCharacter: [Character: (key: TerminalKey, shifted: Bool)] = {
        var result: [Character: (key: TerminalKey, shifted: Bool)] = [:]
        // Declaration order puts the writing-system block ahead of the numpad.
        for key in allCases {
            guard let characters = key.usLayoutCharacters else { continue }
            if result[characters.unshifted] == nil {
                result[characters.unshifted] = (key, false)
            }
            if let shifted = characters.shifted, result[shifted] == nil {
                result[shifted] = (key, true)
            }
        }
        return result
    }()
}
