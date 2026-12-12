import SwiftUI

/// Settings → General → Terminals. Lists the built-in terminals installed on this Mac plus the
/// ones the user added; any of them can be removed. See `TerminalApps`.
struct TerminalAppsSection: View {
    @State private var terminalApps = TerminalApps.shared
    @State private var isShowingAppPicker = false

    var body: some View {
        Section {
            let apps = terminalApps.listedApps()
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
        } header: {
            Text(L10n.tr("settings.terminalApps"))
        } footer: {
            Text(L10n.tr("settings.terminalApps.hint"))
        }
    }
}
