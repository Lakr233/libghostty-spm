//
//  UITerminalView+KeyCommands.swift
//  libghostty-spm
//

#if canImport(UIKit)
    import Foundation
    import UIKit

    extension UITerminalView {
        private static let nonCommandModifierSets: [UIKeyModifierFlags] = [
            [], .shift, .control, .alternate,
            [.shift, .control], [.shift, .alternate], [.control, .alternate],
            [.shift, .control, .alternate],
        ]

        private static func makeKeyCommand(input: String, modifierFlags: UIKeyModifierFlags) -> UIKeyCommand {
            let command = UIKeyCommand(
                input: input,
                modifierFlags: modifierFlags,
                action: #selector(handleKeyCommand(_:)),
            )
            command.wantsPriorityOverSystemBehavior = true
            return command
        }

        // UIKit/Cocoa text-input bindings swallow Ctrl chords before pressesBegan;
        // claiming them with priority delivers them to the terminal on iPadOS and Catalyst.
        private static let controlKeyCommands: [UIKeyCommand] = {
            let letters = (UInt8(ascii: "a") ... UInt8(ascii: "z")).map { String(UnicodeScalar($0)) }
            let digits = (UInt8(ascii: "0") ... UInt8(ascii: "9")).map { String(UnicodeScalar($0)) }
            let symbols = [" ", "-", "=", "[", "]", "\\", ";", "'", ",", ".", "/", "`"]
            return (letters + digits + symbols).map { makeKeyCommand(input: $0, modifierFlags: .control) }
                + (letters + ["'"]).map { makeKeyCommand(input: $0, modifierFlags: [.control, .shift]) }
        }()

        // Escape (otherwise ends editing on UITextInput), modified Return (otherwise arrives as
        // bare insertText("\n") on Catalyst), and Ctrl+Backspace; withheld while text is marked.
        private static let unmarkedKeyCommands: [UIKeyCommand] =
            nonCommandModifierSets.map { makeKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: $0) }
                + nonCommandModifierSets.dropFirst().map { makeKeyCommand(input: "\r", modifierFlags: $0) }
                + ["\u{8}", UIKeyCommand.inputDelete].map { makeKeyCommand(input: $0, modifierFlags: .control) }

        override open var keyCommands: [UIKeyCommand]? {
            var commands = super.keyCommands ?? []
            commands.append(contentsOf: Self.controlKeyCommands)
            if !inputHandler.hasMarkedText {
                commands.append(contentsOf: Self.unmarkedKeyCommands)
            }
            return commands
        }

        @objc private func handleKeyCommand(_ command: UIKeyCommand) {
            guard let input = command.input else { return }
            let mods = TerminalInputModifiers(from: command.modifierFlags)
            let resolved: (claim: String, label: String, press: TerminalKeyPress)? = switch input {
            case UIKeyCommand.inputEscape:
                (UIKeyCommand.inputEscape, "escape", TerminalKeyPress(.escape, modifiers: mods))
            case "\u{8}", UIKeyCommand.inputDelete:
                ("\u{8}", "backspace", TerminalKeyPress(.backspace, modifiers: mods))
            case "\r":
                ("\r", "return", TerminalKeyPress(.enter, modifiers: mods))
            default:
                if input.count == 1, let char = input.first, let press = TerminalKeyPress(typing: char, modifiers: mods) {
                    (input, TerminalDebugLog.describe(input), press)
                } else {
                    nil
                }
            }
            guard let resolved, claimKeyCommandDelivery(input: resolved.claim, modifierFlags: command.modifierFlags) else {
                return
            }
            TerminalDebugLog.log(
                .input,
                "uikit key command input=\(resolved.label) mods=0x\(String(command.modifierFlags.rawValue, radix: 16))",
            )
            _ = sendInputKey(resolved.press)
        }

        /// Per-runloop dedupe for keys registered as `UIKeyCommand` so systems that fire
        /// both `pressesBegan` and the key command only deliver the press once.
        func claimKeyCommandDelivery(
            input: String,
            modifierFlags: UIKeyModifierFlags,
        ) -> Bool {
            let relevant = modifierFlags.intersection([.control, .shift, .alternate, .command])
            let signature = "\(input.lowercased())|\(relevant.rawValue)"
            guard !hardwareKeyboard.recentKeyCommandDeliveries.contains(signature) else {
                TerminalDebugLog.log(.input, "uikit key delivery deduped signature=\(signature)")
                return false
            }
            hardwareKeyboard.recentKeyCommandDeliveries.insert(signature)
            DispatchQueue.main.async { [weak self] in
                self?.hardwareKeyboard.recentKeyCommandDeliveries.remove(signature)
            }
            return true
        }
    }
#endif
