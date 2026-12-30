//
//  UITerminalView.swift
//  libghostty-spm
//

#if canImport(UIKit)
    import CoreGraphics
    import DisplayLink
    import Foundation
    import GhosttyKit
    import UIKit

    @MainActor
    open class UITerminalView: UIView {
        let core = TerminalSurfaceCoordinator()

        var hardwareKeyboard: HardwareKeyboardState = .init()
        var pointer: PointerInteractionState = .init()
        var momentumScroll: MomentumScrollState = .init()
        var focusBridge: FocusBridgeState = .init()
        @objc open weak var inputDelegate: (any UITextInputDelegate)?
        var touchSelection: TouchSelectionState = .init()
        var pinchZoom = TerminalPinchFontZoom()
        #if !targetEnvironment(macCatalyst)
            var softwareKeyboard: SoftwareKeyboardState = .init()
            var systemScroll: SystemScrollState = .init()
        #endif

        lazy var selectionContextMenuInteraction = UIContextMenuInteraction(delegate: self)
        lazy var inputHandler = TerminalTextInputHandler(view: self)

        // Untyped backing store because stored properties cannot carry @available.
        private var _selectionEditMenuInteraction: Any?
        @available(iOS 16.0, *)
        var selectionEditMenuInteraction: UIEditMenuInteraction {
            if let interaction = _selectionEditMenuInteraction as? UIEditMenuInteraction {
                return interaction
            }
            let interaction = UIEditMenuInteraction(delegate: self)
            addInteraction(interaction)
            _selectionEditMenuInteraction = interaction
            return interaction
        }

        #if !targetEnvironment(macCatalyst)
            lazy var terminalInputAccessory = TerminalInputAccessoryView(terminalView: self)
            let stickyModifiers: TerminalStickyModifierState = .init()

            open var inputAccessoryStyle: TerminalInputAccessoryStyle {
                get { terminalInputAccessory.style }
                set { terminalInputAccessory.style = newValue }
            }

            open var inputAccessoryItems: [TerminalInputAccessoryItem] = TerminalInputAccessoryItem.defaultItems {
                didSet {
                    terminalInputAccessory.rebuildContent()
                    reloadInputViews()
                }
            }

            /// Toggles the software keyboard after a clean tap's click lands.
            /// Declared in the class body so host subclasses can override it (e.g. keyboard lock).
            open func toggleSoftwareKeyboard() {
                if softwareKeyboard.isVisible {
                    resignFirstResponder()
                } else {
                    becomeFirstResponder()
                }
            }
        #endif

        /// Terminal-local touch selection and the native edit menu on iOS, on by default.
        /// Mac Catalyst always uses the pointer selection path; there this stays false.
        open var usesInlineTextSelection: Bool {
            get { touchSelection.enabled }
            set {
                #if !targetEnvironment(macCatalyst)
                    if !newValue { dismissTouchSelection() }
                    touchSelection.enabled = newValue
                    updateTouchSelectionGestures()
                #endif
            }
        }

        /// Shows the system text loupe over the moving endpoint while dragging selection handles (iOS 17+, not Catalyst/visionOS).
        open var usesTouchSelectionLoupe: Bool {
            get { touchSelection.loupeEnabled }
            set {
                if !newValue { endTouchSelectionLoupe() }
                touchSelection.loupeEnabled = newValue
            }
        }

        /// Caret rect the loupe tracks for the moving endpoint, in view points. Return `.null` to follow the finger alone.
        open func touchSelectionLoupeCaretRect(forEndpointCell cellRect: CGRect, isStart: Bool) -> CGRect {
            CGRect(x: isStart ? cellRect.minX : cellRect.maxX - 2, y: cellRect.minY, width: 2, height: cellRect.height)
        }

        /// Builds the edit menu when no text is selected (iOS 16+).
        open func touchMenuItems(for context: TerminalTouchMenuContext) -> [UIMenuElement] {
            defaultTouchMenuItems(at: context.sourcePoint, selecting: false) + context.systemMenuItems
        }

        /// Builds the edit menu while text is selected (iOS 16+), independently of ``touchMenuItems(for:)``.
        open func touchSelectionMenuItems(for context: TerminalTouchSelectionMenuContext) -> [UIMenuElement] {
            defaultTouchMenuItems(at: context.sourcePoint, selecting: true) + context.systemMenuItems
        }

        /// Handles an unmodified finger tap before the terminal clicks, also while the program tracks the mouse.
        /// The default opens an http or https link through the URL delegate, and returns false during mouse tracking.
        /// Override to supply your own policy. Return true when the tap was handled, or false, as when there is no link,
        /// to let it click and toggle the keyboard as usual. Command taps and Open Link use their own paths.
        /// Unused on Mac Catalyst.
        open func openWebLinkFromTap(at point: CGPoint) -> Bool {
            guard let surface, !surface.isMouseCaptured else { return false }
            return openWebLink(at: point, on: surface)
        }

        /// Whether a finger tap would now stop momentum scrolling instead of clicking.
        /// Read it before the terminal receives the touch, which stops the momentum. Unused on Mac Catalyst.
        public var touchTapStopsMomentum: Bool { isMomentumScrolling }

        open weak var delegate: (any TerminalSurfaceViewDelegate)? {
            get { core.delegate }
            set { core.delegate = newValue }
        }

        open var controller: TerminalController? {
            get { core.controller }
            set { core.controller = newValue }
        }

        open var configuration: TerminalSurfaceOptions {
            get { core.configuration }
            set { core.configuration = newValue }
        }

        /// Pauses rendering and releases the display link when hidden, keeping grid and scrollback intact.
        open func setSurfaceVisible(_ visible: Bool) {
            if !visible {
                stopMomentumScrolling(sendTerminalEndEvent: false)
                dismissTouchSelection()
            }
            #if !targetEnvironment(macCatalyst)
                systemScroll.driver?.panGestureRecognizer.isEnabled = visible
            #endif
            core.setDisplayVisible(visible)
        }

        public var surface: TerminalSurface? { core.surface }
        open var hasText: Bool { true }
        override open var canBecomeFirstResponder: Bool { true }

        override public init(frame: CGRect) {
            super.init(frame: frame)
            commonInit()
        }

        @available(*, unavailable)
        public required init?(coder _: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        func commonInit() {
            backgroundColor = .clear
            isOpaque = false
            isUserInteractionEnabled = true
            updateDisplayScale()

            core.isAttached = { [weak self] in self?.window != nil }
            core.displayLinkContext = .view(self)
            core.scaleFactor = { [weak self] in
                Double(self?.resolvedDisplayScale() ?? UITerminalView.fallbackDisplayScale)
            }
            core.viewSize = { [weak self] in
                guard let self else { return (0, 0) }
                return (bounds.width, bounds.height)
            }
            core.platformSetup = { [weak self] config in
                guard let self else { return }
                config.platform_tag = GHOSTTY_PLATFORM_IOS
                config.platform = ghostty_platform_u(
                    ios: ghostty_platform_ios_s(uiview: Unmanaged.passUnretained(self).toOpaque()),
                )
            }
            core.onMetricsUpdate = { [weak self] in self?.updateSublayerFrames() }
            core.onCellSizeDidChange = { [weak self] in
                self?.refreshTextInputGeometry(reason: "cell-size-action")
                #if !targetEnvironment(macCatalyst)
                    self?.systemScrollSyncFromEngine()
                #endif
            }
            #if !targetEnvironment(macCatalyst)
                core.bridge.onScrollbarChange = { [weak self] in self?.systemScrollBarChanged() }
                core.wakeupSkipsDraw = { [weak self] in self?.systemScrollMovedRecently ?? false }
            #endif
            core.onMouseShape = { [weak self] shape in self?.applyMouseShape(shape) }
            core.onPostRender = { [weak self] in
                self?.enforceSublayerScale()
                self?.refreshTouchSelection()
            }

            setupApplicationLifecycleObservers()
            syncApplicationActiveState()
            setupPlatformInput()
            #if !targetEnvironment(macCatalyst)
                installSystemScrollDriver()
            #endif
        }

        open func selectionMenuPoint(at point: CGPoint) -> CGPoint? {
            logPointerSelectionDiagnostics(context: "selectionMenuPoint", point: point)
            guard surface?.hasSelection() == true else {
                TerminalDebugLog.log(.input, "selection menu miss point=\(NSCoder.string(for: point))")
                return nil
            }
            let hit = if let rect = pointer.lastSelectionRect {
                rect.insetBy(dx: -4, dy: -4).contains(point)
            } else {
                surface?.selectionContainsQuicklookWord() == true
            }
            TerminalDebugLog.log(.input, "selection menu \(hit ? "hit" : "miss") point=\(NSCoder.string(for: point))")
            return hit ? point : nil
        }

        open func showSelectionCopyMenu(at point: CGPoint) {
            becomeFirstResponder()
            if #available(iOS 16.0, *) {
                // UIMenuController is a silent no-op on iOS 16+; use UIEditMenuInteraction.
                selectionEditMenuInteraction.presentEditMenu(
                    with: UIEditMenuConfiguration(identifier: nil, sourcePoint: point),
                )
            } else {
                let menu = UIMenuController.shared
                menu.menuItems = nil
                menu.showMenu(from: self, rect: CGRect(x: point.x, y: point.y, width: 1, height: 1))
                menu.update()
            }
        }

        @discardableResult
        open func copySelectedTextToPasteboard() -> Bool {
            if touchSelection.range != nil {
                return copyTouchSelection()
            }
            #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("--ui-testing") {
                    accessibilityValue = nil
                }
            #endif
            guard let selection = surface?.readSelectionResult(), !selection.text.isEmpty else {
                return false
            }
            let text = TerminalCopyText.clean(selection.text, startColumn: selectionStartColumn(selection))
            writeToPasteboard(text)
            TerminalDebugLog.log(
                .input,
                "selection copied bytes=\(text.utf8.count) lines=\(TerminalInputText.lineCount(in: text))",
            )
            return true
        }

        func writeToPasteboard(_ text: String) {
            UIPasteboard.general.string = text
            #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("--ui-testing") {
                    accessibilityValue = text
                }
            #endif
        }

        open func selectionContextMenuConfiguration(at _: CGPoint) -> UIContextMenuConfiguration {
            UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
                UIMenu(children: self?.selectionContextMenuElements() ?? [])
            }
        }

        open func selectionContextMenuElements() -> [UIMenuElement] {
            let copy = UIAction(
                title: String(localized: "Copy", bundle: .ghosttyTerminal),
                image: UIImage(systemName: "doc.on.doc"),
            ) { [weak self] _ in
                self?.copySelectedTextToPasteboard()
            }
            return [copy]
        }

        /// Renders the surface's current on-screen contents into an image (captures Metal via `drawHierarchy`).
        public func snapshotImage() -> UIImage? {
            guard window != nil, bounds.width > 0, bounds.height > 0 else { return nil }
            let format = UIGraphicsImageRendererFormat()
            format.opaque = false
            return UIGraphicsImageRenderer(bounds: bounds, format: format).image { _ in
                drawHierarchy(in: bounds, afterScreenUpdates: false)
            }
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }

        #if !targetEnvironment(macCatalyst)
            @objc func keyboardDidShow(_: Notification) {
                guard isFirstResponder else { return }
                softwareKeyboard.isVisible = true
            }

            // iOS 27 posts keyboardDidHide when keys collapse to the accessory bar with an on-screen end frame;
            // keep isVisible true so the next tap dismisses the bar rather than re-acquiring focus.
            @objc func keyboardDidHide(_ notification: Notification) {
                softwareKeyboard.isVisible = isFirstResponder && keyboardEndFrameIsOnScreen(notification)
            }

            private func keyboardEndFrameIsOnScreen(_ notification: Notification) -> Bool {
                #if os(visionOS)
                    return false
                #else
                    guard let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
                          let screen = window?.screen
                    else { return false }
                    return frame.intersects(screen.bounds)
                #endif
            }
        #endif

        func refreshTextInputGeometry(reason: String) {
            guard isFirstResponder || inputHandler.hasMarkedText else { return }
            TerminalDebugLog.log(.ime, "refresh text geometry reason=\(reason)")
            inputHandler.notifyGeometryDidChange(reason: reason)
        }

        func refreshInputAccessoryContent() {
            #if !targetEnvironment(macCatalyst)
                terminalInputAccessory.refreshContent()
            #endif
        }
    }
#endif
