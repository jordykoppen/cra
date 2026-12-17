import AppKit
import CraCEF
import CraCore
import Observation

/// A terminal tab: `terminal://<id>` (TerminalAddress), a libghostty terminal running the user's login shell. Like an
/// Easel it is a CraBrowser hosting its own view, so the sidebar row, split view and closing work as for any page.
/// The shell starts in the folder the tab's address keeps (where it last was), with its profile's variables
/// (TerminalSettings: a separate Claude Code account per profile). It ends with the tab, or ends the tab on `exit`.
final class TerminalBrowser: CraBrowser, NativePage {
    private let container: NSView
    private var surfaceView: TerminalSurfaceView?
    private var address: TerminalAddress
    private var title = "Terminal"
    private var closed = false
    private var shellExited = false

    nonisolated func owns(_ url: String) -> Bool { TerminalAddress.sameTerminal(url, MainActor.assumeIsolated { address.url }) }

    override init(frame: NSRect, url: String?, delegate: CraBrowserDelegate?, incognito: Bool, profilePath: String?) {
        container = NSView(frame: frame)
        address = url.flatMap(TerminalAddress.init(url:)) ?? TerminalAddress()
        super.init()
        self.delegate = delegate
        MainActor.assumeIsolated {
            container.wantsLayer = true
            container.autoresizesSubviews = true
            start(profileID: TerminalProfile.id(fromProfilePath: profilePath))
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.closed else { return }
            let url = MainActor.assumeIsolated { self.address.url }
            self.delegate?.browser(self, didChangeURL: url)
            self.delegate?.browser(self, didChangeTitle: self.title)
            self.delegate?.browser?(self, didChangeCommittedLoad: true)
            self.delegate?.browser(self, didChangeLoading: false, canGoBack: false, canGoForward: false)
            self.delegate?.browser(self, didFinishLoadingURL: url, title: self.title, statusCode: 200)
            self.probeBackgroundColor()
        }
    }

    override convenience init(frame: NSRect, url: String?, delegate: CraBrowserDelegate?) {
        self.init(frame: frame, url: url, delegate: delegate, incognito: false, profilePath: nil)
    }

    override convenience init(frame: NSRect, url: String?, delegate: CraBrowserDelegate?, incognito: Bool) {
        self.init(frame: frame, url: url, delegate: delegate, incognito: incognito, profilePath: nil)
    }

    @MainActor
    private func start(profileID: UUID?) {
        guard let runtime = GhosttyRuntime.shared else {
            let label = NSTextField(labelWithString: "The terminal engine couldn't start.")
            label.frame = container.bounds.insetBy(dx: 20, dy: 20)
            label.autoresizingMask = [.width, .height]
            container.addSubview(label)
            return
        }
        let settings = TerminalStore.shared.settings
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var directory = settings.directory(for: address, profileID: profileID, home: home)
        var isFolder: ObjCBool = false
        if !FileManager.default.fileExists(atPath: directory, isDirectory: &isFolder) || !isFolder.boolValue { directory = home }
        let environment = settings.environment(profileID: profileID, claudeFolder: TerminalStore.claudeFolder(for:))
        let view = TerminalSurfaceView(runtime: runtime, directory: directory, environment: environment)
        view.frame = container.bounds
        view.autoresizingMask = [.width, .height]
        container.addSubview(view)
        surfaceView = view
        view.onTitle = { [weak self] title in
            guard let self, !title.isEmpty else { return }
            self.title = title
            self.delegate?.browser(self, didChangeTitle: title)
        }
        view.onDirectory = { [weak self] pwd in
            // OSC 7 sends a file:// URL; shell integration a plain path.
            guard let self, let path = pwd.hasPrefix("file://") ? URL(string: pwd)?.path : pwd, !path.isEmpty,
                  path != self.address.directory else { return }
            self.address.directory = path
            self.delegate?.browser(self, didChangeURL: self.address.url)
        }
        view.onOpenURL = { [weak self] url in
            guard let self else { return }
            // A ⌘-clicked link in the terminal opens as a tab next to it.
            if url.contains("://") || url.hasPrefix("mailto:") {
                self.delegate?.browser(self, requestsNewTabWithURL: url, inBackground: false)
            } else if let file = URL(string: url).flatMap({ $0.scheme == nil ? URL(fileURLWithPath: url) : $0 }) {
                NSWorkspace.shared.open(file)
            }
        }
        view.onClose = { [weak self] in
            guard let self, !self.closed else { return }
            self.shellExited = true
            self.close()
        }
    }

    /// Text as the shell reads typed input (cra://debug?terminalText=).
    @MainActor func sendText(_ text: String) { surfaceView?.sendText(text) }

    override var containerView: NSView { container }
    override var hostWindow: NSWindow? { nil }
    override var currentURL: String { MainActor.assumeIsolated { address.url } }
    override var currentTitle: String { title }
    override var isLoading: Bool { false }
    override var hasCommittedLoad: Bool { true }
    override var canGoBack: Bool { false }
    override var canGoForward: Bool { false }
    override var isCreated: Bool { !closed }
    override var isClosed: Bool { closed }
    /// `exit` in the shell closes the tab, as a page's window.close() does.
    override var closedByPage: Bool { shellExited }
    override var hasDevTools: Bool { false }

    /// Another address typed into a terminal's tab goes to a page of its own.
    override func loadURL(_ url: String) {
        guard !owns(url) else { return }
        _ = delegate?.browser?(self, handsOffNavigationToURL: url, method: "GET")
    }
    override func reload() {}
    override func reloadIgnoringCache() {}
    override func stopLoading() {}
    override func goBack() {}
    override func goForward() {}
    override func setFocused(_ focused: Bool) {
        MainActor.assumeIsolated { if focused { surfaceView?.focus() } }
    }
    override func probeBackgroundColor() {
        delegate?.browser?(self, didReportBackgroundColor: "clear")
    }
    override func executeJavaScript(_ script: String) {}
    override func evaluate(inIsolatedWorld world: String, params: String, completion: @escaping (String?, String?) -> Void) {
        DispatchQueue.main.async { completion(nil, "a terminal has no page") }
    }
    override func sendDevToolsMethod(_ method: String, params: String, completion: @escaping (String?, String?) -> Void) {
        DispatchQueue.main.async { completion(nil, "\(method): a terminal has no page") }
    }
    override func sslStatus() -> CraSSLStatus? { nil }
    override func print() {}
    override func notifyMoveOrResizeStarted() {}

    override func close() {
        guard !closed else { return }
        closed = true
        MainActor.assumeIsolated {
            surfaceView?.free()
            surfaceView?.removeFromSuperview()
            surfaceView = nil
        }
        DispatchQueue.main.async { [self] in delegate?.browserDidClose(self) }
    }
}

extension TerminalBrowser {
    /// PageEngines' hook, in front of the Easel's: a terminal's address gets a terminal.
    static func register() {
        let isNative = PageEngines.isNativePage
        let native = PageEngines.nativePage
        PageEngines.isNativePage = { TerminalAddress(url: $0) != nil || isNative?($0) == true }
        PageEngines.nativePage = { frame, url, delegate, incognito, profilePath in
            guard TerminalAddress(url: url) != nil else { return native?(frame, url, delegate, incognito, profilePath) }
            return TerminalBrowser(frame: frame, url: url, delegate: delegate, incognito: incognito, profilePath: profilePath)
        }
    }
}

/// terminal.json in the data folder: each profile's terminal settings.
@MainActor
@Observable
final class TerminalStore {
    static let shared = TerminalStore()
    @ObservationIgnored private let file = JSONStore<TerminalSettings>("terminal.json")
    private(set) var settings: TerminalSettings

    private init() { settings = file.load(or: { TerminalSettings() }) }

    func set(_ profile: TerminalProfileSettings, profileID: UUID?) {
        settings.set(profile, profileID: profileID)
        file.saveNow(settings)
    }

    /// A profile's own Claude Code folder (CLAUDE_CONFIG_DIR), in Cra's data folder.
    static func claudeFolder(for profileID: UUID) -> String {
        let url = AppPaths.supportDir.appendingPathComponent("Terminal/Claude/\(profileID.uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.path
    }
}
