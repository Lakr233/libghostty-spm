//
//  UITerminalView+TouchMenu.swift
//  libghostty-spm
//

#if canImport(UIKit)
    import CoreGraphics
    import Foundation
    import GhosttyKit
    import UIKit

    /// Context for the terminal menu when no text is selected.
    public struct TerminalTouchMenuContext {
        /// Location in the terminal view's coordinate space.
        public let sourcePoint: CGPoint
        /// System-provided menu elements, included in the default menu items.
        public let systemMenuItems: [UIMenuElement]

        public init(sourcePoint: CGPoint, systemMenuItems: [UIMenuElement] = []) {
            self.sourcePoint = sourcePoint
            self.systemMenuItems = systemMenuItems
        }
    }

    /// Context for the terminal menu while text is selected.
    public struct TerminalTouchSelectionMenuContext {
        /// Location in the terminal view's coordinate space.
        public let sourcePoint: CGPoint
        /// A snapshot of the selected terminal text when the menu is built.
        public let selectedText: String
        /// System-provided menu elements, included in the default menu items.
        public let systemMenuItems: [UIMenuElement]

        public init(sourcePoint: CGPoint, selectedText: String, systemMenuItems: [UIMenuElement] = []) {
            self.sourcePoint = sourcePoint
            self.selectedText = selectedText
            self.systemMenuItems = systemMenuItems
        }
    }

    extension UITerminalView {
        var isTouchMenuVisible: Bool {
            if #available(iOS 16.0, *) {
                return touchSelection.menuVisible
            }
            return UIMenuController.shared.isMenuVisible
        }

        func dismissEditMenu() {
            if #available(iOS 16.0, *) {
                selectionEditMenuInteraction.dismissMenu()
            } else {
                UIMenuController.shared.hideMenu()
            }
        }

        func presentTouchMenu(at point: CGPoint) {
            guard surface != nil else { return }
            stopMomentumScrolling(settle: .none)
            let point = settleScrollNow(keeping: point)
            touchSelection.menuPoint = point
            presentTouchEditMenu(identifier: "terminal.touchMenu", at: point)
        }

        func presentTouchSelectionMenu(at point: CGPoint) {
            guard touchSelection.active != nil else { return }
            let clamped = CGPoint(
                x: min(bounds.maxX, max(0, point.x)),
                y: min(bounds.maxY, max(0, point.y)),
            )
            presentTouchEditMenu(identifier: "terminal.touchSelection", at: clamped)
        }

        private func presentTouchEditMenu(identifier: String, at point: CGPoint) {
            if #available(iOS 16.0, *) {
                selectionEditMenuInteraction.presentEditMenu(
                    with: UIEditMenuConfiguration(identifier: identifier as NSString, sourcePoint: point),
                )
            } else {
                presentLegacyTouchMenu(at: point)
            }
        }

        func touchSelectionMenu(at point: CGPoint, suggestedActions: [UIMenuElement]) -> UIMenu {
            let systemMenuItems = systemAutoFillMenus(in: suggestedActions)
            let items: [UIMenuElement] = if let text = touchSelection.active?.text {
                touchSelectionMenuItems(
                    for: TerminalTouchSelectionMenuContext(
                        sourcePoint: point, selectedText: text, systemMenuItems: systemMenuItems,
                    ),
                )
            } else {
                touchMenuItems(
                    for: TerminalTouchMenuContext(sourcePoint: point, systemMenuItems: systemMenuItems),
                )
            }
            return UIMenu(children: items)
        }

        func defaultTouchMenuItems(at point: CGPoint, selecting: Bool) -> [UIMenuElement] {
            let paste = UIAction(
                title: String(localized: "Paste", bundle: .ghosttyTerminal),
                image: UIImage(systemName: "doc.on.clipboard"),
                identifier: UIAction.Identifier("terminal.paste"),
            ) { [weak self] _ in
                self?.pasteFromPasteboard()
            }
            let select = UIAction(
                title: String(localized: "Select", bundle: .ghosttyTerminal),
                image: UIImage(systemName: "selection.pin.in.out"),
                identifier: UIAction.Identifier("terminal.select"),
            ) { [weak self] _ in
                self?.touchSelection.pendingAction = { [weak self] in
                    self?.beginTouchSelection(at: point, selectAll: false)
                }
            }
            let selectAll = UIAction(
                title: String(localized: "Select All", bundle: .ghosttyTerminal),
                image: UIImage(systemName: "character.textbox"),
                identifier: UIAction.Identifier("terminal.selectAll"),
            ) { [weak self] _ in
                self?.touchSelection.pendingAction = { [weak self] in
                    self?.beginTouchSelection(at: point, selectAll: true)
                }
            }
            let copy = UIAction(
                title: String(localized: "Copy", bundle: .ghosttyTerminal),
                image: UIImage(systemName: "doc.on.doc"),
                identifier: UIAction.Identifier("terminal.copy"),
            ) { [weak self] _ in
                _ = self?.copyTouchSelection()
            }
            let linkPoint: CGPoint? = if selecting {
                if let before = touchSelection.viewportBeforeSelection, before.offset != touchViewportOffset {
                    nil
                } else {
                    touchSelection.menuPoint ?? point
                }
            } else {
                point
            }
            let linkItems: [UIMenuElement] = if let linkPoint, touchLinkExists(at: linkPoint) {
                [UIAction(
                    title: String(localized: "Open Link", bundle: .ghosttyTerminal),
                    image: UIImage(systemName: "safari"),
                    identifier: UIAction.Identifier("terminal.openLink"),
                ) { [weak self] _ in
                    guard let self, let surface else { return }
                    sendCommandClick(at: linkPoint, mods: .super_, on: surface)
                    dismissTouchSelection()
                }]
            } else {
                []
            }
            let pasteItems: [UIMenuElement] = TerminalPasteboardContent.hasContent() ? [paste] : []
            return linkItems + (selecting ? [copy] + pasteItems + [selectAll] : pasteItems + [select, selectAll])
        }

        private func systemAutoFillMenus(in elements: [UIMenuElement]) -> [UIMenuElement] {
            guard #available(iOS 17.0, *) else { return [] }
            return elements.flatMap { element -> [UIMenuElement] in
                guard let menu = element as? UIMenu else { return [] }
                if menu.identifier == .autoFill { return [menu] }
                return systemAutoFillMenus(in: menu.children)
            }
        }

        func touchMenuTargetRect(at point: CGPoint) -> CGRect {
            if let rect = touchSelection.active?.overlay.menuAvoidanceRect, !rect.isEmpty {
                return rect
            }
            return CGRect(origin: point, size: CGSize(width: 1, height: 1))
        }

        private func presentLegacyTouchMenu(at point: CGPoint) {
            if !isFirstResponder {
                if touchSelection.menuResponder == nil {
                    let responder = TerminalTouchMenuResponder(frame: .zero)
                    addSubview(responder)
                    touchSelection.menuResponder = responder
                }
                touchSelection.menuResponder?.becomeFirstResponder()
            }
            let menu = UIMenuController.shared
            menu.menuItems = nil
            menu.showMenu(from: self, rect: touchMenuTargetRect(at: point))
            menu.update()
        }

        // MARK: - Touch Links

        func touchLinkExists(at point: CGPoint) -> Bool {
            guard let surface, !surface.isMouseCaptured else { return false }
            return hoveringLink(at: point, mods: .super_, on: surface) { $0.found }
        }

        func sendCommandClick(at point: CGPoint, mods: TerminalInputModifiers, on surface: TerminalSurface) {
            hoveringLink(at: point, mods: mods, on: surface) { _ in
                surface.sendMouseButton(state: GHOSTTY_MOUSE_PRESS, button: GHOSTTY_MOUSE_LEFT, modifiers: mods)
                surface.sendMouseButton(state: GHOSTTY_MOUSE_RELEASE, button: GHOSTTY_MOUSE_LEFT, modifiers: mods)
            }
        }

        func openWebLink(at point: CGPoint, on surface: TerminalSurface) -> Bool {
            hoveringLink(at: point, mods: .super_, on: surface) { link in
                guard let url = link.url,
                      url.range(of: "^https?://", options: [.regularExpression, .caseInsensitive]) != nil
                else { return false }
                surface.sendMouseButton(state: GHOSTTY_MOUSE_PRESS, button: GHOSTTY_MOUSE_LEFT, modifiers: .super_)
                surface.sendMouseButton(state: GHOSTTY_MOUSE_RELEASE, button: GHOSTTY_MOUSE_LEFT, modifiers: .super_)
                return core.bridge.linkProbe?.opened == true
            }
        }

        /// Move pointer off-view then onto `point` so Ghostty's link detector sees a cell transition.
        private func hoveringLink<Result>(
            at point: CGPoint,
            mods: TerminalInputModifiers,
            on surface: TerminalSurface,
            _ body: (TerminalLinkProbe) -> Result,
        ) -> Result {
            let sent = surfacePoint(point)
            surface.sendMousePos(x: -1, y: -1, mods: GHOSTTY_MODS_NONE)
            core.bridge.linkProbe = TerminalLinkProbe()
            defer {
                surface.sendMousePos(x: -1, y: -1, mods: GHOSTTY_MODS_NONE)
                core.bridge.linkProbe = nil
            }
            surface.sendMousePos(x: Double(sent.x), y: Double(sent.y), modifiers: mods)
            return body(core.bridge.linkProbe!)
        }
    }

    private final class TerminalTouchMenuResponder: UIView {
        override var canBecomeFirstResponder: Bool { true }
    }

    @available(iOS 16.0, *)
    extension UITerminalView: @preconcurrency UIEditMenuInteractionDelegate {
        public func editMenuInteraction(
            _: UIEditMenuInteraction,
            willPresentMenuFor _: UIEditMenuConfiguration,
            animator _: any UIEditMenuInteractionAnimating,
        ) {
            touchSelection.menuVisible = true
        }

        public func editMenuInteraction(
            _: UIEditMenuInteraction,
            willDismissMenuFor _: UIEditMenuConfiguration,
            animator: any UIEditMenuInteractionAnimating,
        ) {
            touchSelection.menuVisible = false
            guard let action = touchSelection.pendingAction else { return }
            touchSelection.pendingAction = nil
            animator.addCompletion(action)
        }

        public func editMenuInteraction(
            _: UIEditMenuInteraction,
            targetRectFor configuration: UIEditMenuConfiguration,
        ) -> CGRect {
            touchMenuTargetRect(at: configuration.sourcePoint)
        }

        public func editMenuInteraction(
            _: UIEditMenuInteraction,
            menuFor configuration: UIEditMenuConfiguration,
            suggestedActions: [UIMenuElement],
        ) -> UIMenu? {
            if configuration.identifier as? String == "terminal.touchMenu"
                || configuration.identifier as? String == "terminal.touchSelection"
            {
                return touchSelectionMenu(at: configuration.sourcePoint, suggestedActions: suggestedActions)
            }
            return UIMenu(children: suggestedActions)
        }
    }
#endif
