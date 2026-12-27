import SwiftUI
import AppKit

struct IgnoredAppsSection: View {
    @State private var ignoredAppsManager = IgnoredAppsManager.shared
    @State private var isShowingAppPicker = false

    var body: some View {
        SettingsGroup {
            sectionContent
        } header: {
            Text(L10n.tr("settings.ignoredApps"))
        }
    }

    @ViewBuilder
    private var sectionContent: some View {
        if ignoredAppsManager.ignoredApps.isEmpty {
            Text(L10n.tr("settings.ignoredApps.empty"))
                .foregroundStyle(.tertiary)
                .font(.callout)
        } else {
            ForEach(ignoredAppsManager.ignoredApps, id: \.bundleID) { app in
                AppListRow(bundleID: app.bundleID, name: app.name) {
                    ignoredAppsManager.removeApp(bundleID: app.bundleID)
                }
            }
        }

        Button(L10n.tr("settings.ignoredApps.add")) {
            isShowingAppPicker = true
        }
        .pointerCursor()
        .sheet(isPresented: $isShowingAppPicker) {
            AppPickerSheet(
                title: L10n.tr("settings.ignoredApps.selectApp"),
                isExcluded: { ignoredAppsManager.isIgnored($0) },
                isPresented: $isShowingAppPicker
            ) { apps in
                for app in apps {
                    ignoredAppsManager.addApp(bundleID: app.bundleID, name: app.name)
                }
            }
        }
    }
}

// MARK: - App List Row

/// One app in a settings app list (ignored apps, terminals): icon, name, remove button.
struct AppListRow: View {
    let bundleID: String
    let name: String
    let onRemove: () -> Void

    var body: some View {
        HStack {
            appIcon
            Text(name)
            Spacer()
            Button { onRemove() } label: {
                Image(systemName: "trash")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .pointerCursor()
        }
    }

    private var appIcon: some View {
        let icon = resolveIcon(bundleID: bundleID)
        return Image(nsImage: icon)
            .resizable()
            .frame(width: 20, height: 20)
    }

    private func resolveIcon(bundleID: String) -> NSImage {
        if let path = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)?.path {
            return NSWorkspace.shared.icon(forFile: path)
        }
        return NSImage(systemSymbolName: "app", accessibilityDescription: nil)
            ?? NSImage()
    }
}

// MARK: - App Picker Sheet

/// Pick apps to add to a settings app list: running apps, or browse for one.
/// Apps already in the list (`isExcluded`) aren't offered.
struct AppPickerSheet: View {
    let title: String
    let isExcluded: (String) -> Bool
    @Binding var isPresented: Bool
    let onAdd: ([(bundleID: String, name: String)]) -> Void
    @State private var runningApps: [(bundleID: String, name: String, icon: NSImage)] = []
    @State private var selectedBundleIDs: Set<String> = []

    var body: some View {
        VStack(spacing: 0) {
            sheetHeader
            Divider()
            runningAppsList
            Divider()
            sheetFooter
        }
        .frame(width: 340, height: 400)
        .onAppear { loadRunningApps() }
    }

    private var sheetHeader: some View {
        Text(title)
            .font(.headline)
            .padding()
    }

    private var runningAppsList: some View {
        List {
            Section(L10n.tr("settings.ignoredApps.running")) {
                ForEach(Array(runningApps.enumerated()), id: \.element.bundleID) { _, app in
                    let bid = app.bundleID
                    let isSelected = selectedBundleIDs.contains(bid)
                    Button {
                        if isSelected {
                            selectedBundleIDs.remove(bid)
                        } else {
                            selectedBundleIDs.insert(bid)
                        }
                    } label: {
                        HStack {
                            Image(nsImage: app.icon)
                                .resizable()
                                .frame(width: 20, height: 20)
                            Text(app.name)
                            Spacer()
                            if isSelected {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .pointerCursor()
                }
            }
        }
    }

    private var sheetFooter: some View {
        HStack {
            Button(L10n.tr("settings.ignoredApps.browse")) {
                browseForApp()
            }
            .pointerCursor()
            Spacer()
            Button(L10n.tr("action.cancel")) {
                isPresented = false
            }
            .pointerCursor()
            if !selectedBundleIDs.isEmpty {
                Button(L10n.tr("settings.ignoredApps.add")) {
                    addSelectedApps()
                }
                .pointerCursor()
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding()
    }

    private func addSelectedApps() {
        let apps = runningApps
            .filter { selectedBundleIDs.contains($0.bundleID) }
            .map { (bundleID: $0.bundleID, name: $0.name) }
        onAdd(apps)
        isPresented = false
    }

    private func loadRunningApps() {
        let apps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app -> (bundleID: String, name: String, icon: NSImage)? in
                guard let bundleID = app.bundleIdentifier,
                      let name = app.localizedName,
                      !bundleID.contains("pastememo"),
                      !isExcluded(bundleID) else { return nil }
                return (bundleID: bundleID, name: name, icon: app.icon ?? NSImage())
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        runningApps = apps
    }

    private func browseForApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true

        guard panel.runModal() == .OK else { return }
        let apps = panel.urls.compactMap { url -> (bundleID: String, name: String)? in
            guard let bundle = Bundle(url: url),
                  let bundleID = bundle.bundleIdentifier else { return nil }
            let name = bundle.infoDictionary?["CFBundleName"] as? String
                ?? url.deletingPathExtension().lastPathComponent
            return (bundleID: bundleID, name: name)
        }
        onAdd(apps)
        isPresented = false
    }
}
