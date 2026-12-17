import AppKit
import CraCore
import SwiftUI

/// Settings ▸ Profiles ▸ Terminal (fork: terminal tabs): what a profile's new terminals get. A separate Claude Code
/// account is CLAUDE_CONFIG_DIR at a folder of the profile's own; the Default profile keeps ~/.claude. Variables the
/// user adds come after it and win. Running terminals keep what they started with.
struct TerminalProfileSection: View {
    let profileID: UUID?
    let profileName: String
    @State private var terminals = TerminalStore.shared

    private var settings: TerminalProfileSettings { terminals.settings.settings(profileID: profileID) }

    private func update(_ change: (inout TerminalProfileSettings) -> Void) {
        var s = settings
        change(&s)
        terminals.set(s, profileID: profileID)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsHeader("Terminal").padding(.top, 14)
            SettingsCard {
                if profileID != nil {
                    SettingsCardRow {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Separate Claude Code account").font(.system(size: 13))
                            Text("Claude Code in \(profileName)'s terminals signs in on its own.")
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                    } trailing: {
                        Toggle("Separate Claude Code account", isOn: Binding(
                            get: { settings.separateClaudeAccount },
                            set: { on in update { $0.separateClaudeAccount = on } }))
                            .settingsSwitch().labelsHidden()
                    }
                    SettingsCardDivider()
                }
                SettingsCardRow { Text("Start folder").font(.system(size: 13)) } trailing: {
                    HStack(spacing: 6) {
                        Text(settings.startFolder.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "Home")
                            .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        Button("Choose…") { chooseStartFolder() }
                        if settings.startFolder != nil {
                            Button("Reset") { update { $0.startFolder = nil } }
                        }
                    }
                }
                SettingsCardDivider()
                SettingsCardRow {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Environment variables").font(.system(size: 13))
                        Text("Such as SSH_AUTH_SOCK, AWS_PROFILE or OP_ACCOUNT.").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                } trailing: {
                    Button("Add Variable") { update { $0.variables.append(TerminalVariable("", "")) } }
                }
                ForEach(Array(settings.variables.enumerated()), id: \.offset) { i, variable in
                    SettingsCardDivider()
                    variableRow(i, variable)
                }
            }
            SettingsFootnote("New terminals in this profile's spaces get these; open terminals keep what they started with.")
        }
    }

    private func variableRow(_ i: Int, _ variable: TerminalVariable) -> some View {
        HStack(spacing: 6) {
            TextField("NAME", text: Binding(
                get: { variable.name },
                set: { name in update { if $0.variables.indices.contains(i) { $0.variables[i].name = name } } }))
                .font(.system(size: 12, design: .monospaced)).frame(width: 170)
                .foregroundStyle(variable.isValid || variable.name.isEmpty ? Color.primary : Color.red)
            Text("=").foregroundStyle(.secondary)
            TextField("value", text: Binding(
                get: { variable.value },
                set: { value in update { if $0.variables.indices.contains(i) { $0.variables[i].value = value } } }))
                .font(.system(size: 12, design: .monospaced))
            Button {
                update { if $0.variables.indices.contains(i) { $0.variables.remove(at: i) } }
            } label: { Image(systemName: "minus.circle") }
                .buttonStyle(.plain).help("Remove")
        }
        .textFieldStyle(.roundedBorder)
        .padding(.horizontal, SettingsMetrics.cardRowInset)
        .padding(.vertical, 6)
    }

    private func chooseStartFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Select"
        panel.message = "Choose where \(profileName)'s new terminals start."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        update { $0.startFolder = url.path }
    }
}
