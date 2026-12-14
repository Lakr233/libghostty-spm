//
//  TerminalKeyEventHandler@AppKit.swift
//  libghostty-spm
//
//  Created by Lakr233 on 2026/3/16.
//

#if !canImport(UIKit) && canImport(AppKit)
    import AppKit
    import Carbon.HIToolbox
    import Foundation
    import GhosttyKit

    @MainActor
    final class TerminalKeyEventHandler {
        private weak var view: AppTerminalView?
        var didInterpretCommand = false

        init(view: AppTerminalView) {
            self.view = view
        }

        /// Commands from `interpretKeyEvents` still carry event text except with Command held.
        nonisolated static func interpretedCommandKeepsText(modifierFlags: NSEvent.ModifierFlags) -> Bool {
            !modifierFlags.contains(.command)
        }

        private static var currentKeyboardLayoutID: String? {
            guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
                  let raw = TISGetInputSourceProperty(source, kTISPropertyInputSourceID)
            else { return nil }
            return unsafeBitCast(raw, to: CFString.self) as String
        }

        private static func isQuotedKeystroke(_ event: NSEvent) -> Bool {
            let binding = UserDefaults.standard.string(forKey: "NSQuotedKeystrokeBinding") ?? "^q"
            return keyBinding(binding, matches: event.charactersIgnoringModifiers, modifierFlags: event.modifierFlags)
        }

        /// Matches Cocoa key-binding syntax (`^`, `~`, `$`, `@`, plus one character; uppercase implies Shift).
        nonisolated static func keyBinding(
            _ binding: String,
            matches characters: String?,
            modifierFlags: NSEvent.ModifierFlags,
        ) -> Bool {
            let prefixes: [Character: NSEvent.ModifierFlags] = [
                "^": .control, "~": .option, "$": .shift, "@": .command,
            ]
            var required: NSEvent.ModifierFlags = []
            var rest = Substring(binding)
            while rest.count > 1, let first = rest.first, let flag = prefixes[first] {
                required.insert(flag)
                rest.removeFirst()
            }
            guard rest.count == 1, let key = rest.first,
                  let characters, characters.count == 1, let typed = characters.first
            else { return false }
            if key.isUppercase {
                required.insert(.shift)
            }
            let held = modifierFlags.intersection([.control, .option, .shift, .command])
            return held == required && typed.lowercased() == key.lowercased()
        }

        func handleKeyDown(with event: NSEvent) {
            guard let view, let surface = view.surface else { return }

            let action: ghostty_input_action_e = event.isARepeat
                ? GHOSTTY_ACTION_REPEAT : GHOSTTY_ACTION_PRESS
            let translationEvent = translatedEvent(for: event, on: surface)
            let markedTextBefore = view.markedTextState.hasMarkedText
            didInterpretCommand = false

            // Bypass `interpretKeyEvents` for Cocoa's quoted-keystroke binding (default Ctrl+Q)
            // so it does not swallow the following key; keep compositions on the IME path.
            if !markedTextBefore, Self.isQuotedKeystroke(translationEvent) {
                sendKeyEvent(
                    for: event,
                    translationEvent: translationEvent,
                    action: action,
                    to: surface,
                    includeText: true,
                )
                return
            }

            view.startCollectingText()
            let keyboardIdBefore = markedTextBefore ? nil : Self.currentKeyboardLayoutID
            view.lastPerformKeyEvent = nil
            view.interpretKeyEvents([translationEvent])
            if !markedTextBefore, keyboardIdBefore != Self.currentKeyboardLayoutID {
                _ = view.finishCollectingText()
                return
            }
            view.syncPreedit(clearIfNeeded: markedTextBefore)

            if let collected = view.finishCollectingText() {
                var input = event.buildKeyInput(
                    action: action,
                    translationModifiers: translationEvent.modifierFlags,
                )
                for text in collected {
                    text.withCString { ptr in
                        input.text = ptr
                        surface.sendKeyEvent(input)
                    }
                }
                return
            }

            let includeText = !didInterpretCommand
                || Self.interpretedCommandKeepsText(modifierFlags: event.modifierFlags)
            didInterpretCommand = false
            sendKeyEvent(
                for: event,
                translationEvent: translationEvent,
                action: action,
                to: surface,
                includeText: includeText,
                composing: view.markedTextState.hasMarkedText || markedTextBefore,
            )
        }

        func handleKeyUp(with event: NSEvent) {
            guard let surface = view?.surface else { return }
            surface.sendKeyEvent(event.buildKeyInput(action: GHOSTTY_ACTION_RELEASE))
        }

        func handleFlagsChanged(with event: NSEvent) {
            guard let view, let surface = view.surface, !view.markedTextState.hasMarkedText else { return }

            let required: TerminalInputModifiers = switch event.keyCode {
            case 0x39: .caps
            case 0x38: .shift
            case 0x3C: [.shift, .shiftRight]
            case 0x3B: .ctrl
            case 0x3E: [.ctrl, .ctrlRight]
            case 0x3A: .alt
            case 0x3D: [.alt, .altRight]
            case 0x37: .super_
            case 0x36: [.super_, .superRight]
            default: []
            }
            guard !required.isEmpty else { return }

            let mods = TerminalInputModifiers(from: event.modifierFlags)
            let action: ghostty_input_action_e = mods.contains(required)
                ? GHOSTTY_ACTION_PRESS : GHOSTTY_ACTION_RELEASE
            surface.sendKeyEvent(event.buildKeyInput(action: action))
        }

        private func sendKeyEvent(
            for event: NSEvent,
            translationEvent: NSEvent,
            action: ghostty_input_action_e,
            to surface: TerminalSurface,
            includeText: Bool,
            composing: Bool = false,
        ) {
            var input = event.buildKeyInput(
                action: action,
                translationModifiers: translationEvent.modifierFlags,
            )
            input.composing = composing
            guard includeText,
                  let chars = TerminalInputText.keyEventText(translationEvent.filteredCharacters)
            else {
                surface.sendKeyEvent(input)
                return
            }

            chars.withCString { ptr in
                input.text = ptr
                surface.sendKeyEvent(input)
            }
        }

        private func translatedEvent(
            for event: NSEvent,
            on surface: TerminalSurface,
        ) -> NSEvent {
            guard let rawSurface = surface.rawValue else { return event }

            let translated = TerminalInputModifiers(
                rawValue: ghostty_surface_key_translation_mods(
                    rawSurface,
                    TerminalInputModifiers(from: event.modifierFlags).ghosttyMods,
                ).rawValue,
            )

            let mapping: [(TerminalInputModifiers, NSEvent.ModifierFlags)] = [
                (.shift, .shift), (.ctrl, .control), (.alt, .option), (.super_, .command),
            ]
            var finalModifiers = event.modifierFlags
            for (mod, flag) in mapping {
                if translated.contains(mod) {
                    finalModifiers.insert(flag)
                } else {
                    finalModifiers.remove(flag)
                }
            }

            guard finalModifiers != event.modifierFlags else { return event }

            return NSEvent.keyEvent(
                with: event.type,
                location: event.locationInWindow,
                modifierFlags: finalModifiers,
                timestamp: event.timestamp,
                windowNumber: event.windowNumber,
                context: nil,
                characters: event.characters(byApplyingModifiers: finalModifiers) ?? "",
                charactersIgnoringModifiers: event.charactersIgnoringModifiers ?? "",
                isARepeat: event.isARepeat,
                keyCode: event.keyCode,
            ) ?? event
        }
    }

    // MARK: - NSEvent Terminal Input Helpers

    extension NSEvent {
        func buildKeyInput(
            action: ghostty_input_action_e,
            translationModifiers: NSEvent.ModifierFlags? = nil,
        ) -> ghostty_input_key_s {
            var input = ghostty_input_key_s()
            input.action = action
            input.keycode = UInt32(keyCode)
            input.mods = TerminalInputModifiers(from: modifierFlags).ghosttyMods

            // Keep Control and Command unconsumed so Ghostty keybinds still match.
            var consumedFlags = translationModifiers ?? modifierFlags
            consumedFlags.subtract([.control, .command])
            input.consumed_mods = TerminalInputModifiers(from: consumedFlags).ghosttyMods

            if type == .keyDown || type == .keyUp,
               let codepoint = characters(byApplyingModifiers: [])?.unicodeScalars.first
            {
                input.unshifted_codepoint = codepoint.value
            }

            return input
        }

        var filteredCharacters: String? {
            guard let filtered = TerminalInputText.filteredFunctionKeyText(characters) else {
                return nil
            }
            // Re-derive printable text without Control when Control produced an ASCII control char.
            if filtered.count == 1, let scalar = filtered.unicodeScalars.first, scalar.value < 0x20 {
                var flags = modifierFlags
                flags.remove(.control)
                return TerminalInputText.filteredFunctionKeyText(characters(byApplyingModifiers: flags))
            }
            return filtered
        }
    }
#endif
