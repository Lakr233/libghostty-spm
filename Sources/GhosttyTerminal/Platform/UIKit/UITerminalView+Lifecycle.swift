//
//  UITerminalView+Lifecycle.swift
//  libghostty-spm
//

#if canImport(UIKit)
    import CoreGraphics
    import Foundation
    import UIKit

    struct FocusBridgeState {
        var onFocusChange: ((Bool) -> Void)?
        var onWindowAttach: (() -> Void)?
    }

    extension UITerminalView {
        func setupApplicationLifecycleObservers() {
            var observers: [(Notification.Name, Selector)] = [
                (UIApplication.didEnterBackgroundNotification, #selector(applicationDidEnterBackground)),
                (UIApplication.didBecomeActiveNotification, #selector(applicationDidBecomeActive)),
                (UIScene.didActivateNotification, #selector(applicationDidBecomeActive)),
                (UIScene.didEnterBackgroundNotification, #selector(sceneDidEnterBackground)),
                (UIScene.willEnterForegroundNotification, #selector(sceneWillEnterForeground)),
            ]
            #if !targetEnvironment(macCatalyst)
                observers += [
                    (UIResponder.keyboardDidShowNotification, #selector(keyboardDidShow)),
                    (UIResponder.keyboardDidHideNotification, #selector(keyboardDidHide)),
                ]
            #endif
            for (name, selector) in observers {
                NotificationCenter.default.addObserver(self, selector: selector, name: name, object: nil)
            }
        }

        var isWindowSceneForeground: Bool? {
            guard let scene = window?.windowScene else { return nil }
            return scene.activationState == .foregroundActive || scene.activationState == .foregroundInactive
        }

        func syncApplicationActiveState() {
            core.setApplicationActive(
                isWindowSceneForeground ?? (UIApplication.shared.applicationState == .active),
            )
        }

        private func isOwnScene(_ notification: Notification) -> Bool {
            (notification.object as? UIScene) === window?.windowScene
        }

        @objc func applicationDidEnterBackground(_: Notification) {
            TerminalDebugLog.log(.lifecycle, "application did enter background")
            suspendForBackground()
        }

        @objc func sceneDidEnterBackground(_ notification: Notification) {
            guard isOwnScene(notification) else { return }
            TerminalDebugLog.log(.lifecycle, "scene did enter background")
            suspendForBackground()
        }

        private func suspendForBackground() {
            stopMomentumScrolling(sendTerminalEndEvent: false)
            dismissTouchSelection()
            stopKeyRepeat()
            core.setApplicationActive(false)
        }

        @objc func applicationDidBecomeActive(_: Notification) {
            TerminalDebugLog.log(.lifecycle, "application did become active")
            updateDisplayScale()
            updateColorScheme()
            core.setApplicationActive(isWindowSceneForeground ?? true)
        }

        @objc func sceneWillEnterForeground(_ notification: Notification) {
            guard isOwnScene(notification) else { return }
            TerminalDebugLog.log(.lifecycle, "scene will enter foreground")
            updateDisplayScale()
            updateColorScheme()
            core.setApplicationActive(true)
        }

        override open func didMoveToWindow() {
            super.didMoveToWindow()
            TerminalDebugLog.log(.lifecycle, "didMoveToWindow attached=\(window != nil)")
            updateDisplayScale()
            if window != nil {
                // Re-sync active state on attach so views racing cold-launch activation do not stay occluded.
                syncApplicationActiveState()
                // Keep existing surface across temporary hierarchy detaches (e.g. full-screen covers).
                if core.surface == nil {
                    core.rebuildIfReady()
                } else {
                    core.synchronizeMetrics()
                }
                updateColorScheme()
                core.requestImmediateTick()
                focusBridge.onWindowAttach?()
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    if window != nil {
                        updateSublayerFrames()
                        core.fitToSize()
                    }
                    (delegate as? TerminalViewState)?.replayPendingFocusIfNeeded()
                }
            } else {
                dismissTouchSelection()
                cancelReportedPointerButton()
                stopMomentumScrolling(sendTerminalEndEvent: false)
                core.stopDisplayLink()
            }
        }

        override open func layoutSubviews() {
            super.layoutSubviews()
            TerminalDebugLog.log(.metrics, "layoutSubviews bounds=\(NSCoder.string(for: bounds))")
            updateSublayerFrames()
            core.fitToSize()
            refreshTouchSelection()
            #if !targetEnvironment(macCatalyst)
                systemScrollSyncFromEngine()
            #endif
        }

        static var fallbackDisplayScale: CGFloat {
            #if os(visionOS)
                2.0
            #else
                UIScreen.main.nativeScale
            #endif
        }

        func resolvedDisplayScale() -> CGFloat {
            #if !os(visionOS)
                if let screen = window?.screen { return screen.nativeScale }
            #endif
            return traitCollection.displayScale > 0 ? traitCollection.displayScale : Self.fallbackDisplayScale
        }

        func updateDisplayScale() {
            let scale = resolvedDisplayScale()
            TerminalDebugLog.log(.metrics, "updateDisplayScale scale=\(String(format: "%.2f", scale))")
            updateSublayerFrames(scale: scale)
        }

        /// Keep the engine layer at its synced size while resize throttling lags behind `bounds`
        /// so pixels display 1:1 without flickering `contentsScale`.
        var sublayerFrame: CGRect {
            guard let synced = core.syncedViewSize,
                  synced.width != bounds.width || synced.height != bounds.height
            else { return bounds }
            return CGRect(x: 0, y: 0, width: synced.width, height: synced.height)
        }

        func updateSublayerFrames(scale: CGFloat? = nil) {
            let scale = scale ?? resolvedDisplayScale()
            contentScaleFactor = scale
            layer.contentsScale = scale
            layer.masksToBounds = true
            enforceSublayerScale(scale: scale)
        }

        func enforceSublayerScale(scale: CGFloat? = nil) {
            let scale = scale ?? resolvedDisplayScale()
            guard let sublayers = layer.sublayers else { return }
            let frame = sublayerFrame
            // UIKit owns the layers of subviews used for text input and menus.
            for sublayer in sublayers where !(sublayer.delegate is UIView) {
                if sublayer.contentsScale != scale { sublayer.contentsScale = scale }
                if sublayer.frame != frame { sublayer.frame = frame }
            }
        }

        override open func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
            super.traitCollectionDidChange(previousTraitCollection)
            updateDisplayScale()
            if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
                updateColorScheme()
            }
        }

        func updateColorScheme() {
            let scheme: TerminalColorScheme = traitCollection.userInterfaceStyle == .dark ? .dark : .light
            TerminalDebugLog.log(.lifecycle, "updateColorScheme scheme=\(scheme)")
            adoptColorScheme(scheme)
        }

        @discardableResult
        override open func becomeFirstResponder() -> Bool {
            guard super.becomeFirstResponder() else { return false }
            core.setFocus(true)
            focusBridge.onFocusChange?(true)
            return true
        }

        @discardableResult
        override open func resignFirstResponder() -> Bool {
            let result = super.resignFirstResponder()
            #if !targetEnvironment(macCatalyst)
                softwareKeyboard.isVisible = false
            #endif
            stopKeyRepeat()
            core.setFocus(false)
            focusBridge.onFocusChange?(false)
            return result
        }
    }
#endif
