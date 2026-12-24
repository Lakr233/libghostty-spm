//
//  UITerminalView+Keyboard.swift
//  libghostty-spm
//

#if canImport(UIKit)
    import CoreGraphics
    import Foundation
    import GhosttyKit
    import QuartzCore
    import UIKit

    struct HardwareKeyboardState {
        var keyHandled = false
        var touchCopyKeycodes: Set<UInt32> = []
        var recentKeyCommandDeliveries: Set<String> = []
        var pendingInputMethodKeys: [DeferredInputMethodKey] = []
        var inputMethodFlushScheduled = false
        var replayedKeysAwaitingClaim = false
        /// Process-wide IME calibration: whether deferred presses must be forwarded to UIApplication.
        @MainActor static var inputMethodNeedsPressForwarding = false
        /// Once an IME claims a key, never replay unclaimed forwarded keys raw (avoids double-typing).
        @MainActor static var inputMethodProvenResponsive = false
        static let inputMethodClaimWindow: TimeInterval = 0.25
        var pressesLoanedToInputMethod: Set<UIPress> = []
        var pressesForwardedToInputMethod: Set<UIPress> = []
        var heldModifiers: TerminalInputModifiers = []
        var keyRepeat: KeyRepeat?

        struct KeyRepeat {
            let press: UIPress
            let timer: Timer
        }
    }

    struct SoftwareKeyboardState {
        var isVisible = false
        var tapCandidateArmed = false
        var tapCandidateStart: CGPoint = .zero
        var tapCandidateTimestamp: TimeInterval = 0
    }

    struct DeferredInputMethodKey {
        var keyEvent: ghostty_input_key_s
        let text: String?
        weak var press: UIPress?
        weak var event: UIPressesEvent?
        var forwardAttempted: Bool
        var forwardedAt: TimeInterval?
    }

    extension UITerminalView {
        override open func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            #if !targetEnvironment(macCatalyst)
                var forwardedToInputMethod: Set<UIPress> = []
            #endif
            for press in presses {
                guard let key = press.key else { continue }
                if !TerminalKeyRepeat.isModifier(usage: UInt16(key.keyCode.rawValue)) {
                    stopKeyRepeat()
                }
                #if !targetEnvironment(macCatalyst)
                    if shouldDeferKeyToInputMethod(key) {
                        TerminalDebugLog.log(
                            .input,
                            "uikit key deferred to input method code=\(key.keyCode.rawValue) marked=\(inputHandler.hasMarkedText) lang=\(textInputMode?.primaryLanguage ?? "nil") forwarding=\(HardwareKeyboardState.inputMethodNeedsPressForwarding)",
                        )
                        deferKeyToInputMethod(key, press: press, event: event, action: GHOSTTY_ACTION_PRESS)
                        hardwareKeyboard.pressesLoanedToInputMethod.insert(press)
                        if HardwareKeyboardState.inputMethodNeedsPressForwarding {
                            hardwareKeyboard.pressesForwardedToInputMethod.insert(press)
                            forwardedToInputMethod.insert(press)
                        }
                        continue
                    }
                #endif
                guard handleKeyPress(key, action: GHOSTTY_ACTION_PRESS) else {
                    #if !targetEnvironment(macCatalyst)
                        TerminalDebugLog.log(
                            .input,
                            "uikit key ignored by surface, forwarded to text input system code=\(key.keyCode.rawValue)",
                        )
                        hardwareKeyboard.pressesForwardedToInputMethod.insert(press)
                        forwardedToInputMethod.insert(press)
                    #endif
                    continue
                }
                startKeyRepeat(for: press)
            }
            #if !targetEnvironment(macCatalyst)
                // Forward directly to UIApplication, never super: on iPadOS 26.0 in a SwiftUI host,
                // walking the responder chain recurses through UIKitKeyPressResponder until stack overflow.
                if !forwardedToInputMethod.isEmpty {
                    UIApplication.shared.pressesBegan(forwardedToInputMethod, with: event)
                }
            #endif
        }

        override open func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            #if !targetEnvironment(macCatalyst)
                var forwardedToInputMethod: Set<UIPress> = []
            #endif
            for press in presses {
                if press === hardwareKeyboard.keyRepeat?.press {
                    stopKeyRepeat()
                }
                #if !targetEnvironment(macCatalyst)
                    if hardwareKeyboard.pressesForwardedToInputMethod.remove(press) != nil {
                        forwardedToInputMethod.insert(press)
                    }
                    if hardwareKeyboard.pressesLoanedToInputMethod.remove(press) != nil {
                        continue
                    }
                #endif
                guard let key = press.key else { continue }
                handleKeyPress(key, action: GHOSTTY_ACTION_RELEASE)
            }
            hardwareKeyboard.keyHandled = false
            #if !targetEnvironment(macCatalyst)
                if !forwardedToInputMethod.isEmpty {
                    UIApplication.shared.pressesEnded(forwardedToInputMethod, with: event)
                }
            #endif
        }

        override open func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            hardwareKeyboard.keyHandled = false
            setHeldModifiers([])
            if presses.contains(where: { $0 === hardwareKeyboard.keyRepeat?.press }) {
                stopKeyRepeat()
            }
            #if !targetEnvironment(macCatalyst)
                for press in presses {
                    hardwareKeyboard.pressesLoanedToInputMethod.remove(press)
                    hardwareKeyboard.pressesForwardedToInputMethod.remove(press)
                }
            #endif
            UIApplication.shared.pressesCancelled(presses, with: event)
        }

        override open func pressesChanged(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            // Forward directly to UIApplication (never super; see pressesBegan).
            UIApplication.shared.pressesChanged(presses, with: event)
        }

        #if !targetEnvironment(macCatalyst)
            private func shouldDeferKeyToInputMethod(_ key: UIKey) -> Bool {
                let flags = filteredModifierFlags(for: key)
                guard flags.isDisjoint(with: [.control, .command]) else { return false }
                return TerminalIMEComposition.shouldDeferKey(
                    characters: key.characters,
                    hasMarkedText: inputHandler.hasMarkedText,
                    inputModeUsesComposition: TerminalIMEComposition
                        .languageUsesComposition(textInputMode?.primaryLanguage),
                )
            }
        #endif

        @discardableResult
        func handleKeyPress(_ key: UIKey, action: ghostty_input_action_e) -> Bool {
            notePointerModifiers(for: key, action: action)
            guard surface != nil else {
                TerminalDebugLog.log(.input, "uikit key ignored: missing surface")
                return false
            }

            let filteredModifierFlags = filteredModifierFlags(for: key)
            let isCommandModified = filteredModifierFlags.contains(.command)
            let keyboardFontSizeAction = commandFontSizeAction(
                for: key,
                action: action,
                filteredModifierFlags: filteredModifierFlags,
            )

            if action == GHOSTTY_ACTION_PRESS,
               shouldSuppressUIKeyInput(for: key, isCommandModified: isCommandModified)
            {
                hardwareKeyboard.keyHandled = true
            }

            TerminalDebugLog.log(
                .input,
                "uikit key action=\(TerminalDebugLog.describe(action)) code=\(key.keyCode.rawValue) chars=\(TerminalDebugLog.describe(key.characters)) ignoring=\(TerminalDebugLog.describe(key.charactersIgnoringModifiers)) mods=0x\(String(filteredModifierFlags.rawValue, radix: 16)) marked=\(inputHandler.hasMarkedText)",
            )

            var keyEvent = makeKeyEvent(
                for: key,
                action: action,
                filteredModifierFlags: filteredModifierFlags,
                composing: inputHandler.hasMarkedText,
            )

            guard action == GHOSTTY_ACTION_PRESS || action == GHOSTTY_ACTION_REPEAT else {
                return sendInputKeyEvent(keyEvent)
            }

            let filteredIgnoringModifiers = TerminalInputText.filteredFunctionKeyText(
                key.charactersIgnoringModifiers,
            )
            if let codepoint = filteredIgnoringModifiers?.unicodeScalars.first {
                keyEvent.unshifted_codepoint = codepoint.value
            }

            if action == GHOSTTY_ACTION_PRESS,
               let input = keyCommandInput(for: key, filteredModifierFlags: filteredModifierFlags),
               !claimKeyCommandDelivery(input: input, modifierFlags: filteredModifierFlags)
            {
                return true
            }

            guard !isCommandModified else {
                let consumed = sendInputKeyEvent(keyEvent)
                if let keyboardFontSizeAction {
                    scheduleViewportRefreshAfterKeyboardZoom(keyboardFontSizeAction)
                }
                return consumed
            }

            var derivedText = TerminalInputText.filteredFunctionKeyText(key.characters)
            // Ctrl+letter collapses `characters` to a C0 control byte; substitute the unmodified character.
            if filteredModifierFlags.contains(.control),
               let scalars = derivedText?.unicodeScalars,
               scalars.count == 1,
               let scalar = scalars.first,
               scalar.value < 0x20
            {
                derivedText = filteredIgnoringModifiers
            }

            guard let text = TerminalInputText.keyEventText(derivedText) else {
                return sendInputKeyEvent(keyEvent)
            }

            return text.withCString { ptr in
                keyEvent.text = ptr
                return sendInputKeyEvent(keyEvent)
            }
        }

        private func makeKeyEvent(
            for key: UIKey,
            action: ghostty_input_action_e,
            filteredModifierFlags: UIKeyModifierFlags,
            composing: Bool,
        ) -> ghostty_input_key_s {
            var keyEvent = ghostty_input_key_s()
            keyEvent.action = action
            keyEvent.mods = TerminalInputModifiers(from: filteredModifierFlags).ghosttyMods
            keyEvent.keycode = TerminalHardwareKeyRouter.appKitKeyCodeForUIKit(
                usage: UInt16(key.keyCode.rawValue),
            )
            keyEvent.composing = composing
            var consumedFlags = filteredModifierFlags
            consumedFlags.remove(.control)
            consumedFlags.remove(.command)
            keyEvent.consumed_mods = TerminalInputModifiers(from: consumedFlags).ghosttyMods
            return keyEvent
        }

        func shouldSuppressUIKeyInput(for key: UIKey, isCommandModified: Bool) -> Bool {
            guard !isCommandModified else { return false }
            guard !key.characters.isEmpty else {
                return key.keyCode == .keyboardDeleteOrBackspace
            }
            return true
        }

        private func keyCommandInput(
            for key: UIKey,
            filteredModifierFlags: UIKeyModifierFlags,
        ) -> String? {
            if key.keyCode == .keyboardEscape, !filteredModifierFlags.contains(.command) {
                return UIKeyCommand.inputEscape
            }
            if key.keyCode == .keyboardReturnOrEnter || key.keyCode == .keypadEnter,
               !filteredModifierFlags.contains(.command),
               !filteredModifierFlags.isDisjoint(with: [.shift, .control, .alternate])
            {
                return "\r"
            }
            guard filteredModifierFlags.contains(.control) else { return nil }
            if key.keyCode == .keyboardDeleteOrBackspace {
                return "\u{8}"
            }
            return TerminalInputText.filteredFunctionKeyText(key.charactersIgnoringModifiers)
        }

        /// Pointer-only. Does not change key routing.
        private func notePointerModifiers(for key: UIKey, action: ghostty_input_action_e) {
            let flags = key.modifierFlags.intersection([.shift, .control, .alternate, .command, .alphaShift])
            setHeldModifiers(TerminalPointerPolicy.heldModifiers(
                TerminalInputModifiers(from: flags),
                afterKey: UInt16(key.keyCode.rawValue),
                isRelease: action == GHOSTTY_ACTION_RELEASE,
            ))
        }

        private func setHeldModifiers(_ modifiers: TerminalInputModifiers) {
            guard hardwareKeyboard.heldModifiers != modifiers else { return }
            hardwareKeyboard.heldModifiers = modifiers
            refreshPointerPositionForModifierChange()
        }

        private func filteredModifierFlags(for key: UIKey) -> UIKeyModifierFlags {
            var flags = key.modifierFlags
            let isFunctionKey =
                TerminalInputText.filteredFunctionKeyText(key.characters) == nil ||
                TerminalInputText.filteredFunctionKeyText(key.charactersIgnoringModifiers) == nil
            if isFunctionKey {
                flags.remove(.numericPad)
            }
            return flags
        }

        private func commandFontSizeAction(
            for key: UIKey,
            action: ghostty_input_action_e,
            filteredModifierFlags: UIKeyModifierFlags,
        ) -> TerminalFontSizeAction? {
            guard action == GHOSTTY_ACTION_PRESS || action == GHOSTTY_ACTION_REPEAT,
                  filteredModifierFlags.contains(.command)
            else { return nil }
            return TerminalFontSizeAction(commandKeyCharacters: [
                key.characters,
                key.charactersIgnoringModifiers,
            ])
        }

        private func scheduleViewportRefreshAfterKeyboardZoom(_ action: TerminalFontSizeAction) {
            TerminalDebugLog.log(.actions, "keyboard zoom shortcut action=\(action)")
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                core.synchronizeMetrics()
                refreshTextInputGeometry(reason: "keyboard-zoom")
            }
        }
    }

    #if !targetEnvironment(macCatalyst)
        extension UITerminalView {
            func deferKeyToInputMethod(
                _ key: UIKey,
                press: UIPress?,
                event: UIPressesEvent?,
                action: ghostty_input_action_e,
            ) {
                let forwarding = HardwareKeyboardState.inputMethodNeedsPressForwarding
                let flags = filteredModifierFlags(for: key)
                var keyEvent = makeKeyEvent(for: key, action: action, filteredModifierFlags: flags, composing: false)
                keyEvent.unshifted_codepoint = TerminalInputText.filteredFunctionKeyText(
                    key.charactersIgnoringModifiers,
                )?.unicodeScalars.first?.value ?? 0

                hardwareKeyboard.pendingInputMethodKeys.append(DeferredInputMethodKey(
                    keyEvent: keyEvent,
                    text: TerminalInputText.filteredFunctionKeyText(key.characters),
                    press: press,
                    event: event,
                    forwardAttempted: forwarding,
                    forwardedAt: forwarding ? CACurrentMediaTime() : nil,
                ))
                scheduleInputMethodKeyFlush(after: forwarding ? HardwareKeyboardState.inputMethodClaimWindow : 0)
            }

            func claimPendingInputMethodKeys() {
                if hardwareKeyboard.replayedKeysAwaitingClaim {
                    hardwareKeyboard.replayedKeysAwaitingClaim = false
                    HardwareKeyboardState.inputMethodProvenResponsive = true
                    TerminalDebugLog.log(.input, "input method answered after a replay; no more replays")
                }
                guard !hardwareKeyboard.pendingInputMethodKeys.isEmpty else { return }
                HardwareKeyboardState.inputMethodProvenResponsive = true
                TerminalDebugLog.log(
                    .input,
                    "input method claimed \(hardwareKeyboard.pendingInputMethodKeys.count) deferred key(s)",
                )
                hardwareKeyboard.pendingInputMethodKeys.removeAll()
            }

            private func scheduleInputMethodKeyFlush(after delay: TimeInterval = 0) {
                guard !hardwareKeyboard.inputMethodFlushScheduled else { return }
                hardwareKeyboard.inputMethodFlushScheduled = true
                let flush: @MainActor @Sendable () -> Void = { [weak self] in
                    guard let self else { return }
                    hardwareKeyboard.inputMethodFlushScheduled = false
                    replayUnclaimedInputMethodKeys()
                }
                if delay > 0 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: flush)
                } else {
                    DispatchQueue.main.async(execute: flush)
                }
            }

            private func replayUnclaimedInputMethodKeys() {
                guard !hardwareKeyboard.pendingInputMethodKeys.isEmpty else { return }
                let now = CACurrentMediaTime()
                let window = HardwareKeyboardState.inputMethodClaimWindow
                let isWaiting: (DeferredInputMethodKey) -> Bool = { key in
                    key.forwardedAt.map { now - $0 < window } ?? false
                }
                let waiting = hardwareKeyboard.pendingInputMethodKeys.filter(isWaiting)
                let keys = hardwareKeyboard.pendingInputMethodKeys.filter { !isWaiting($0) }
                hardwareKeyboard.pendingInputMethodKeys = waiting
                if let earliest = waiting.compactMap(\.forwardedAt).min() {
                    scheduleInputMethodKeyFlush(after: max(0, earliest + window - now))
                }
                guard !keys.isEmpty else { return }

                // First unclaimed unforwarded press calibrates forwarding and retries via UIApplication.
                let retriable = keys.filter { !$0.forwardAttempted }
                if !retriable.isEmpty {
                    if !HardwareKeyboardState.inputMethodNeedsPressForwarding {
                        HardwareKeyboardState.inputMethodNeedsPressForwarding = true
                        TerminalDebugLog.log(
                            .input,
                            "text input system ignored the loan; forwarding deferred presses to the text input system from now on",
                        )
                    }
                    hardwareKeyboard.pendingInputMethodKeys = keys.map { key in
                        var retried = key
                        retried.forwardAttempted = true
                        retried.forwardedAt = now
                        return retried
                    } + waiting
                    for key in retriable {
                        guard let press = key.press else { continue }
                        if hardwareKeyboard.pressesLoanedToInputMethod.contains(press) {
                            hardwareKeyboard.pressesForwardedToInputMethod.insert(press)
                            let event = key.event.flatMap { $0.allPresses.contains(press) ? $0 : nil }
                            UIApplication.shared.pressesBegan([press], with: event)
                        } else {
                            UIApplication.shared.pressesBegan([press], with: nil)
                            UIApplication.shared.pressesEnded([press], with: nil)
                        }
                    }
                    scheduleInputMethodKeyFlush(after: window)
                    return
                }

                guard !HardwareKeyboardState.inputMethodProvenResponsive, !inputHandler.hasMarkedText else {
                    TerminalDebugLog.log(
                        .input,
                        "dropping \(keys.count) unclaimed key(s): input method owns them (proven=\(HardwareKeyboardState.inputMethodProvenResponsive) marked=\(inputHandler.hasMarkedText))",
                    )
                    return
                }

                guard surface != nil else { return }
                TerminalDebugLog.log(.input, "input method left \(keys.count) key(s) unclaimed, replaying")
                hardwareKeyboard.replayedKeysAwaitingClaim = true
                for key in keys {
                    var keyEvent = key.keyEvent
                    if let text = key.text, !text.isEmpty {
                        text.withCString { ptr in
                            keyEvent.text = ptr
                            _ = sendInputKeyEvent(keyEvent)
                        }
                    } else {
                        _ = sendInputKeyEvent(keyEvent)
                    }
                    var release = keyEvent
                    release.action = GHOSTTY_ACTION_RELEASE
                    release.text = nil
                    _ = sendInputKeyEvent(release)
                }
            }
        }
    #endif

    // MARK: - Key repeat

    extension UITerminalView {
        /// Repeats held keys UIKit does not repeat itself (all non-modifier/non-command keys on iOS;
        /// non-text keys like arrows/Home/F-keys on Catalyst).
        func startKeyRepeat(for press: UIPress) {
            guard let key = press.key else { return }
            let modifierFlags = filteredModifierFlags(for: key)
            #if targetEnvironment(macCatalyst)
                let isRepeatedBySystem = TerminalKeyRepeat.typesText(
                    charactersIgnoringModifiers: key.charactersIgnoringModifiers,
                )
            #else
                let isRepeatedBySystem = false
            #endif
            guard TerminalKeyRepeat.repeats(
                usage: UInt16(key.keyCode.rawValue),
                isCommandModified: modifierFlags.contains(.command),
                isKeyCommand: keyCommandInput(for: key, filteredModifierFlags: modifierFlags) != nil,
                isRepeatedBySystem: isRepeatedBySystem,
            ) else { return }

            stopKeyRepeat()
            let timing = keyRepeatTiming
            let timer = Timer(
                fire: Date(timeIntervalSinceNow: timing.initialDelay),
                interval: timing.interval,
                repeats: true,
            ) { [weak self] timer in
                guard let self else { return timer.invalidate() }
                MainActor.assumeIsolated { self.sendKeyRepeat() }
            }
            RunLoop.main.add(timer, forMode: .common)
            hardwareKeyboard.keyRepeat = .init(press: press, timer: timer)
        }

        func stopKeyRepeat() {
            hardwareKeyboard.keyRepeat?.timer.invalidate()
            hardwareKeyboard.keyRepeat = nil
        }

        private func sendKeyRepeat() {
            guard let key = hardwareKeyboard.keyRepeat?.press.key,
                  isFirstResponder,
                  isTakingHardwareKeys,
                  surface != nil
            else { return stopKeyRepeat() }
            handleKeyPress(key, action: GHOSTTY_ACTION_REPEAT)
        }

        private var isTakingHardwareKeys: Bool {
            guard let window, window.isKeyWindow else { return false }
            return (window.windowScene?.activationState ?? .foregroundActive) == .foregroundActive
        }

        private var keyRepeatTiming: (initialDelay: TimeInterval, interval: TimeInterval) {
            #if targetEnvironment(macCatalyst)
                let event: AnyObject? = NSClassFromString("NSEvent")
                func read(_ name: String) -> TimeInterval? {
                    guard let event, event.responds(to: NSSelectorFromString(name)) else { return nil }
                    return event.value(forKey: name) as? TimeInterval
                }
                return TerminalKeyRepeat.timing(
                    systemDelay: read("keyRepeatDelay"),
                    systemInterval: read("keyRepeatInterval"),
                )
            #else
                return (TerminalKeyRepeat.initialDelay, TerminalKeyRepeat.interval)
            #endif
        }
    }
#endif
