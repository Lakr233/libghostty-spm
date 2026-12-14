//
//  TerminalKeyPress.swift
//  libghostty-spm
//

import GhosttyKit

/// One key pressed with modifiers for programmatic input via the key path
/// (`ghostty_surface_key`), so terminal key encoding applies and input is never
/// paste-framed (unlike ``TerminalSurface/paste(text:)``).
public struct TerminalKeyPress: Sendable, Hashable {
    public var key: TerminalKey
    public var modifiers: TerminalInputModifiers

    public init(_ key: TerminalKey, modifiers: TerminalInputModifiers = []) {
        self.key = key
        self.modifiers = modifiers
    }

    /// The press that types `character` on a US layout, adding Shift when needed.
    /// Nil for characters no US key types.
    public init?(typing character: Character, modifiers: TerminalInputModifiers = []) {
        guard let match = TerminalKey.usLayoutKey(typing: character) else { return nil }
        key = match.key
        self.modifiers = match.shifted ? modifiers.union(.shift) : modifiers
    }

    /// The US-layout text this press types, or nil for non-typing keys and Command chords
    /// (matching hardware paths so iOS does not type Command chords).
    public var text: String? {
        guard !modifiers.contains(.super_), !modifiers.contains(.superRight),
              let characters = key.usLayoutCharacters
        else { return nil }
        if modifiers.contains(.shift) || modifiers.contains(.shiftRight), let shifted = characters.shifted {
            return String(shifted)
        }
        return String(characters.unshifted)
    }

    /// The unshifted US-layout codepoint, or 0 for keys that type nothing.
    public var unshiftedCodepoint: UInt32 {
        key.usLayoutCharacters?.unshifted.unicodeScalars.first?.value ?? 0
    }

    func withKeyEvent<Result>(
        action: ghostty_input_action_e,
        _ body: (ghostty_input_key_s) -> Result,
    ) -> Result {
        var event = ghostty_input_key_s()
        event.action = action
        event.keycode = TerminalHardwareKeyRouter.appKitKeyCode(for: key.ghosttyKey)
        event.mods = modifiers.ghosttyMods
        // Only Shift produces text in the US table; leave Control, Alt, and Command unconsumed.
        event.consumed_mods = modifiers.intersection([.shift, .shiftRight]).ghosttyMods
        event.unshifted_codepoint = unshiftedCodepoint
        event.composing = false

        guard action == GHOSTTY_ACTION_PRESS || action == GHOSTTY_ACTION_REPEAT, let text else {
            return body(event)
        }
        return text.withCString { pointer in
            event.text = pointer
            return body(event)
        }
    }
}

public extension TerminalSurface {
    /// Presses and releases a key on the key path so terminal key encoding applies
    /// and kitty-protocol clients never see a stuck key. Returns false without a surface
    /// or when ``TerminalKey/hasPlatformKeycode`` is false.
    @discardableResult
    func sendKey(_ press: TerminalKeyPress) -> Bool {
        guard press.key.hasPlatformKeycode else {
            TerminalDebugLog.log(.input, "surface key ignored: \(press.key) has no platform keycode")
            return false
        }
        let pressed = press.withKeyEvent(action: GHOSTTY_ACTION_PRESS) { sendKeyEvent($0) }
        _ = press.withKeyEvent(action: GHOSTTY_ACTION_RELEASE) { sendKeyEvent($0) }
        return pressed
    }

    /// ``sendKey(_:)`` for a key and its modifiers.
    @discardableResult
    func sendKey(_ key: TerminalKey, modifiers: TerminalInputModifiers = []) -> Bool {
        sendKey(TerminalKeyPress(key, modifiers: modifiers))
    }
}
