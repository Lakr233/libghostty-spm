//
//  UITerminalView+InputAccessory.swift
//  libghostty-spm
//

#if canImport(UIKit)
    #if !targetEnvironment(macCatalyst)
        import UIKit

        extension UITerminalView {
            // visionOS does not expose inputAccessoryView on UIResponder.
            #if !os(visionOS)
                override open var inputAccessoryView: UIView? {
                    inputAccessoryItems.isEmpty ? nil : terminalInputAccessory
                }
            #endif

            func handleInputBarItem(_ item: TerminalInputAccessoryItem) {
                switch item {
                case .esc: _ = sendKey(.escape)
                case .tab: _ = sendKey(.tab)
                case .arrowLeft: _ = sendKey(.arrowLeft)
                case .arrowUp: _ = sendKey(.arrowUp)
                case .arrowDown: _ = sendKey(.arrowDown)
                case .arrowRight: _ = sendKey(.arrowRight)
                case let .symbol(text), let .presentedSymbol(text, _):
                    _ = handleStickyTextInput(text)
                case .paste:
                    commitMarkedTextIfStickyModifiersAreActive()
                    _ = stickyModifiers.consumeForNextKey()
                    pasteFromPasteboard()
                case .ctrl, .alt, .command, .action, .divider:
                    break
                }
            }

            @discardableResult
            func handleStickyTextInput(_ text: String) -> Bool {
                commitMarkedTextIfStickyModifiersAreActive()

                guard stickyModifiers.hasActiveModifiers else {
                    inputHandler.insertText(text)
                    return false
                }

                let mods = stickyModifiers.consumeForNextKey()
                if sendStickyTextKey(text, modifiers: mods) {
                    return true
                }

                inputHandler.insertText(text)
                return false
            }

            @discardableResult
            func handleStickyMarkedText(_ text: String) -> Bool {
                guard stickyModifiers.hasActiveModifiers else { return false }
                let mods = stickyModifiers.consumeForNextKey()
                return sendStickyTextKey(String(text.prefix(1)), modifiers: mods)
            }

            private func commitMarkedTextIfStickyModifiersAreActive() {
                guard stickyModifiers.hasActiveModifiers, inputHandler.hasMarkedText else { return }
                inputHandler.unmarkText()
            }

            private func sendStickyTextKey(
                _ text: String,
                modifiers: TerminalInputModifiers,
            ) -> Bool {
                guard surface != nil, text.count == 1, var character = text.first else { return false }
                // Ctrl-only sticky modifier maps uppercase ASCII letters to the unshifted Ctrl chord.
                if modifiers == .ctrl, character.isASCII, character.isLetter {
                    character = Character(character.lowercased())
                }
                guard let press = TerminalKeyPress(typing: character, modifiers: modifiers) else { return false }
                _ = sendInputKey(press)
                return true
            }
        }
    #endif
#endif
