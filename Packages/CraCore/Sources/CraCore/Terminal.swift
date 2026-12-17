import Foundation

/// A terminal tab's address: `terminal://<id>`, with `?cwd=` the folder its shell was last in, so a tab that comes
/// back after a relaunch opens its new shell there. The shell itself lives only as long as Cra (no session restore).
public struct TerminalAddress: Equatable, Sendable {
    public static let scheme = "terminal"

    public var id: UUID
    public var directory: String?

    public init(id: UUID = UUID(), directory: String? = nil) {
        self.id = id
        self.directory = directory
    }

    public init?(url: String) {
        guard let c = URLComponents(string: url), c.scheme == Self.scheme,
              let host = c.host, let id = UUID(uuidString: host) else { return nil }
        self.id = id
        directory = c.queryItems?.first { $0.name == "cwd" }?.value.flatMap { $0.isEmpty ? nil : $0 }
    }

    public var url: String {
        var c = URLComponents()
        c.scheme = Self.scheme
        c.host = id.uuidString
        if let directory { c.queryItems = [URLQueryItem(name: "cwd", value: directory)] }
        return c.string ?? "\(Self.scheme)://\(id.uuidString)"
    }

    /// The same terminal: the folder in the address changes as the shell moves.
    public static func sameTerminal(_ a: String, _ b: String) -> Bool {
        guard let a = TerminalAddress(url: a), let b = TerminalAddress(url: b) else { return false }
        return a.id == b.id
    }
}

/// One environment variable a profile's shells get.
public struct TerminalVariable: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var value: String

    public init(_ name: String, _ value: String) {
        self.name = name
        self.value = value
    }

    /// A name a shell accepts: letters, digits and underscores, not starting with a digit.
    public var isValid: Bool {
        guard let first = name.unicodeScalars.first, !CharacterSet.decimalDigits.contains(first) else { return false }
        return name.unicodeScalars.allSatisfy { $0 == "_" || ($0.isASCII && CharacterSet.alphanumerics.contains($0)) }
    }
}

/// What a profile's terminals get: variables, the folder a new terminal starts in, and whether Claude Code keeps an
/// account of this profile's own.
public struct TerminalProfileSettings: Codable, Equatable, Sendable {
    public var variables: [TerminalVariable]
    public var startFolder: String?
    public var separateClaudeAccount: Bool

    public init(variables: [TerminalVariable] = [], startFolder: String? = nil, separateClaudeAccount: Bool = false) {
        self.variables = variables
        self.startFolder = startFolder
        self.separateClaudeAccount = separateClaudeAccount
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        variables = try c.decodeIfPresent([TerminalVariable].self, forKey: .variables) ?? []
        startFolder = try c.decodeIfPresent(String.self, forKey: .startFolder)
        separateClaudeAccount = try c.decodeIfPresent(Bool.self, forKey: .separateClaudeAccount) ?? false
    }
}

/// terminal.json in the data folder: each profile's terminal settings, by profile (`key(profileID:)`).
public struct TerminalSettings: Codable, Equatable, Sendable {
    public var profiles: [String: TerminalProfileSettings]

    public init(profiles: [String: TerminalProfileSettings] = [:]) {
        self.profiles = profiles
    }

    public static func key(profileID: UUID?) -> String { profileID?.uuidString ?? "Default" }

    public func settings(profileID: UUID?) -> TerminalProfileSettings {
        profiles[Self.key(profileID: profileID)] ?? TerminalProfileSettings()
    }

    public mutating func set(_ settings: TerminalProfileSettings, profileID: UUID?) {
        profiles[Self.key(profileID: profileID)] = settings == TerminalProfileSettings() ? nil : settings
    }

    /// The variables a new shell in this profile gets. A separate Claude Code account is CLAUDE_CONFIG_DIR pointing at
    /// the profile's own folder (`claudeFolder`); the Default profile always keeps the user's own ~/.claude. A variable
    /// the user set comes last and wins, CLAUDE_CONFIG_DIR included. Invalid names are left out.
    public func environment(profileID: UUID?, claudeFolder: (UUID) -> String) -> [TerminalVariable] {
        let s = settings(profileID: profileID)
        var out: [TerminalVariable] = []
        if s.separateClaudeAccount, let profileID, !s.variables.contains(where: { $0.name == "CLAUDE_CONFIG_DIR" }) {
            out.append(TerminalVariable("CLAUDE_CONFIG_DIR", claudeFolder(profileID)))
        }
        // A name set twice keeps its last value, in the place of that last one.
        let valid = s.variables.filter(\.isValid)
        let last = Dictionary(valid.enumerated().map { ($1.name, $0) }, uniquingKeysWith: { _, later in later })
        out += valid.enumerated().filter { last[$1.name] == $0 }.map(\.element)
        return out
    }

    /// The folder a terminal opens in: where its shell last was, else the profile's start folder (with `~`
    /// expanded), else home.
    public func directory(for address: TerminalAddress, profileID: UUID?, home: String) -> String {
        if let d = address.directory { return d }
        guard let start = settings(profileID: profileID).startFolder?.trimmingCharacters(in: .whitespaces), !start.isEmpty else { return home }
        if start == "~" { return home }
        if start.hasPrefix("~/") { return home + start.dropFirst() }
        return start
    }
}

public enum TerminalProfile {
    /// The profile a page's Chromium folder belongs to: "…/Profile <UUID>", nil (Default) for any other.
    public static func id(fromProfilePath path: String?) -> UUID? {
        guard let name = path.map({ ($0 as NSString).lastPathComponent }), name.hasPrefix("Profile ") else { return nil }
        return UUID(uuidString: String(name.dropFirst("Profile ".count)))
    }
}
