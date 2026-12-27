import SwiftUI

/// Settings → General → Terminals. Lists the built-in terminals installed on this Mac plus the
/// ones the user added; any of them can be removed. See `TerminalApps`.
struct TerminalAppsSection: View {
    @State private var terminalApps = TerminalApps.shared
    @State private var isShowingAppPicker = false

    @State private var expanded = false

    var body: some View {
        let apps = terminalApps.listedApps()
        SettingsGroup {
            Button { expanded.toggle() } label: {
                HStack(spacing: 10) {
                    Text(L10n.tr("settings.terminalApps.path"))
                    Spacer()
                    Text(L10n.tr("settings.terminalApps.count", apps.count))
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if expanded {
                if apps.isEmpty {
                    Text(L10n.tr("settings.terminalApps.empty"))
                        .foregroundStyle(.tertiary)
                        .font(.callout)
                } else {
                    ForEach(apps, id: \.bundleID) { app in
                        AppListRow(bundleID: app.bundleID, name: app.name) {
                            terminalApps.remove(bundleID: app.bundleID)
                        }
                    }
                }

                Button(L10n.tr("settings.ignoredApps.add")) {
                    isShowingAppPicker = true
                }
                .pointerCursor()
                .sheet(isPresented: $isShowingAppPicker) {
                    AppPickerSheet(
                        title: L10n.tr("settings.terminalApps.selectApp"),
                        isExcluded: { terminalApps.contains($0) },
                        isPresented: $isShowingAppPicker
                    ) { apps in
                        for app in apps {
                            terminalApps.add(bundleID: app.bundleID, name: app.name)
                        }
                    }
                }
            }
        } header: {
            Text(L10n.tr("settings.terminalApps"))
        } footer: {
            Text(L10n.tr("settings.terminalApps.hint"))
        }
    }
}
