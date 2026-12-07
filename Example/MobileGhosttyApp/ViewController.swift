import GhosttyTerminal
import GhosttyTheme
import ShellCraftKit
import UIKit

final class ViewController: UIViewController {
    private static let lightThemeKey = "SelectedTheme.light"
    private static let darkThemeKey = "SelectedTheme.dark"

    private lazy var terminalView = MobileExampleTerminalView(frame: .zero)
    private lazy var shellSession: ShellSession = .init(shell: defaultSandboxShell)
    private var terminalSession: InMemoryTerminalSession {
        #if DEBUG
            if testsCapturedTaps { return capturedTapSession }
        #endif
        return shellSession.terminalSession
    }
    private var isKeyboardVisible = false
    private lazy var keyboardOverlapConstraint = terminalView.bottomAnchor.constraint(
        lessThanOrEqualTo: view.bottomAnchor,
    )
    private lazy var controller: TerminalController = .init(
        theme: Self.savedTerminalTheme(),
    ) { builder in
        builder.withBackgroundOpacity(0)
        #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--ui-testing") {
                builder.withWindowPaddingX(TerminalGridAccessibilityView.padding)
                builder.withWindowPaddingY(TerminalGridAccessibilityView.padding)
                builder.withCustom("window-padding-balance", "false")
            }
        #endif
    }

    #if DEBUG
        private var gridAccessibility: TerminalGridAccessibilityView?
        private weak var scrollAccessibility: UIView?
        private var openedURLAccessibility: TerminalOpenedURLAccessibilityView?
        private var capturedTapAccessibility: TerminalCapturedTapAccessibilityView?
        private let testsCapturedTaps = ProcessInfo.processInfo.arguments.contains("--ui-testing-captured-taps")
        private lazy var capturedTapSession = InMemoryTerminalSession(write: { [weak self] data in
            DispatchQueue.main.async {
                self?.capturedTapAccessibility?.input.append(data)
            }
        }, resize: { _ in })
    #endif

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Terminal"
        view.isOpaque = true
        configureTerminalView()
        configureThemeMenu()
        applyBackgroundForCurrentAppearance()
        observeSoftwareKeyboard()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        activateTerminal()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        terminalView.fitToSize()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) else {
            return
        }
        controller.setTheme(Self.savedTerminalTheme())
        applyBackgroundForCurrentAppearance()
    }

    override func viewWillTransition(
        to size: CGSize,
        with coordinator: any UIViewControllerTransitionCoordinator,
    ) {
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate { [weak self] _ in
            self?.updateNavigationBarVisibility(animated: false)
        }
    }

    private func configureTerminalView() {
        terminalView.delegate = self
        terminalView.usesInlineTextSelection = !ProcessInfo.processInfo.arguments.contains("--no-inline-selection")
        terminalView.isAccessibilityElement = true
        terminalView.accessibilityIdentifier = "terminal.surface"
        terminalView.accessibilityLabel = "Terminal"
        terminalView.configuration = TerminalSurfaceOptions(
            backend: .inMemory(terminalSession),
        )
        terminalView.controller = controller
        terminalView.backgroundColor = .clear
        terminalView.isOpaque = false
        terminalView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(terminalView)

        // The keyboard layout guide is the bottom edge, but an iPad on iOS 18
        // settles it at the keyboard's own top and leaves the input accessory
        // bar out, so the bar covered the last rows and the prompt.
        // `keyboardOverlapConstraint` holds the edge above the frame the
        // keyboard notifications report, which includes the bar.
        let fillToKeyboard = terminalView.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor)
        fillToKeyboard.priority = .defaultHigh
        NSLayoutConstraint.activate([
            terminalView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            // The safe area, not the view edges: in landscape the sensor
            // housing and the rounded corners sit over the first and last
            // columns. The view's background fills the margins.
            terminalView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            terminalView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            terminalView.bottomAnchor.constraint(lessThanOrEqualTo: view.keyboardLayoutGuide.topAnchor),
            keyboardOverlapConstraint,
            fillToKeyboard,
        ])

        #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--ui-testing") {
                UIPasteboard.general.items = []
            }
            if ProcessInfo.processInfo.arguments.contains("--ui-testing-pasteboard") {
                UIPasteboard.general.string = "paste fixture"
            }
            if ProcessInfo.processInfo.arguments.contains("--ui-testing-touch-menu") {
                UIPasteboard.general.items = []
            }
            if ProcessInfo.processInfo.arguments.contains("--ui-testing") {
                let output = TerminalOutputAccessibilityView(
                    session: terminalSession,
                )
                let menus = UILabel(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
                menus.isAccessibilityElement = true
                menus.accessibilityIdentifier = "terminal.systemMenus"
                menus.accessibilityLabel = "System Menus"
                menus.accessibilityValue = "pending"
                menus.alpha = 0.01
                view.addSubview(menus)
                terminalView.onSystemMenuItems = { [weak menus, weak terminalView] items in
                    @MainActor
                    func availableActions(in elements: [UIMenuElement]) -> [String] {
                        elements.flatMap { element -> [String] in
                            if let menu = element as? UIMenu {
                                return availableActions(in: menu.children)
                            }
                            if let action = element as? UIAction,
                               action.attributes.isDisjoint(with: [.hidden, .disabled])
                            {
                                return [action.title]
                            }
                            if let command = element as? UICommand,
                               command.attributes.isDisjoint(with: [.hidden, .disabled]),
                               terminalView?.canPerformAction(command.action, withSender: command) == true
                            {
                                return [command.title]
                            }
                            return []
                        }
                    }
                    let actions = availableActions(in: items)
                    menus?.accessibilityValue = String(actions.count)
                    menus?.accessibilityLabel = actions.joined(separator: ", ")
                }
                let grid = TerminalGridAccessibilityView()
                gridAccessibility = grid
                grid.translatesAutoresizingMaskIntoConstraints = false
                view.addSubview(grid)
                output.translatesAutoresizingMaskIntoConstraints = false
                view.addSubview(output)
                let keys = TerminalKeyLogAccessibilityView()
                keys.translatesAutoresizingMaskIntoConstraints = false
                view.addSubview(keys)
                let scroll = TerminalScrollAccessibilityView(terminalView: terminalView)
                scrollAccessibility = scroll
                scroll.translatesAutoresizingMaskIntoConstraints = false
                view.addSubview(scroll)
                let openedURL = TerminalOpenedURLAccessibilityView()
                openedURLAccessibility = openedURL
                openedURL.translatesAutoresizingMaskIntoConstraints = false
                view.addSubview(openedURL)
                if testsCapturedTaps {
                    let capturedTap = TerminalCapturedTapAccessibilityView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
                    capturedTapAccessibility = capturedTap
                    view.addSubview(capturedTap)
                    terminalView.onCapturedTap = { [weak capturedTap] in
                        guard let capturedTap else { return false }
                        capturedTap.taps += 1
                        return capturedTap.taps == 1
                    }
                }
                if ProcessInfo.processInfo.arguments.contains("--ui-testing-scroll-anywhere") {
                    terminalView.configuration.scrollBehavior = .restsAnywhere
                }
                if ProcessInfo.processInfo.arguments.contains("--ui-testing-scroll-rows") {
                    terminalView.configuration.scrollBehavior = .rowAtATime
                }
                NSLayoutConstraint.activate([
                    openedURL.topAnchor.constraint(equalTo: view.topAnchor),
                    openedURL.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                    openedURL.widthAnchor.constraint(equalToConstant: 1),
                    openedURL.heightAnchor.constraint(equalToConstant: 1),
                    scroll.topAnchor.constraint(equalTo: view.topAnchor),
                    scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                    scroll.widthAnchor.constraint(equalToConstant: 1),
                    scroll.heightAnchor.constraint(equalToConstant: 1),
                    keys.topAnchor.constraint(equalTo: view.topAnchor),
                    keys.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                    keys.widthAnchor.constraint(equalToConstant: 1),
                    keys.heightAnchor.constraint(equalToConstant: 1),
                    output.topAnchor.constraint(equalTo: view.topAnchor),
                    output.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                    output.widthAnchor.constraint(equalToConstant: 1),
                    output.heightAnchor.constraint(equalToConstant: 1),
                    grid.topAnchor.constraint(equalTo: view.topAnchor),
                    grid.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                    grid.widthAnchor.constraint(equalToConstant: 1),
                    grid.heightAnchor.constraint(equalToConstant: 1),
                ])
            }
        #endif
    }

    // MARK: - Compact Height

    /// A landscape iPhone with the keyboard and the accessory bar up leaves
    /// one terminal row under the navigation bar, so the bar steps aside
    /// while the keyboard is up there and comes back with the theme menu
    /// when a tap on the terminal puts the keyboard away.
    private func observeSoftwareKeyboard() {
        let center = NotificationCenter.default
        center.addObserver(
            self,
            selector: #selector(keyboardWillShow),
            name: UIResponder.keyboardWillShowNotification,
            object: nil,
        )
        center.addObserver(
            self,
            selector: #selector(keyboardWillHide),
            name: UIResponder.keyboardWillHideNotification,
            object: nil,
        )
        center.addObserver(
            self,
            selector: #selector(keyboardWillChangeFrame),
            name: UIResponder.keyboardWillChangeFrameNotification,
            object: nil,
        )
    }

    /// The reported frame includes the input accessory bar. A floating
    /// keyboard, or one going away, leaves the edge to the layout guide.
    @objc private func keyboardWillChangeFrame(_ notification: Notification) {
        guard let end = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
              let screen = view.window?.windowScene?.screen
        else { return }
        let keyboard = view.convert(end, from: screen.coordinateSpace)
        let docked = keyboard.minX <= view.bounds.minX && keyboard.maxX >= view.bounds.maxX
        keyboardOverlapConstraint.constant = docked ? min(0, keyboard.minY - view.bounds.maxY) : 0
    }

    @objc private func keyboardWillShow() {
        isKeyboardVisible = true
        updateNavigationBarVisibility(animated: true)
    }

    @objc private func keyboardWillHide() {
        isKeyboardVisible = false
        updateNavigationBarVisibility(animated: true)
    }

    private func updateNavigationBarVisibility(animated: Bool) {
        guard let navigationController else { return }
        let hidden = isKeyboardVisible && view.window?.traitCollection.verticalSizeClass == .compact
        guard navigationController.isNavigationBarHidden != hidden else { return }
        navigationController.setNavigationBarHidden(hidden, animated: animated)
    }

    private func activateTerminal() {
        #if DEBUG
            if testsCapturedTaps {
                terminalView.becomeFirstResponder()
                terminalSession.receive("\u{1B}[2J\u{1B}[H\u{1B}[?1003h\u{1B}[?1006hcaptured tap fixture")
                return
            }
            if ProcessInfo.processInfo.arguments.contains("--ui-testing-link-fixture") {
                terminalView.becomeFirstResponder()
                let text = "\u{1B}[2J\u{1B}[H"
                    + "https://example.com/tap\r\n"
                    + "\u{1B}]8;;https://example.com/osc8\u{1B}\\open-here\u{1B}]8;;\u{1B}\\\r\n"
                    + "\u{1B}]8;;mailto:test@example.com\u{1B}\\mail-link\u{1B}]8;;\u{1B}\\\r\n"
                    + "alpha beta gamma\r\n"
                shellSession.terminalSession.receive(text)
                return
            }
            if ProcessInfo.processInfo.arguments.contains("--ui-testing-hidden-selection") {
                var text = "\u{1B}[2J\u{1B}[H" + String(repeating: "touch-copy-ready\r\n", count: 80)
                if ProcessInfo.processInfo.arguments.contains("--ui-testing-mouse-capture") {
                    text += "\u{1B}[?1000h\u{1B}[?1006h"
                }
                shellSession.terminalSession.receive(text)
                return
            }
        #endif
        terminalView.becomeFirstResponder()
        shellSession.start()
        #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--ui-testing-copy-fixture") {
                shellSession.terminalSession.sendInput(Data("clear\recho touch-copy-ready\r".utf8))
            }
            if ProcessInfo.processInfo.arguments.contains("--ui-testing-history-fixture") {
                let commands = (0 ..< 45).map { String(format: "echo history-%03d left middle right\r", $0) }
                shellSession.terminalSession.sendInput(Data(("clear\r" + commands.joined()).utf8))
                let prefix = "--ui-testing-rest-rows="
                if let rows = ProcessInfo.processInfo.arguments.lazy
                    .compactMap({ $0.hasPrefix(prefix) ? Double($0.dropFirst(prefix.count)) : nil }).first
                {
                    restScrollOnceHistoryIsOut(rows: rows)
                }
            }
        #endif
    }

    #if DEBUG
        /// Moves the scroll view that carries a one-finger scroll `rows`
        /// rows into the scrollback once the history fixture has been out
        /// for half a second, and says so in the scroll element's label:
        /// what a finger does, to the point, where a synthesized drag lands
        /// anywhere within half a row.
        private func restScrollOnceHistoryIsOut(rows: Double) {
            Task { @MainActor [weak self] in
                var outSince: Date?
                while true {
                    try? await Task.sleep(for: .milliseconds(100))
                    guard let self else { return }
                    guard shellSession.terminalSession.readViewportText()?
                        .contains("history-044 left middle right") == true,
                        let cell = gridAccessibility?.cellSize?.height,
                        let driver = terminalView.subviews.lazy.compactMap({ $0 as? UIScrollView }).first
                    else { continue }
                    let since = outSince ?? Date()
                    outSince = since
                    guard Date().timeIntervalSince(since) >= 0.5 else { continue }
                    let bottom = driver.contentSize.height - driver.bounds.height
                    driver.contentOffset.y = bottom - rows * cell
                    scrollAccessibility?.accessibilityLabel = "Terminal Scroll Rested"
                    return
                }
            }
        }
    #endif

    // MARK: - Persistence

    private static func savedTerminalTheme() -> TerminalTheme {
        let lightConfig = savedThemeDefinition(forKey: lightThemeKey)?
            .toTerminalConfiguration() ?? .alabaster
        let darkConfig = savedThemeDefinition(forKey: darkThemeKey)?
            .toTerminalConfiguration() ?? .afterglow
        return TerminalTheme(light: lightConfig, dark: darkConfig)
    }

    private static func savedThemeDefinition(
        forKey key: String,
    ) -> GhosttyThemeDefinition? {
        guard let name = UserDefaults.standard.string(forKey: key) else {
            return nil
        }
        return GhosttyThemeCatalog.theme(named: name)
    }

    private var isDarkMode: Bool {
        traitCollection.userInterfaceStyle == .dark
    }

    private func saveTheme(_ theme: GhosttyThemeDefinition) {
        let key = isDarkMode ? Self.darkThemeKey : Self.lightThemeKey
        UserDefaults.standard.set(theme.name, forKey: key)
    }

    private func applyBackgroundForCurrentAppearance() {
        let key = isDarkMode ? Self.darkThemeKey : Self.lightThemeKey
        // Backgrounds of the `.afterglow` / `.alabaster` fallbacks in savedTerminalTheme().
        let defaultBackground = isDarkMode ? "212121" : "F7F7F7"
        // Foregrounds of the same fallbacks.
        let defaultForeground = isDarkMode ? "D0D0D0" : "000000"
        let theme = Self.savedThemeDefinition(forKey: key)
        if let bgColor = UIColor(hexString: theme?.background ?? defaultBackground) {
            view.backgroundColor = bgColor
        }
        // A dark theme picked in light mode (or the reverse) puts the
        // system-colored title on a background of the opposite shade, so
        // the bar takes the theme's foreground instead.
        let foreground = UIColor(hexString: theme?.foreground ?? defaultForeground) ?? .label
        let appearance = UINavigationBarAppearance()
        appearance.configureWithTransparentBackground()
        appearance.titleTextAttributes = [.foregroundColor: foreground]
        navigationItem.standardAppearance = appearance
        navigationItem.scrollEdgeAppearance = appearance
        navigationItem.compactAppearance = appearance
        navigationItem.rightBarButtonItem?.tintColor = foreground
    }

    // MARK: - Theme Menu

    private func configureThemeMenu() {
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "paintpalette"),
            menu: buildThemeMenu(),
        )
        navigationItem.rightBarButtonItem?.accessibilityIdentifier = "terminal.themeButton"
    }

    private func buildThemeMenu() -> UIMenu {
        let popular = buildSubmenu(
            title: "Popular",
            themes: [
                "Dracula", "Catppuccin Mocha", "Catppuccin Latte",
                "Nord", "Solarized Dark", "Solarized Light",
                "Gruvbox Dark", "Gruvbox Light", "Tokyo Night",
                "One Half Dark", "One Half Light", "Rose Pine",
                "Monokai Pro", "GitHub Dark", "GitHub Light",
            ],
        )

        let dark = UIMenu(
            title: "Dark",
            image: UIImage(systemName: "moon.fill"),
            children: alphabeticalSubmenus(
                themes: GhosttyThemeCatalog.allThemes.filter(\.isDark),
            ),
        )

        let light = UIMenu(
            title: "Light",
            image: UIImage(systemName: "sun.max.fill"),
            children: alphabeticalSubmenus(
                themes: GhosttyThemeCatalog.allThemes.filter { !$0.isDark },
            ),
        )

        return UIMenu(title: "Theme", children: [popular, dark, light])
    }

    private func buildSubmenu(
        title: String,
        themes names: [String],
    ) -> UIMenu {
        let actions = names.compactMap { name -> UIAction? in
            guard let theme = GhosttyThemeCatalog.theme(named: name) else {
                return nil
            }
            return themeAction(for: theme)
        }
        return UIMenu(
            title: title,
            image: UIImage(systemName: "star.fill"),
            children: actions,
        )
    }

    private func alphabeticalSubmenus(
        themes: [GhosttyThemeDefinition],
    ) -> [UIMenu] {
        var grouped: [String: [GhosttyThemeDefinition]] = [:]
        for theme in themes {
            let letter = String(theme.name.prefix(1)).uppercased()
            let key = letter.first?.isLetter == true ? letter : "#"
            grouped[key, default: []].append(theme)
        }

        return grouped.sorted { $0.key < $1.key }.map { key, themes in
            UIMenu(
                title: key,
                children: themes.map { themeAction(for: $0) },
            )
        }
    }

    private func themeAction(for theme: GhosttyThemeDefinition) -> UIAction {
        UIAction(title: theme.name) { [weak self] _ in
            self?.applyTheme(theme)
        }
    }

    private func applyTheme(_ theme: GhosttyThemeDefinition) {
        saveTheme(theme)
        controller.setTheme(Self.savedTerminalTheme())
        applyBackgroundForCurrentAppearance()
    }
}

#if DEBUG
    private final class TerminalCapturedTapAccessibilityView: UIView {
        var taps = 0
        var input = Data()

        override init(frame: CGRect) {
            super.init(frame: frame)
            isAccessibilityElement = true
            accessibilityTraits = .staticText
            accessibilityIdentifier = "terminal.capturedTap"
            accessibilityLabel = "Captured Tap"
            isUserInteractionEnabled = false
            alpha = 0.01
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override var accessibilityValue: String? {
            get {
                let bytes = String(decoding: input, as: UTF8.self)
                return "\(taps):\(bytes.replacingOccurrences(of: "\u{1B}", with: "ESC"))"
            }
            set {}
        }
    }

    private final class TerminalGridAccessibilityView: UIView {
        static let padding = 2
        var cellSize: CGSize?

        init() {
            super.init(frame: .zero)
            isAccessibilityElement = true
            accessibilityTraits = .staticText
            accessibilityIdentifier = "terminal.grid"
            accessibilityLabel = "Terminal Grid"
            isUserInteractionEnabled = false
            alpha = 0.01
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override var accessibilityValue: String? {
            get {
                guard let cellSize else { return "" }
                return "cell=\(cellSize.width),\(cellSize.height) padding=\(Self.padding)"
            }
            set {}
        }
    }

    /// The key events the view last handed to the surface, from the
    /// library's debug log (`surface key action=press keycode=… mods=0x…`):
    /// what a hardware chord became, before the encoder, for tests that
    /// check a chord reached the terminal at all.
    private final class TerminalKeyLogAccessibilityView: UIView {
        override init(frame: CGRect) {
            super.init(frame: frame)
            isAccessibilityElement = true
            accessibilityIdentifier = "terminal.keyLog"
            accessibilityLabel = "Terminal Key Log"
            isUserInteractionEnabled = false
            alpha = 0.01
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override var accessibilityValue: String? {
            get { UITestKeyLog.shared.lines.joined(separator: "\n") }
            set {}
        }
    }

    /// Where the scroll view that carries a one-finger scroll stands, in
    /// points: the viewport's place by the pixel, which the session's text
    /// cannot say.
    private final class TerminalScrollAccessibilityView: UIView {
        private weak var terminalView: UIView?

        init(terminalView: UIView) {
            self.terminalView = terminalView
            super.init(frame: .zero)
            isAccessibilityElement = true
            accessibilityTraits = .staticText
            accessibilityIdentifier = "terminal.scroll"
            accessibilityLabel = "Terminal Scroll"
            isUserInteractionEnabled = false
            alpha = 0.01
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override var accessibilityValue: String? {
            get {
                let driver = terminalView?.subviews.lazy.compactMap { $0 as? UIScrollView }.first
                return driver.map { String(format: "%.3f", Double($0.contentOffset.y)) } ?? ""
            }
            set {}
        }
    }

    private final class TerminalOutputAccessibilityView: UIView {
        private let session: InMemoryTerminalSession

        init(session: InMemoryTerminalSession) {
            self.session = session
            super.init(frame: .zero)
            isAccessibilityElement = true
            accessibilityIdentifier = "terminal.output"
            accessibilityLabel = "Terminal Output"
            isUserInteractionEnabled = false
            alpha = 0.01
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override var accessibilityValue: String? {
            get { session.readViewportText() }
            set {}
        }
    }

    private final class TerminalOpenedURLAccessibilityView: UIView {
        var urls: [String] = []

        override init(frame: CGRect) {
            super.init(frame: frame)
            isAccessibilityElement = true
            accessibilityTraits = .staticText
            accessibilityIdentifier = "terminal.openedURL"
            accessibilityLabel = "Terminal Opened URLs"
            isUserInteractionEnabled = false
            alpha = 0.01
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override var accessibilityValue: String? {
            get { urls.joined(separator: "\n") }
            set {}
        }
    }
#endif

// MARK: - Terminal Callbacks

extension ViewController:
    TerminalSurfaceTitleDelegate,
    TerminalSurfaceCloseDelegate,
    TerminalSurfaceGridResizeDelegate,
    TerminalSurfaceOpenURLHandlingDelegate
{
    func terminalShouldHandleOpenURL(_ url: String, kind _: TerminalOpenURLKind) -> Bool {
        #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--ui-testing-open-url") {
                openedURLAccessibility?.urls.append(url)
                return !ProcessInfo.processInfo.arguments.contains("--ui-testing-decline-open-url")
            }
            if ProcessInfo.processInfo.arguments.contains("--ui-testing") {
                return false
            }
        #endif
        guard let parsed = URL(string: url),
              let scheme = parsed.scheme?.lowercased(),
              scheme == "http" || scheme == "https"
        else { return false }
        UIApplication.shared.open(parsed)
        return true
    }
    func terminalDidResize(_ size: TerminalGridMetrics) {
        #if DEBUG
            let scale = terminalView.traitCollection.displayScale
            gridAccessibility?.cellSize = CGSize(
                width: CGFloat(size.cellWidthPixels) / scale,
                height: CGFloat(size.cellHeightPixels) / scale,
            )
        #endif
    }

    func terminalDidChangeTitle(_ title: String) {
        self.title = title
    }

    func terminalDidClose(processAlive _: Bool) {
        ApplicationExitController.requestExit()
    }
}

// MARK: - UIColor Hex

private extension UIColor {
    convenience init?(hexString: String) {
        let hex = hexString.hasPrefix("#") ? String(hexString.dropFirst()) : hexString
        guard hex.count == 6,
              let r = UInt8(hex.prefix(2), radix: 16),
              let g = UInt8(hex.dropFirst(2).prefix(2), radix: 16),
              let b = UInt8(hex.dropFirst(4).prefix(2), radix: 16)
        else { return nil }
        self.init(
            red: CGFloat(r) / 255,
            green: CGFloat(g) / 255,
            blue: CGFloat(b) / 255,
            alpha: 1,
        )
    }
}

/// Demonstrates the independent subclass hooks without changing the default menu.
private final class MobileExampleTerminalView: TerminalView {
    override func openWebLinkFromTap(at point: CGPoint) -> Bool {
        #if DEBUG
            if isMouseCaptured, let onCapturedTap {
                return onCapturedTap()
            }
            if ProcessInfo.processInfo.arguments.contains("--ui-testing-no-web-links-on-tap") {
                return false
            }
        #endif
        return super.openWebLinkFromTap(at: point)
    }

    #if DEBUG
        var onSystemMenuItems: (([UIMenuElement]) -> Void)?
        var onCapturedTap: (() -> Bool)?

        private var showsTestMenuItems: Bool {
            ProcessInfo.processInfo.arguments.contains("--ui-testing-touch-menu")
                || ProcessInfo.processInfo.arguments.contains("--ui-testing-host-menu")
        }
    #endif

    override func touchMenuItems(for context: TerminalTouchMenuContext) -> [UIMenuElement] {
        var items = super.touchMenuItems(for: context)
        #if DEBUG
            onSystemMenuItems?(context.systemMenuItems)
            if showsTestMenuItems {
                items.append(UIAction(title: "Host Action") { [weak self] _ in
                    self?.accessibilityValue = "host:none"
                })
            }
        #endif
        return items
    }

    override func touchSelectionMenuItems(for context: TerminalTouchSelectionMenuContext) -> [UIMenuElement] {
        var items = super.touchSelectionMenuItems(for: context)
        #if DEBUG
            onSystemMenuItems?(context.systemMenuItems)
            #if !targetEnvironment(macCatalyst)
                if ProcessInfo.processInfo.arguments.contains("--ui-testing-key-commands") {
                    for (title, input, modifiers) in [
                        ("Send Control A", "a", UIKeyModifierFlags.control),
                        ("Send Escape", UIKeyCommand.inputEscape, UIKeyModifierFlags()),
                    ] {
                        items.append(UIAction(title: title) { [weak self] _ in
                            guard let self, let command = keyCommands?.first(where: {
                                $0.input == input && $0.modifierFlags == modifiers
                            }), let action = command.action else { return }
                            UIApplication.shared.sendAction(action, to: self, from: command, for: nil)
                        })
                    }
                }
                if ProcessInfo.processInfo.arguments.contains("--ui-testing-public-copy") {
                    items.insert(UIAction(title: "Send Key") { [weak self] _ in
                        guard let self else { return }
                        UIPasteboard.general.items = []
                        accessibilityValue = nil
                        if ProcessInfo.processInfo.arguments.contains("--ui-testing-sticky-copy") {
                            toggleStickyModifier(.command)
                            _ = sendKey(.c)
                        } else {
                            _ = sendKey(.c, modifiers: .super_)
                        }
                    }, at: 0)
                }
            #endif
            if showsTestMenuItems {
                items.append(UIAction(title: "Inspect Selection") { [weak self] _ in
                    self?.accessibilityValue = "host:" + context.selectedText
                })
            }
        #endif
        return items
    }
}
