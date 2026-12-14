import Foundation

enum TerminalInputText {
    /// Mirrors Ghostty's `ghosttyCharacters`: strips UIKit named function keys and AppKit PUA scalars.
    static func filteredFunctionKeyText(_ text: String?) -> String? {
        guard let text, !isUIKitNamedFunctionKey(text) else { return nil }
        if text.count == 1, let scalar = text.unicodeScalars.first, isPrivateUseFunctionKey(scalar) {
            return nil
        }
        return text
    }

    /// Drops empty text or C0/DEL control scalars (Return, Tab, Escape, Backspace) so the
    /// kitty encoder keeps modifiers like Shift+Enter instead of stripping consumed mods.
    static func keyEventText(_ text: String?) -> String? {
        guard let text, let scalar = text.unicodeScalars.first,
              scalar.value >= 0x20, scalar.value != 0x7F else { return nil }
        return text
    }

    static func lineCount(in text: String) -> Int {
        text.reduce(0) { $0 + ($1 == "\n" ? 1 : 0) }
    }

    static func isPrivateUseFunctionKey(_ scalar: UnicodeScalar) -> Bool {
        (0xF700 ... 0xF8FF).contains(scalar.value)
    }

    static func isUIKitNamedFunctionKey(_ text: String) -> Bool {
        text.hasPrefix("UIKeyInput")
    }
}

enum TerminalSoftwareKeyCommitRoute: Sendable, Equatable {
    case suppressHardwareDuplicate
    case semanticEnter
    case text
}

enum TerminalSoftwareKeyCommitRouter {
    static func route(
        text: String,
        hasMarkedText: Bool,
        hardwareKeyHandled: Bool,
    ) -> TerminalSoftwareKeyCommitRoute {
        if hardwareKeyHandled { return .suppressHardwareDuplicate }
        if !hasMarkedText, text == "\n" || text == "\r" { return .semanticEnter }
        return .text
    }
}

/// Hardware-key deferral rules for CJK composition input modes.
enum TerminalIMEComposition {
    static func languageUsesComposition(_ primaryLanguage: String?) -> Bool {
        guard let language = primaryLanguage?.lowercased() else { return false }
        return language.hasPrefix("zh") || language.hasPrefix("ja") || language.hasPrefix("ko")
    }

    /// Defers all keys while marked text is active, or printable keys before composition starts
    /// so control/function keys still reach the terminal.
    static func shouldDeferKey(
        characters: String?,
        hasMarkedText: Bool,
        inputModeUsesComposition: Bool,
    ) -> Bool {
        if hasMarkedText { return true }
        guard inputModeUsesComposition,
              let text = TerminalInputText.filteredFunctionKeyText(characters),
              !text.isEmpty else { return false }
        return !text.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
    }
}

/// Software key-repeat policy for held hardware keys: UIKit fires `pressesBegan` once,
/// and Catalyst only repeats text-producing keys (spending arrow/function repeats on UITextInput).
enum TerminalKeyRepeat {
    static let initialDelay: TimeInterval = 0.4
    static let interval: TimeInterval = 0.05

    static func isModifier(usage: UInt16) -> Bool {
        usage == 0x39 || (0xE0 ... 0xE7).contains(usage)
    }

    static func repeats(
        usage: UInt16,
        isCommandModified: Bool,
        isKeyCommand: Bool,
        isRepeatedBySystem: Bool,
    ) -> Bool {
        !isModifier(usage: usage) && !isCommandModified && !isKeyCommand && !isRepeatedBySystem
    }

    static func typesText(charactersIgnoringModifiers: String?) -> Bool {
        TerminalInputText.filteredFunctionKeyText(charactersIgnoringModifiers)?.isEmpty == false
    }

    static func timing(
        systemDelay: TimeInterval?,
        systemInterval: TimeInterval?,
    ) -> (initialDelay: TimeInterval, interval: TimeInterval) {
        guard let systemDelay, let systemInterval,
              systemDelay.isFinite, systemDelay > 0,
              systemInterval.isFinite, systemInterval > 0
        else { return (initialDelay, interval) }
        return (systemDelay, systemInterval)
    }
}
