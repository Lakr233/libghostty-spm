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
    ) -> Bool {
        guard resolved.source != currentConfigSource else {
            // ObservableObject subscribers expect will-change semantics.
            willChange?()
            applyState()
            renderedConfig = resolved.contents
            return true
        }

        do {
            let prepared = try Self.prepareConfig(source: resolved.source)
            willChange?()
            applyState()
            applyPreparedConfigToRuntime(prepared, source: resolved.source)
            return true
        } catch {
            recordConfigurationIssue(error)
            return false
        }
    }

    private func applyPreparedConfigToRuntime(_ prepared: PreparedConfig, source: ConfigSource) {
        let previousConfig = config
        let previousManagedConfigURL = managedConfigURL
        let nextConfig = prepared.rawValue

        // Apply before notifying Ghostty: CONFIG_CHANGE reads `configuredFontSize` synchronously.
        applyPreparedConfig(prepared, source: source)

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
