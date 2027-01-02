//
//  TerminalController+Surface.swift
//  libghostty-spm
//

import Foundation
import GhosttyKit

extension TerminalController {
    /// Creates a Ghostty surface; `platformSetup` fills platform-specific fields before creation.
    func createSurface(
        bridge: TerminalCallbackBridge,
        configuration: TerminalSurfaceOptions,
        platformSetup: (inout ghostty_surface_config_s) -> Void,
    ) -> ghostty_surface_t? {
        guard let app else { return nil }

        var surfaceConfig = ghostty_surface_config_new()
        surfaceConfig.userdata = Unmanaged.passUnretained(bridge).toOpaque()
        surfaceConfig.context = configuration.context.ghosttyValue
        switch configuration.backend {
        case .exec:
            surfaceConfig.backend = GHOSTTY_SURFACE_IO_BACKEND_EXEC
        case let .inMemory(session):
            surfaceConfig.backend = GHOSTTY_SURFACE_IO_BACKEND_HOST_MANAGED
            surfaceConfig.receive_userdata = Unmanaged.passUnretained(session).toOpaque()
            surfaceConfig.receive_buffer = InMemoryTerminalSession.receiveBufferCallback
            surfaceConfig.receive_resize = InMemoryTerminalSession.receiveResizeCallback
        }
        if let fontSize = configuration.fontSize {
            surfaceConfig.font_size = fontSize
        }
        if let waitAfterCommand = configuration.waitAfterCommand {
            surfaceConfig.wait_after_command = waitAfterCommand
        }

        // Pointers only need to outlive `ghostty_surface_new`, which copies them during init.
        return withEnvVarEntries(configuration.envVars) { entries, count in
            surfaceConfig.env_vars = entries
            surfaceConfig.env_var_count = count
            return withOptionalCString(configuration.workingDirectory) { workDir in
                if let workDir { surfaceConfig.working_directory = workDir }
                return withOptionalCString(configuration.command) { command in
                    if let command { surfaceConfig.command = command }
                    platformSetup(&surfaceConfig)
                    guard let surface = ghostty_surface_new(app, &surfaceConfig) else {
                        return nil
                    }
                    retain(bridge)
                    if case let .inMemory(session) = configuration.backend {
                        session.setSurface(surface)
                    }
                    ghostty_surface_set_color_scheme(surface, effectiveColorScheme.ghosttyValue)
                    holdFontSize(of: surface, from: configuration)
                    return surface
                }
            }
        }
    }

    func retain(_ bridge: TerminalCallbackBridge) {
        retainedBridges.append(bridge)
    }

    func remove(_ bridge: TerminalCallbackBridge) {
        retainedBridges.removeAll { $0 === bridge }
    }

    var retainedBridgeCount: Int {
        retainedBridges.count
    }

    private func withOptionalCString<T>(
        _ string: String?,
        _ body: (UnsafePointer<CChar>?) -> T,
    ) -> T {
        guard let string else { return body(nil) }
        return string.withCString { body($0) }
    }

    private func withEnvVarEntries<T>(
        _ envVars: [String: String],
        _ body: (UnsafeMutablePointer<ghostty_env_var_s>?, Int) -> T,
    ) -> T {
        guard !envVars.isEmpty else { return body(nil, 0) }
        let strings: [(key: UnsafeMutablePointer<CChar>, value: UnsafeMutablePointer<CChar>)] =
            envVars.map { (strdup($0.key), strdup($0.value)) }
        defer {
            for entry in strings {
                free(entry.key)
                free(entry.value)
            }
        }
        var entries = strings.map { ghostty_env_var_s(key: $0.key, value: $0.value) }
        return entries.withUnsafeMutableBufferPointer { body($0.baseAddress, $0.count) }
    }

    // `surfaceConfig.font_size` leaves Ghostty's manually-adjusted flag clear, so config
    // reloads would snap back; `set_font_size` sets the flag while Cmd+0 still resets to config.
    private func holdFontSize(
        of surface: ghostty_surface_t,
        from configuration: TerminalSurfaceOptions,
    ) {
        // 0 means unset in C config; the binding would clamp it to 1pt.
        guard let fontSize = configuration.fontSize, fontSize > 0 else { return }
        let action = "set_font_size:\(fontSize)"
        _ = action.withCString { cStr in
            ghostty_surface_binding_action(surface, cStr, UInt(action.utf8.count))
        }
    }
}
