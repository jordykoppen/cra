import CraCore
import Foundation
import Testing

/// Terminal tabs: the address a tab keeps, and what a profile's shells get.
struct TerminalTests {
    @Test func theAddressKeepsTheFolderAndTheTerminal() {
        let id = UUID()
        let a = TerminalAddress(id: id, directory: "/Users/me/my project")
        #expect(TerminalAddress(url: a.url) == a)
        #expect(TerminalAddress(url: TerminalAddress(id: id).url)?.directory == nil)
        #expect(TerminalAddress.sameTerminal(a.url, TerminalAddress(id: id, directory: "/tmp").url))
        #expect(TerminalAddress(url: "https://example.com") == nil)
        #expect(TerminalAddress(url: "terminal://not-a-uuid") == nil)
    }

    @Test func aSeparateClaudeAccountIsTheProfilesOwnFolder() {
        let profile = UUID()
        var settings = TerminalSettings()
        settings.set(TerminalProfileSettings(separateClaudeAccount: true), profileID: profile)
        settings.set(TerminalProfileSettings(separateClaudeAccount: true), profileID: nil)
        let env = settings.environment(profileID: profile) { "/claude/\($0.uuidString)" }
        #expect(env == [TerminalVariable("CLAUDE_CONFIG_DIR", "/claude/\(profile.uuidString)")])
        // The Default profile keeps the user's own ~/.claude.
        #expect(settings.environment(profileID: nil) { _ in "/x" }.isEmpty)
    }

    @Test func theUsersVariablesWinAndInvalidOnesAreLeftOut() {
        let profile = UUID()
        var settings = TerminalSettings()
        settings.set(TerminalProfileSettings(variables: [
            TerminalVariable("CLAUDE_CONFIG_DIR", "/mine"), TerminalVariable("AWS_PROFILE", "a"),
            TerminalVariable("1BAD", "x"), TerminalVariable("AWS_PROFILE", "b"),
        ], separateClaudeAccount: true), profileID: profile)
        let env = settings.environment(profileID: profile) { _ in "/preset" }
        #expect(env == [TerminalVariable("CLAUDE_CONFIG_DIR", "/mine"), TerminalVariable("AWS_PROFILE", "b")])
    }

    @Test func aTerminalOpensWhereItsShellLastWas() {
        let profile = UUID()
        var settings = TerminalSettings()
        settings.set(TerminalProfileSettings(startFolder: "~/code"), profileID: profile)
        #expect(settings.directory(for: TerminalAddress(directory: "/tmp"), profileID: profile, home: "/Users/me") == "/tmp")
        #expect(settings.directory(for: TerminalAddress(), profileID: profile, home: "/Users/me") == "/Users/me/code")
        #expect(settings.directory(for: TerminalAddress(), profileID: nil, home: "/Users/me") == "/Users/me")
    }

    @Test func aPagesFolderNamesItsProfile() {
        let id = UUID()
        #expect(TerminalProfile.id(fromProfilePath: "/data/Chromium/Profile \(id.uuidString)") == id)
        #expect(TerminalProfile.id(fromProfilePath: "/data/Chromium/Default") == nil)
        #expect(TerminalProfile.id(fromProfilePath: nil) == nil)
    }

    @Test func emptySettingsAreNotKept() throws {
        var settings = TerminalSettings()
        settings.set(TerminalProfileSettings(startFolder: "~"), profileID: nil)
        settings.set(TerminalProfileSettings(), profileID: nil)
        #expect(settings.profiles.isEmpty)
        let decoded = try JSONDecoder().decode(TerminalSettings.self, from: Data(#"{"profiles":{"Default":{}}}"#.utf8))
        #expect(decoded.settings(profileID: nil) == TerminalProfileSettings())
    }
}

/// A terminal tab's bar: no navigation, extensions or site controls.
struct TerminalToolbarTests {
    @Test func aTerminalsBarHasOnlySplitControls() {
        let alone = ToolbarComposition(kind: .normal, inSplit: false, sidebarVisible: true, focusedPane: true, canGoBack: true,
                                       canGoForward: true, isLoading: false, pinnedExtensions: ["x"], terminal: true)
        #expect(alone.left.isEmpty)
        #expect(alone.right == [.addSplit])
        let pane = ToolbarComposition(kind: .normal, inSplit: true, sidebarVisible: true, focusedPane: true, canGoBack: false,
                                      canGoForward: false, isLoading: false, pinnedExtensions: ["x"], terminal: true)
        #expect(pane.right == [.splitOptions, .closePane])
    }
}
