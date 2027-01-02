//
//  TerminalController.swift
//  libghostty-spm
//
//  Created by Lakr233 on 2026/3/16.
//

import Foundation
import GhosttyKit

/// Manages the Ghostty app lifecycle, configuration loading, and surface creation.
///
/// Single source of truth for terminal configuration (base config, per-session
/// overrides, theme colors, and active color scheme).
@MainActor
public final class TerminalController {
    struct PreparedConfig {
        let rawValue: ghostty_config_t
        let managedConfigURL: URL?
        let renderedContents: String
    }

    struct ConfigurationIssue: Error, CustomStringConvertible {
        let description: String
    }

    public enum ConfigSource: Sendable, Hashable {
        case none
        case file(String)
        case generated(String)
    }

    public static let shared = TerminalController()

    static let defaultRenderedConfig = TerminalConfiguration.default.rendered
    private static var runtimeInitialized = false
    // Ghostty retains the argv slice globally, even when its length is zero.
    private static let runtimeArguments: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?> = {
        let arguments = UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>.allocate(capacity: 1)
        arguments.initialize(to: nil)
        return arguments
    }()

    nonisolated(unsafe) var app: ghostty_app_t?
    nonisolated(unsafe) var config: ghostty_config_t?
    var retainedBridges: [TerminalCallbackBridge] = []
    var managedConfigURL: URL?

    public internal(set) var currentConfigSource: ConfigSource
    public internal(set) var renderedConfig: String = TerminalController.defaultRenderedConfig
    public internal(set) var lastConfigurationIssue: String?

    struct WakeupObserver {
        let shouldProcess: () -> Bool
        let onWakeup: () -> Void
    }

    private var wakeupObservers: [ObjectIdentifier: WakeupObserver] = [:]
    nonisolated let wakeupGate = TerminalWakeupGate()

    func addWakeupObserver(
        _ key: ObjectIdentifier,
        shouldProcess: @escaping () -> Bool,
        onWakeup: @escaping () -> Void,
    ) {
        wakeupObservers[key] = WakeupObserver(shouldProcess: shouldProcess, onWakeup: onWakeup)
    }

    func removeWakeupObserver(_ key: ObjectIdentifier) {
        wakeupObservers.removeValue(forKey: key)
    }

    private(set) var configObservers: [ObjectIdentifier: () -> Void] = [:]

    func addConfigObserver(_ key: ObjectIdentifier, onChange: @escaping () -> Void) {
        configObservers[key] = onChange
    }

    func removeConfigObserver(_ key: ObjectIdentifier) {
        configObservers.removeValue(forKey: key)
    }

    // MARK: - Config Resolution State

    /// Base config before theme/colorScheme overrides; `.none` if init fell back from a rejected file.
    var baseConfigSource: ConfigSource = .none
    var baseConfigTemplate: String = ""

    /// Per-session configuration overrides (e.g. font size changes).
    public private(set) var terminalConfiguration: TerminalConfiguration

    /// Color theme (light + dark variants).
    public private(set) var theme: TerminalTheme

    /// The currently active color scheme.
    public private(set) var effectiveColorScheme: TerminalColorScheme = .light

    /// Suppresses soft `GHOSTTY_ACTION_RELOAD_CONFIG` callbacks while `setColorScheme`
    /// is updating runtime color schemes immediately before a single `ghostty_app_update_config`.
    var suppressReloadConfigAction = false

    /// The effective config's `background`.
    public internal(set) var backgroundColor = TerminalColor(red: 0x28, green: 0x2C, blue: 0x34)

    /// Effective `font-size` read back from Ghostty (resolving config file, default, and OS fallback).
    var configuredFontSize: Float = 0

    // MARK: - Initializers

    /// Creates a controller with the default terminal configuration.
    public convenience init() {
        self.init(configuration: .default)
    }

    /// Creates a controller with a fully custom configuration.
    public convenience init(
        configuration: TerminalConfiguration,
        theme: TerminalTheme = .default,
    ) {
        self.init(
            configSource: .generated(configuration.rendered),
            theme: theme,
        )
    }

    /// Creates a controller by composing additional commands on top of the default configuration.
    public convenience init(
        theme: TerminalTheme = .default,
        configure: (inout TerminalConfiguration.Builder) -> Void,
    ) {
        self.init(
            configuration: TerminalConfiguration(
                startingFrom: .default,
                configure: configure,
            ),
            theme: theme,
        )
    }

    /// Creates a controller that loads its configuration from a file.
    public convenience init(
        configFilePath: String?,
        theme: TerminalTheme = .default,
    ) {
        self.init(configSource: configFilePath.map(ConfigSource.file) ?? .none, theme: theme)
    }

    /// Low-level initialiser for full control over the config source.
    public init(
        configSource: ConfigSource = .none,
        theme: TerminalTheme = .default,
        terminalConfiguration: TerminalConfiguration = .init(),
    ) {
        Self.initializeRuntimeIfNeeded()

        self.theme = theme
        self.terminalConfiguration = terminalConfiguration
        currentConfigSource = configSource

        // Validate base config before layering theme/overrides on top.
        applyInitialConfig(source: configSource)
        baseConfigSource = currentConfigSource
        baseConfigTemplate = renderedConfig
        let baseIssue = lastConfigurationIssue

        reconfigure()
        // Keep a rejected base config issue visible after the theme pass succeeds.
        if let baseIssue {
            lastConfigurationIssue = baseIssue
        }
        createApp()
    }

    // MARK: - Color Scheme

    /// Updates the active color scheme and reconfigures the terminal.
    public func setColorScheme(_ scheme: TerminalColorScheme) {
        setColorScheme(scheme, willChange: nil)
    }

    @discardableResult
    func setColorScheme(
        _ scheme: TerminalColorScheme,
        willChange: (() -> Void)?,
    ) -> Bool {
        guard scheme != effectiveColorScheme else {
            syncRuntimeColorScheme(scheme, suppressReload: false)
            return false
        }

        let resolved = resolveEffectiveConfig(colorScheme: scheme)
        return applyResolvedConfig(
            resolved,
            willChange: willChange,
            applyState: { effectiveColorScheme = scheme },
            beforeRuntimeUpdate: { [self] in
                syncRuntimeColorScheme(scheme, suppressReload: true)
            },
            forceRuntimeUpdateIfUnchanged: true,
        )
    }

    /// Pushes `scheme` to both the Ghostty app (for future surfaces) and all currently
    /// attached surfaces (for live `CSI ?996n` / mode-2031 reporting).
    func syncRuntimeColorScheme(_ scheme: TerminalColorScheme, suppressReload: Bool) {
        let previousSuppress = suppressReloadConfigAction
        if suppressReload {
            suppressReloadConfigAction = true
        }
        defer {
            suppressReloadConfigAction = previousSuppress
        }

        let ghosttyScheme = scheme.ghosttyValue
        if let app {
            ghostty_app_set_color_scheme(app, ghosttyScheme)
        }
        for bridge in retainedBridges {
            if let rawSurface = bridge.rawSurface {
                ghostty_surface_set_color_scheme(rawSurface, ghosttyScheme)
            }
        }
    }

    /// Handles Ghostty's `GHOSTTY_ACTION_RELOAD_CONFIG` soft reload request (emitted by
    /// `ghostty_app_set_color_scheme` and `ghostty_surface_set_color_scheme`) so
    /// conditional-state changes reach `Termio`.
    func handleReloadConfigAction(target: ghostty_target_s, soft: Bool) -> Bool {
        guard soft, !suppressReloadConfigAction, let config else { return false }
        switch target.tag {
        case GHOSTTY_TARGET_APP:
            guard let app else { return false }
            ghostty_app_update_config(app, config)
            return true
        case GHOSTTY_TARGET_SURFACE:
            guard let surface = target.target.surface else { return false }
            ghostty_surface_update_config(surface, config)
            return true
        default:
            return false
        }
    }

    // MARK: - Theme

    /// Updates the theme and reconfigures the terminal.
    @discardableResult
    public func setTheme(_ theme: TerminalTheme) -> Bool {
        setTheme(theme, willChange: nil)
    }

    @discardableResult
    func setTheme(
        _ theme: TerminalTheme,
        willChange: (() -> Void)?,
    ) -> Bool {
        guard theme != self.theme else { return false }
        let resolved = resolveEffectiveConfig(theme: theme)
        return applyResolvedConfig(
            resolved,
            willChange: willChange,
            applyState: { self.theme = theme },
        )
    }

    // MARK: - Terminal Configuration

    /// Updates per-session configuration overrides and reconfigures.
    @discardableResult
    public func setTerminalConfiguration(
        _ terminalConfiguration: TerminalConfiguration,
    ) -> Bool {
        setTerminalConfiguration(terminalConfiguration, willChange: nil)
    }

    @discardableResult
    func setTerminalConfiguration(
        _ terminalConfiguration: TerminalConfiguration,
        willChange: (() -> Void)?,
    ) -> Bool {
        guard terminalConfiguration != self.terminalConfiguration else { return false }
        let resolved = resolveEffectiveConfig(terminalConfiguration: terminalConfiguration)
        return applyResolvedConfig(
            resolved,
            willChange: willChange,
            applyState: { self.terminalConfiguration = terminalConfiguration },
        )
    }

    // MARK: - Config Resolution

    @discardableResult
    func reconfigure() -> Bool {
        applyResolvedConfig(resolveEffectiveConfig(), willChange: nil)
    }

    private func resolveEffectiveConfig(
        theme: TerminalTheme? = nil,
        terminalConfiguration: TerminalConfiguration? = nil,
        colorScheme: TerminalColorScheme? = nil,
    ) -> (source: ConfigSource, contents: String) {
        let nextTheme = theme ?? self.theme
        let nextTerminalConfiguration = terminalConfiguration ?? self.terminalConfiguration
        let nextColorScheme = colorScheme ?? effectiveColorScheme
        let themeConfig = nextTheme.configuration(for: nextColorScheme)
        if nextTerminalConfiguration.isEmpty, themeConfig.isEmpty {
            return (baseConfigSource, baseConfigTemplate)
        }

        let contents = Self.renderConfig(
            baseContents: baseConfigTemplate,
            configuration: nextTerminalConfiguration,
            theme: themeConfig,
        )
        return (.generated(contents), contents)
    }

    private static func renderConfig(
        baseContents: String,
        configuration: TerminalConfiguration,
        theme: TerminalConfiguration,
    ) -> String {
        var sections: [String] = []

        let normalizedBase = baseContents.trimmingCharacters(in: .whitespacesAndNewlines)
        if !normalizedBase.isEmpty {
            sections.append(normalizedBase)
        }

        let configurationLines = configuration.commands.map(\.renderedLine)
        if !configurationLines.isEmpty {
            sections.append(configurationLines.joined(separator: "\n"))
        }

        let themeLines = theme.commands.map(\.renderedLine)
        if !themeLines.isEmpty {
            sections.append(themeLines.joined(separator: "\n"))
        }

        guard !sections.isEmpty else { return "" }
        return sections.joined(separator: "\n") + "\n"
    }

    // MARK: - Tick

    public func tick() {
        guard let app else { return }
        ghostty_app_tick(app)
    }

    func handleWakeup() {
        let observers = Array(wakeupObservers.values)
        // One detached surface must not stop the tick for the others.
        guard observers.isEmpty || observers.contains(where: { $0.shouldProcess() }) else {
            TerminalDebugLog.log(.lifecycle, "wakeup suspended")
            return
        }

        tick()
        for observer in observers {
            observer.onWakeup()
        }
    }

    private static func initializeRuntimeIfNeeded() {
        guard !runtimeInitialized else { return }
        runtimeInitialized = true
        GhosttyRuntimeResources.configureEnvironment()
        TerminalLocaleEnvironment.configureEnvironment()
        ghostty_init(0, runtimeArguments)
    }

    deinit {
        if let app {
            ghostty_app_free(app)
        }
        if let config {
            ghostty_config_free(config)
        }
        if let managedConfigURL {
            try? FileManager.default.removeItem(at: managedConfigURL)
        }
    }
}

/// Coalesces wakeup callbacks to at most one outstanding main-queue tick per controller.
/// Cleared before the tick runs so a wakeup arriving mid-tick schedules the next one.
final class TerminalWakeupGate: @unchecked Sendable {
    private let lock = NSLock()
    private var isScheduled = false

    func claim() -> Bool {
        lock.withLock {
            guard !isScheduled else { return false }
            isScheduled = true
            return true
        }
    }

    func release() {
        lock.withLock { isScheduled = false }
    }
}
