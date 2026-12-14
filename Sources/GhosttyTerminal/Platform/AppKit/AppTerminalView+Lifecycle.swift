//
//  AppTerminalView+Lifecycle.swift
//  libghostty-spm
//
//  Created by Lakr233 on 2026/3/17.
//

#if !canImport(UIKit) && canImport(AppKit)
    import AppKit
    import CoreGraphics
    import Foundation
    import QuartzCore

    struct FocusBridgeState {
        var onFocusChange: ((Bool) -> Void)?
    }

    extension AppTerminalView {
        private static let windowNotifications: [(name: Notification.Name, selector: Selector, scopedToWindow: Bool)] = [
            (NSWindow.didBecomeKeyNotification, #selector(windowDidBecomeKey), true),
            (NSWindow.didResignKeyNotification, #selector(windowDidResignKey), true),
            (NSWindow.didChangeScreenNotification, #selector(refreshScreenMetrics), true),
            (NSApplication.didChangeScreenParametersNotification, #selector(refreshScreenMetrics), false),
            (NSWindow.didChangeOcclusionStateNotification, #selector(windowDidChangeOcclusionState), true),
        ]

        /// Added once; `.inVisibleRect` tracks bounds without sweeping host tracking areas.
        func setupTrackingArea() {
            addTrackingArea(NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .mouseMoved, .inVisibleRect, .activeAlways],
                owner: self,
                userInfo: nil,
            ))
        }

        override open var acceptsFirstResponder: Bool {
            true
        }

        override open func becomeFirstResponder() -> Bool {
            let result = super.becomeFirstResponder()
            core.setFocus(true)
            focusBridge.onFocusChange?(true)
            return result
        }

        override open func resignFirstResponder() -> Bool {
            let result = super.resignFirstResponder()
            core.setFocus(false)
            focusBridge.onFocusChange?(false)
            return result
        }

        override open func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeWindowObservers()
            core.setWindowVisible(true)
            guard let window else {
                cancelDirectTouchPan()
                stopDirectTouchMomentum()
                stopDirectTouchFrames()
                core.stopDisplayLink()
                core.setFocus(false)
                return
            }

            // Preserve scrollback across transient SwiftUI/AppKit detach-reattach cycles.
            if surface == nil {
                core.rebuildIfReady()
            } else {
                core.synchronizeMetrics()
            }
            updateMetalLayerMetrics()
            updateColorScheme()
            core.requestImmediateTick()

            for entry in Self.windowNotifications {
                NotificationCenter.default.addObserver(
                    self,
                    selector: entry.selector,
                    name: entry.name,
                    object: entry.scopedToWindow ? window : nil,
                )
            }
            // Defer focus replay outside any in-progress SwiftUI view update.
            DispatchQueue.main.async { [weak self] in
                (self?.delegate as? TerminalViewState)?.replayPendingFocusIfNeeded()
            }
        }

        /// Window key changes must not report through `focusBridge` (not a first-responder change).
        @objc func windowDidBecomeKey(_: Notification) {
            core.setFocus(window?.isKeyWindow == true && window?.firstResponder === self)
        }

        @objc func windowDidResignKey(_: Notification) {
            core.setFocus(false)
        }

        /// Syncs now and once more next runloop tick in case `backingScaleFactor` settles late.
        @objc func refreshScreenMetrics(_: Notification) {
            syncScreenMetrics()
            DispatchQueue.main.async { [weak self] in
                self?.syncScreenMetrics()
            }
        }

        private func syncScreenMetrics() {
            guard window != nil else { return }
            updateMetalLayerMetrics()
            core.synchronizeMetrics()
            core.requestImmediateTick()
        }

        /// Keeps the last synced scale while the window's screen is momentarily gone (reports 1x).
        func currentScaleFactor() -> Double {
            if let window, window.screen != nil {
                return Double(window.backingScaleFactor)
            }
            if let scale = core.syncedScale {
                return scale
            }
            return Double(window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0)
        }

        @objc func windowDidChangeOcclusionState(_: Notification) {
            guard let window else { return }
            core.setWindowVisible(window.occlusionState.contains(.visible))
        }

        private func removeWindowObservers() {
            for entry in Self.windowNotifications {
                NotificationCenter.default.removeObserver(self, name: entry.name, object: nil)
            }
        }

        override open func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            core.fitToSize()
            core.requestImmediateTick()
        }

        override open func layout() {
            super.layout()
            core.fitToSize()
            core.requestImmediateTick()
        }

        override open func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            updateMetalLayerMetrics()
            core.fitToSize()
            core.requestImmediateTick()
        }

        func updateMetalLayerMetrics() {
            guard bounds.width > 0, bounds.height > 0 else { return }
            let scale = core.scaleFactor()
            // Write to `self.layer` directly; Ghostty may swap it to an IOSurfaceLayer.
            layer?.contentsScale = scale
            if let metal = layer as? CAMetalLayer {
                metal.drawableSize = CGSize(width: bounds.width * scale, height: bounds.height * scale)
            }
        }

        func enforceMetalLayerScale() {
            let scale = core.scaleFactor()
            if let layer, layer.contentsScale != scale {
                layer.contentsScale = scale
            }
        }

        override open func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            updateColorScheme()
        }

        func updateColorScheme() {
            let scheme: TerminalColorScheme = switch effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) {
            case .darkAqua: .dark
            default: .light
            }
            adoptColorScheme(scheme)
        }
    }
#endif
