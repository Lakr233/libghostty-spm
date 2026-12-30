//
//  AppTerminalView+Input.swift
//  libghostty-spm
//
//  Created by Lakr233 on 2026/3/17.
//

#if !canImport(UIKit) && canImport(AppKit)
    import AppKit
    import CoreGraphics
    import Foundation
    import GhosttyKit

    struct PointerSelectionState {
        var pendingSelectionMenuPoint: CGPoint?
    }

    extension AppTerminalView {
        static let smoothScrollLiftDelay: TimeInterval = 0.08
        /// Minimum speed (pt/s) considered moving on finger lift.
        static let smoothScrollMovingSpeed: Double = 30

        override open func keyDown(with event: NSEvent) {
            inputHandler.handleKeyDown(with: event)
        }

        override open func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard event.type == .keyDown,
                  window?.firstResponder === self,
                  let surface
            else { return false }

            if keyIsBinding(event, on: surface) {
                keyDown(with: event)
                return true
            }

            let equivalent: String
            switch event.charactersIgnoringModifiers {
            case "\r":
                guard event.modifierFlags.contains(.control) else { return false }
                equivalent = "\r"

            case "/":
                guard event.modifierFlags.contains(.control),
                      event.modifierFlags.isDisjoint(with: [.shift, .command, .option])
                else { return false }
                equivalent = "_"

            default:
                if event.timestamp == 0 { return false }
                if !event.modifierFlags.contains(.command), !event.modifierFlags.contains(.control) {
                    lastPerformKeyEvent = nil
                    return false
                }
                if lastPerformKeyEvent == event.timestamp {
                    lastPerformKeyEvent = nil
                    equivalent = event.characters ?? ""
                    break
                }
                lastPerformKeyEvent = event.timestamp
                return false
            }

            guard let translatedEvent = NSEvent.keyEvent(
                with: .keyDown,
                location: event.locationInWindow,
                modifierFlags: event.modifierFlags,
                timestamp: event.timestamp,
                windowNumber: event.windowNumber,
                context: nil,
                characters: equivalent,
                charactersIgnoringModifiers: equivalent,
                isARepeat: event.isARepeat,
                keyCode: event.keyCode,
            ) else { return false }

            keyDown(with: translatedEvent)
            return true
        }

        override open func keyUp(with event: NSEvent) {
            inputHandler.handleKeyUp(with: event)
        }

        override open func flagsChanged(with event: NSEvent) {
            inputHandler.handleFlagsChanged(with: event)
        }

        override open func doCommand(by _: Selector) {
            if let last = lastPerformKeyEvent,
               let current = NSApp.currentEvent,
               last == current.timestamp
            {
                NSApp.sendEvent(current)
                return
            }
            inputHandler.didInterpretCommand = true
        }

        @IBAction open func copy(_: Any?) {
            _ = copySelectedTextToPasteboard()
        }

        @IBAction open func paste(_: Any?) {
            if let text = NSPasteboard.general.string(forType: .string) {
                TerminalDebugLog.log(
                    .input,
                    "paste binding bytes=\(text.utf8.count) lines=\(TerminalInputText.lineCount(in: text))",
                )
            }
            _ = surface?.performBindingAction("paste_from_clipboard")
        }

        @IBAction override open func selectAll(_: Any?) {
            _ = surface?.performBindingAction("select_all")
        }

        /// The surface's top-left origin, as `mousePoint(from:)` sends it:
        /// with the part of a row a viewport resting between rows is drawn
        /// above the engine's rows (`pointerRowOffset`).
        func surfacePoint(_ point: NSPoint) -> CGPoint {
            CGPoint(x: point.x, y: bounds.height - point.y + pointerRowOffset)
        }

        func mousePoint(from event: NSEvent) -> CGPoint {
            surfacePoint(convert(event.locationInWindow, from: nil))
        }

        /// `TerminalSurfaceCoordinator.pointerRowOffsetPixels`, in points.
        var pointerRowOffset: CGFloat {
            let pixels = core.pointerRowOffsetPixels
            guard pixels != 0 else { return 0 }
            return CGFloat(pixels) / (window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2)
        }

        private func sendMouseButton(
            _ button: ghostty_input_mouse_button_e,
            pressed: Bool,
            event: NSEvent,
        ) {
            if pressed {
                window?.makeFirstResponder(self)
                // Settle fractional smooth-scroll offset before hit testing.
                core.settleScrollForPointer()
                if button == GHOSTTY_MOUSE_LEFT {
                    pointer.pendingSelectionMenuPoint = nil
                }
            }
            let point = mousePoint(from: event)
            let mods = TerminalInputModifiers(from: event.modifierFlags).ghosttyMods
            surface?.sendMousePos(x: point.x, y: point.y, mods: mods)
            surface?.sendMouseButton(
                state: pressed ? GHOSTTY_MOUSE_PRESS : GHOSTTY_MOUSE_RELEASE,
                button: button,
                mods: mods,
            )
        }

        func beginSecondaryPress(at point: CGPoint, mods: ghostty_input_mods_e) {
            window?.makeFirstResponder(self)
            core.settleScrollForPointer()
            surface?.sendMousePos(x: point.x, y: point.y, mods: mods)
            if let menuPoint = selectionMenuPoint(at: point) {
                pointer.pendingSelectionMenuPoint = menuPoint
                return
            }
            surface?.sendMouseButton(state: GHOSTTY_MOUSE_PRESS, button: GHOSTTY_MOUSE_RIGHT, mods: mods)
        }

        func endSecondaryPress(at point: CGPoint, mods: ghostty_input_mods_e) -> Bool {
            surface?.sendMousePos(x: point.x, y: point.y, mods: mods)
            if pointer.pendingSelectionMenuPoint != nil {
                pointer.pendingSelectionMenuPoint = nil
                return true
            }
            surface?.sendMouseButton(state: GHOSTTY_MOUSE_RELEASE, button: GHOSTTY_MOUSE_RIGHT, mods: mods)
            return false
        }

        override open func mouseDown(with event: NSEvent) {
            sendMouseButton(GHOSTTY_MOUSE_LEFT, pressed: true, event: event)
        }

        override open func mouseUp(with event: NSEvent) {
            sendMouseButton(GHOSTTY_MOUSE_LEFT, pressed: false, event: event)
        }

        override open func rightMouseDown(with event: NSEvent) {
            beginSecondaryPress(
                at: mousePoint(from: event),
                mods: TerminalInputModifiers(from: event.modifierFlags).ghosttyMods,
            )
        }

        override open func rightMouseUp(with event: NSEvent) {
            if endSecondaryPress(
                at: mousePoint(from: event),
                mods: TerminalInputModifiers(from: event.modifierFlags).ghosttyMods,
            ) {
                NSMenu.popUpContextMenu(selectionContextMenu(), with: event, for: self)
            }
        }

        override open func menu(for event: NSEvent) -> NSMenu? {
            selectionMenuPoint(at: mousePoint(from: event)) != nil
                ? selectionContextMenu()
                : super.menu(for: event)
        }

        override open func otherMouseDown(with event: NSEvent) {
            sendMouseButton(
                TerminalPointerPolicy.ghosttyButton(appKitButtonNumber: event.buttonNumber),
                pressed: true,
                event: event,
            )
        }

        override open func otherMouseUp(with event: NSEvent) {
            sendMouseButton(
                TerminalPointerPolicy.ghosttyButton(appKitButtonNumber: event.buttonNumber),
                pressed: false,
                event: event,
            )
        }

        override open func mouseMoved(with event: NSEvent) {
            let point = mousePoint(from: event)
            let mods = TerminalInputModifiers(from: event.modifierFlags).ghosttyMods
            surface?.sendMousePos(x: point.x, y: point.y, mods: mods)
        }

        /// Ghostty clears link hover only on a negative position; skipped mid-drag.
        override open func mouseExited(with event: NSEvent) {
            guard NSEvent.pressedMouseButtons == 0 else { return }
            let mods = TerminalInputModifiers(from: event.modifierFlags).ghosttyMods
            surface?.sendMousePos(x: -1, y: -1, mods: mods)
        }

        override open func mouseDragged(with event: NSEvent) {
            mouseMoved(with: event)
        }

        override open func rightMouseDragged(with event: NSEvent) {
            mouseMoved(with: event)
        }

        override open func otherMouseDragged(with event: NSEvent) {
            mouseMoved(with: event)
        }

        override open func scrollWheel(with event: NSEvent) {
            smoothScrollWillScroll(event)
            defer { smoothScrollDidScroll(event) }
            let scrollMods = TerminalScrollModifiers(
                precision: event.hasPreciseScrollingDeltas,
                momentum: TerminalScrollModifiers.momentumFrom(phase: event.momentumPhase),
            )
            // Precise deltas are points (Ghostty expects pixels); wheel notches are unscaled lines.
            var delta = CGPoint(x: event.scrollingDeltaX, y: event.scrollingDeltaY)
            if event.hasPreciseScrollingDeltas {
                delta = TerminalScrollDistance.scrollPixels(
                    for: delta,
                    displayScale: CGFloat(currentScaleFactor()),
                )
            }
            surface?.sendMouseScroll(x: Double(delta.x), y: Double(delta.y), mods: scrollMods.rawValue)
        }

        func smoothScrollWillScroll(_ event: NSEvent) {
            guard event.hasPreciseScrollingDeltas else { return }
            if !event.phase.isDisjoint(with: [.mayBegin, .began]) {
                core.scrollSettler.touchDown(moving: smoothScrollIsMoving)
            }
            let gesture: NSEvent.Phase = [.mayBegin, .began, .changed, .stationary]
            if !event.phase.isDisjoint(with: gesture) || !event.momentumPhase.isDisjoint(with: [.began, .changed]) {
                core.scrollSettler.hold()
            }
        }

        func smoothScrollDidScroll(_ event: NSEvent) {
            guard event.hasPreciseScrollingDeltas else { return }
            let settler = core.scrollSettler
            if !event.momentumPhase.isDisjoint(with: [.ended, .cancelled]) {
                settler.release(followingTravel: true)
            } else if event.phase.contains(.ended) {
                let moving = smoothScrollIsMoving
                settler.release(after: moving ? 0 : Self.smoothScrollLiftDelay, followingTravel: moving)
            } else if event.phase.contains(.cancelled) {
                settler.release(followingTravel: settler.touchFollowsTravel || smoothScrollIsMoving)
            }
        }

        private var smoothScrollIsMoving: Bool {
            abs(core.scrollSettler.velocity()) >= Self.smoothScrollMovingSpeed * currentScaleFactor()
        }

        private func keyIsBinding(_ event: NSEvent, on surface: TerminalSurface) -> Bool {
            guard let rawSurface = surface.rawValue else { return false }
            var keyEvent = event.buildKeyInput(action: GHOSTTY_ACTION_PRESS)
            var bindingFlags = ghostty_binding_flags_e(rawValue: 0)
            let text = event.characters ?? ""
            return text.withCString { ptr in
                keyEvent.text = ptr
                return ghostty_surface_key_is_binding(rawSurface, keyEvent, &bindingFlags)
            }
        }
    }
#endif
