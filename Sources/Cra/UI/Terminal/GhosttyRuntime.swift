import AppKit
import CraCore
import GhosttyKit
import os

/// libghostty's app for terminal tabs: one per Cra, made at the first terminal. Its config is Cra's defaults, then the
/// user's own Ghostty config files (look, fonts, their own key bindings), then Cra's overrides (never the user's
/// `command`: their Ghostty may start tmux, a terminal tab starts their shell). Adapted from Ghostty's Mac app
/// (Ghostty.App, MIT, vendor/ghostty/LICENSE).
@MainActor
final class GhosttyRuntime {
    static let log = Logger(subsystem: "dk.kildahl.cra", category: "terminal")

    /// nil when libghostty couldn't start; a terminal tab then says so.
    static let shared: GhosttyRuntime? = GhosttyRuntime()

    let app: ghostty_app_t
    private let config: ghostty_config_t
    private var observers: [NSObjectProtocol] = []
    private var appearance: NSKeyValueObservation?

    private init?() {
        // Themes, shell integration and the xterm-ghostty terminfo ship in Resources (scripts/dev.sh, build.sh).
        if let res = Bundle.main.resourceURL?.appendingPathComponent("ghostty"), FileManager.default.fileExists(atPath: res.path) {
            setenv("GHOSTTY_RESOURCES_DIR", res.path, 1)
        }
        guard ghostty_init(0, nil) == GHOSTTY_SUCCESS else {
            Self.log.error("ghostty_init failed")
            return nil
        }
        guard let config = Self.makeConfig() else { return nil }
        self.config = config

        var runtime = ghostty_runtime_config_s(
            userdata: nil,
            supports_selection_clipboard: false,
            wakeup_cb: { _ in DispatchQueue.main.async { GhosttyRuntime.shared?.tick() } },
            action_cb: { app, target, action in GhosttyRuntime.handle(app: app, target: target, action: action) },
            read_clipboard_cb: { userdata, location, state, mimes, count, _ in
                GhosttyRuntime.readClipboard(userdata, location: location, state: state, mimes: mimes, count: count)
            },
            confirm_read_clipboard_cb: { userdata, _, state, _ in
                // A program asking to read the clipboard (OSC 52) without a paste: refused, as there's no prompt yet.
                guard let view = TerminalSurfaceView.from(userdata), let surface = view.surface else { return }
                ghostty_surface_deny_clipboard_request(surface, state)
            },
            write_clipboard_cb: { _, location, content, count, _ in
                GhosttyRuntime.writeClipboard(location: location, content: content, count: count)
            },
            close_surface_cb: { userdata, _ in
                DispatchQueue.main.async { TerminalSurfaceView.from(userdata)?.onClose?() }
            }
        )
        guard let app = ghostty_app_new(&runtime, config) else {
            Self.log.error("ghostty_app_new failed")
            ghostty_config_free(config)
            return nil
        }
        self.app = app
        ghostty_app_set_focus(app, NSApp.isActive)
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { GhosttyRuntime.shared.map { ghostty_app_set_focus($0.app, true) } }
        })
        observers.append(center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { GhosttyRuntime.shared.map { ghostty_app_set_focus($0.app, false) } }
        })
        observers.append(center.addObserver(forName: NSTextInputContext.keyboardSelectionDidChangeNotification, object: nil,
                                            queue: .main) { _ in
            MainActor.assumeIsolated { GhosttyRuntime.shared.map { ghostty_app_keyboard_changed($0.app) } }
        })
        setColorScheme()
        appearance = NSApp.observe(\.effectiveAppearance) { _, _ in
            DispatchQueue.main.async { GhosttyRuntime.shared?.setColorScheme() }
        }
    }

    func tick() { ghostty_app_tick(app) }

    /// Light or Dark picks the `light:`/`dark:` half of a theme (Cra's default, or the user's own).
    private func setColorScheme() {
        ghostty_app_set_color_scheme(app, Self.colorScheme)
    }

    static var colorScheme: ghostty_color_scheme_e {
        NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? GHOSTTY_COLOR_SCHEME_DARK : GHOSTTY_COLOR_SCHEME_LIGHT
    }

    // MARK: Config

    /// Cra's terminal look, under the user's Ghostty config. Ghostty's own key bindings are cleared: most of them
    /// manage Ghostty's tabs, windows and splits, and ⌘T, ⌘W, ⌘1…9 and ⌘D are Cra's. The ones a shell needs come back.
    static let defaults = """
    font-size = 13
    window-padding-x = 10
    window-padding-y = 8
    window-padding-balance = true
    theme = light:GitHub,dark:GitHub Dark
    cursor-style-blink = false
    keybind = clear
    keybind = super+c=copy_to_clipboard
    keybind = super+v=paste_from_clipboard
    keybind = super+a=select_all
    keybind = super+k=clear_screen
    keybind = super+f=start_search
    keybind = super+g=navigate_search:next
    keybind = super+shift+g=navigate_search:previous
    keybind = escape=end_search
    keybind = super+equal=increase_font_size:1
    keybind = super+plus=increase_font_size:1
    keybind = super+minus=decrease_font_size:1
    keybind = super+zero=reset_font_size
    keybind = super+arrow_up=jump_to_prompt:-1
    keybind = super+arrow_down=jump_to_prompt:1
    keybind = super+home=scroll_to_top
    keybind = super+end=scroll_to_bottom
    keybind = super+page_up=scroll_page_up
    keybind = super+page_down=scroll_page_down
    keybind = super+arrow_left=text:\\x01
    keybind = super+arrow_right=text:\\x05
    keybind = super+backspace=text:\\x15
    keybind = alt+arrow_left=esc:b
    keybind = alt+arrow_right=esc:f

    """

    /// After the user's files: the shell is the user's login shell, whatever their Ghostty starts.
    static let overrides = """
    command =
    initial-command =
    confirm-close-surface = false

    """

    private static func makeConfig() -> ghostty_config_t? {
        guard let config = ghostty_config_new() else { return nil }
        let folder = AppPaths.supportDir.appendingPathComponent("Terminal", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let defaultsFile = folder.appendingPathComponent("cra-defaults.ghostty")
        let overridesFile = folder.appendingPathComponent("cra-overrides.ghostty")
        try? defaults.write(to: defaultsFile, atomically: true, encoding: .utf8)
        try? overrides.write(to: overridesFile, atomically: true, encoding: .utf8)
        ghostty_config_load_file(config, defaultsFile.path)
        if ProcessInfo.processInfo.environment["CRA_TERMINAL_NO_USER_CONFIG"] != "1" {
            ghostty_config_load_default_files(config)
            ghostty_config_load_recursive_files(config)
        }
        ghostty_config_load_file(config, overridesFile.path)
        ghostty_config_finalize(config)
        for i in 0..<ghostty_config_diagnostics_count(config) {
            let d = ghostty_config_get_diagnostic(config, i)
            log.notice("terminal config: \(d.message.map { String(cString: $0) } ?? "?", privacy: .public)")
        }
        return config
    }

    // MARK: Actions

    private static func handle(app: ghostty_app_t?, target: ghostty_target_s, action: ghostty_action_s) -> Bool {
        guard target.tag == GHOSTTY_TARGET_SURFACE, let surface = target.target.surface,
              let view = TerminalSurfaceView.from(ghostty_surface_userdata(surface)) else { return false }
        switch action.tag {
        case GHOSTTY_ACTION_SET_TITLE:
            let title = action.action.set_title.title.map { String(cString: $0) } ?? ""
            DispatchQueue.main.async { view.onTitle?(title) }
        case GHOSTTY_ACTION_PWD:
            let pwd = action.action.pwd.pwd.map { String(cString: $0) } ?? ""
            DispatchQueue.main.async { view.onDirectory?(pwd) }
        case GHOSTTY_ACTION_MOUSE_SHAPE:
            let shape = action.action.mouse_shape
            DispatchQueue.main.async { view.setCursorShape(shape) }
        case GHOSTTY_ACTION_MOUSE_VISIBILITY:
            if action.action.mouse_visibility == GHOSTTY_MOUSE_HIDDEN { NSCursor.setHiddenUntilMouseMoves(true) }
        case GHOSTTY_ACTION_OPEN_URL:
            let u = action.action.open_url
            guard let ptr = u.url else { return false }
            let url = String(decoding: UnsafeRawBufferPointer(start: ptr, count: Int(u.len)), as: UTF8.self)
            DispatchQueue.main.async { view.onOpenURL?(url) }
        case GHOSTTY_ACTION_CELL_SIZE:
            let s = action.action.cell_size
            view.cellSize = NSSize(width: Double(s.width), height: Double(s.height))
        case GHOSTTY_ACTION_RING_BELL:
            DispatchQueue.main.async { if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) } }
        default:
            // New tabs, windows and splits are Cra's; the rest isn't used by a terminal tab.
            return false
        }
        return true
    }

    // MARK: Clipboard

    private static func readClipboard(_ userdata: UnsafeMutableRawPointer?, location: ghostty_clipboard_e,
                                      state: UnsafeMutableRawPointer?, mimes: UnsafePointer<UnsafePointer<CChar>?>?,
                                      count: Int) -> ghostty_clipboard_read_result_e {
        guard location == GHOSTTY_CLIPBOARD_STANDARD, let view = TerminalSurfaceView.from(userdata), let surface = view.surface,
              let text = NSPasteboard.general.string(forType: .string) else { return GHOSTTY_CLIPBOARD_READ_UNSUPPORTED }
        let wanted = (0..<count).compactMap { mimes?[$0].map { String(cString: $0) } }
        guard wanted.isEmpty || wanted.contains(where: { $0.hasPrefix("text/plain") }) else { return GHOSTTY_CLIPBOARD_READ_UNSUPPORTED }
        "text/plain".withCString { mime in
            text.withCString { data in
                var content = ghostty_clipboard_content_s(mime: mime, data: data, len: strlen(data))
                withUnsafePointer(to: &content) { ptr in
                    var complete = ghostty_clipboard_complete_s(contents: ptr, contents_len: 1, available: nil, available_len: 0,
                                                               confirmed: true, remember: false)
                    ghostty_surface_complete_clipboard_request(surface, &complete, state)
                }
            }
        }
        return GHOSTTY_CLIPBOARD_READ_STARTED
    }

    private static func writeClipboard(location: ghostty_clipboard_e, content: UnsafePointer<ghostty_clipboard_content_s>?, count: Int) {
        guard location == GHOSTTY_CLIPBOARD_STANDARD, let content else { return }
        for i in 0..<count where content[i].mime.map({ String(cString: $0) }) == "text/plain" {
            guard let data = content[i].data else { continue }
            let text = String(decoding: UnsafeRawBufferPointer(start: data, count: content[i].len), as: UTF8.self)
            DispatchQueue.main.async {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
            return
        }
    }
}
