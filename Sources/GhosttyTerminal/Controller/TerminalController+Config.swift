//
//  TerminalController+Config.swift
//  libghostty-spm
//

import Foundation
import GhosttyKit

extension TerminalController {
    /// Directory for generated config files. Hosts may clear it before creating
    /// controllers or on termination, never while controllers are in use.
    public static var managedConfigDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(
            Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName,
            isDirectory: true,
        )
    }

    @discardableResult
    public func updateConfigSource(_ source: ConfigSource) -> Bool {
        // No same-source short-circuit: re-passing `.file(path)` reloads the file.
        do {
            let prepared = try Self.prepareConfig(source: source)
            applyPreparedConfigToRuntime(prepared, source: source)
            baseConfigSource = source
            baseConfigTemplate = prepared.renderedContents
            return reconfigure()
        } catch {
            recordConfigurationIssue(error)
            return false
        }
    }

    func applyResolvedConfig(
        _ resolved: (source: ConfigSource, contents: String),
        willChange: (() -> Void)?,
        applyState: () -> Void = {},
        beforeRuntimeUpdate: (() -> Void)? = nil,
        forceRuntimeUpdateIfUnchanged: Bool = false,
    ) -> Bool {
        guard resolved.source != currentConfigSource else {
            // ObservableObject subscribers expect will-change semantics.
            willChange?()
            applyState()
            renderedConfig = resolved.contents
            beforeRuntimeUpdate?()
            if forceRuntimeUpdateIfUnchanged, let app, let config {
                ghostty_app_update_config(app, config)
            }
            return true
        }

        do {
            let prepared = try Self.prepareConfig(source: resolved.source)
            willChange?()
            applyState()
            applyPreparedConfigToRuntime(
                prepared,
                source: resolved.source,
                beforeRuntimeUpdate: beforeRuntimeUpdate,
            )
            return true
        } catch {
            recordConfigurationIssue(error)
            return false
        }
    }

    private func applyPreparedConfigToRuntime(
        _ prepared: PreparedConfig,
        source: ConfigSource,
        beforeRuntimeUpdate: (() -> Void)? = nil,
    ) {
        let previousConfig = config
        let previousManagedConfigURL = managedConfigURL
        let nextConfig = prepared.rawValue

        // Apply before notifying Ghostty: CONFIG_CHANGE reads `configuredFontSize` synchronously.
        applyPreparedConfig(prepared, source: source)
        beforeRuntimeUpdate?()

        if let app {
            ghostty_app_update_config(app, nextConfig)
        }
        if let previousConfig {
            ghostty_config_free(previousConfig)
        }
        if let previousManagedConfigURL, previousManagedConfigURL != managedConfigURL {
            try? FileManager.default.removeItem(at: previousManagedConfigURL)
        }
    }

    func applyInitialConfig(source: ConfigSource) {
        do {
            let prepared = try Self.prepareConfig(source: source)
            applyPreparedConfig(prepared, source: source)
        } catch {
            recordConfigurationIssue(error)
            guard source != .none, let fallback = try? Self.prepareConfig(source: .none) else {
                return
            }
            applyPreparedConfig(fallback, source: .none)
            // Keep the requested source's failure visible after fallback loads.
            lastConfigurationIssue = error.description
        }
    }

    func createApp() {
        guard let cfg = config else { return }

        var runtimeConfig = ghostty_runtime_config_s(
            userdata: Unmanaged.passUnretained(self).toOpaque(),
            supports_selection_clipboard: true,
            wakeup_cb: terminalControllerWakeupCallback,
            action_cb: terminalControllerActionCallback,
            read_clipboard_cb: terminalControllerReadClipboardCallback,
            confirm_read_clipboard_cb: terminalControllerConfirmReadClipboardCallback,
            write_clipboard_cb: terminalControllerWriteClipboardCallback,
            close_surface_cb: terminalControllerCloseSurfaceCallback,
        )

        app = ghostty_app_new(&runtimeConfig, cfg)
        if let app {
            ghostty_app_set_color_scheme(app, effectiveColorScheme.ghosttyValue)
        }
    }

    /// Loads a preamble defining `theme = light:<emptyA>,dark:<emptyB>` before the real config
    /// so Ghostty inserts `.theme` into `Config._conditional_set` (keeping `renderedConfig`
    /// unchanged and letting all subsequent palette/theme directives override the empty markers).
    ///
    /// Temporary workaround for https://github.com/ghostty-org/ghostty/issues/13604: Ghostty's
    /// `Config.changeConditionalState` returns `null` unless `_conditional_set.contains(.theme)`,
    /// leaving `Termio`'s `CSI ?996n` / mode-2031 responses stuck at `LIGHT` for any config that
    /// renders flat colors rather than a `light:...,dark:...` theme pair.
    ///
    /// Safe to delete (along with its call in `prepareConfig(source:)`) once
    /// https://github.com/ghostty-org/ghostty/issues/13604 is fixed upstream and
    /// `GhosttyKit.xcframework` is rebuilt from a Ghostty commit containing that fix.
    private static func conditionalThemePreamblePath() -> String? {
        let forbidden = CharacterSet(charactersIn: ",:=\n\r")
        let candidate = managedConfigDirectory
        let directory: URL = if candidate.path.rangeOfCharacter(from: forbidden) == nil {
            candidate
        } else {
            FileManager.default.temporaryDirectory.appendingPathComponent(
                "libghostty-spm-color-scheme",
                isDirectory: true,
            )
        }

        let manager = FileManager.default
        let lightURL = directory.appendingPathComponent("color-scheme-light.theme")
        let darkURL = directory.appendingPathComponent("color-scheme-dark.theme")
        let preambleURL = directory.appendingPathComponent("color-scheme-preamble.conf")
        guard lightURL.path.rangeOfCharacter(from: forbidden) == nil,
              darkURL.path.rangeOfCharacter(from: forbidden) == nil
        else { return nil }

        let expectedPreamble = "theme = light:\(lightURL.path),dark:\(darkURL.path)\n"
        if manager.fileExists(atPath: lightURL.path),
           manager.fileExists(atPath: darkURL.path),
           manager.fileExists(atPath: preambleURL.path)
        {
            return preambleURL.path
        }

        do {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
            for url in [lightURL, darkURL] where !manager.fileExists(atPath: url.path) {
                manager.createFile(atPath: url.path, contents: Data())
            }
            try expectedPreamble.write(to: preambleURL, atomically: true, encoding: .utf8)
            return preambleURL.path
        } catch {
            return nil
        }
    }

    private static func prepareConfig(
        source: ConfigSource,
    ) throws(ConfigurationIssue) -> PreparedConfig {
        let resolvedContents: String
        let configPath: String
        let managedConfigURL: URL?

        switch source {
        case .none, .generated:
            resolvedContents = if case let .generated(contents) = source {
                contents
            } else {
                defaultRenderedConfig
            }
            let url = try writeManagedConfig(contents: resolvedContents)
            managedConfigURL = url
            configPath = url.path

        case let .file(path):
            // ghostty_config_load_file needs an absolute path for dirname()-based relative includes.
            let absolutePath = URL(fileURLWithPath: path).standardizedFileURL.path
            do {
                resolvedContents = try String(contentsOfFile: absolutePath, encoding: .utf8)
            } catch {
                throw ConfigurationIssue(description: "failed to load ghostty config template: \(error)")
            }
            managedConfigURL = nil
            configPath = absolutePath
        }

        var committed = false
        defer {
            if !committed, let managedConfigURL {
                try? FileManager.default.removeItem(at: managedConfigURL)
            }
        }

        guard let rawValue = ghostty_config_new() else {
            throw ConfigurationIssue(description: "ghostty_config_new returned nil")
        }

        if let preamblePath = conditionalThemePreamblePath() {
            ghostty_config_load_file(rawValue, preamblePath)
        }
        ghostty_config_load_file(rawValue, configPath)
        ghostty_config_finalize(rawValue)

        let diagnostics = configDiagnostics(from: rawValue)
        guard diagnostics.isEmpty else {
            ghostty_config_free(rawValue)
            throw ConfigurationIssue(
                description: "ghostty config diagnostics: \(diagnostics.joined(separator: " | "))",
            )
        }

        committed = true
        return PreparedConfig(
            rawValue: rawValue,
            managedConfigURL: managedConfigURL,
            renderedContents: resolvedContents,
        )
    }

    private static func writeManagedConfig(contents: String) throws(ConfigurationIssue) -> URL {
        let directory = managedConfigDirectory
        let url = directory
            .appendingPathComponent("ghostty-config-\(UUID().uuidString)")
            .appendingPathExtension("conf")

        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try contents.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            throw ConfigurationIssue(description: "failed to write generated ghostty config: \(error)")
        }
    }

    private static func configDiagnostics(from config: ghostty_config_t) -> [String] {
        let count = ghostty_config_diagnostics_count(config)
        guard count > 0 else { return [] }
        return (0 ..< count).map { String(cString: ghostty_config_get_diagnostic(config, $0).message) }
    }

    private func recordConfigurationIssue(_ issue: ConfigurationIssue) {
        lastConfigurationIssue = issue.description
        NSLog("GhosttyTerminal configuration issue: %@", issue.description)
    }

    private func applyPreparedConfig(_ prepared: PreparedConfig, source: ConfigSource) {
        config = prepared.rawValue
        managedConfigURL = prepared.managedConfigURL
        renderedConfig = prepared.renderedContents
        currentConfigSource = source
        lastConfigurationIssue = nil

        let backgroundKey = "background"
        var background = ghostty_config_color_s()
        _ = ghostty_config_get(prepared.rawValue, &background, backgroundKey, UInt(backgroundKey.utf8.count))
        backgroundColor = TerminalColor(background)

        let fontSizeKey = "font-size"
        var fontSize: Float = 0
        if ghostty_config_get(prepared.rawValue, &fontSize, fontSizeKey, UInt(fontSizeKey.utf8.count)) {
            configuredFontSize = fontSize
        }

        for onChange in configObservers.values {
            onChange()
        }
    }
}
