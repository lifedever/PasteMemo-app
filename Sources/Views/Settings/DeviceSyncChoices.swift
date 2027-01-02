import SwiftUI
import CloudKit
import Security

/// Setup selection only. No pairing or data transfer until authorized.
enum RecordSyncMethod: String, CaseIterable {
    case direct, cloud
    var title: String { "devices." + rawValue }
    var detail: String { title + ".hint" }
}

struct DeviceSyncChoices: View {
    var invite: () -> Void
    @Environment(\.settingsPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("recordSyncMethod") private var method = RecordSyncMethod.direct

    var body: some View {
        VStack(spacing: 15) {
            Picker(L10n.tr("devices.methods"), selection: $method) {
                ForEach(RecordSyncMethod.allCases, id: \.self) { choice in
                    Text(L10n.tr(choice.title)).tag(choice)
                }
            }
            .labelsHidden().pickerStyle(.segmented).controlSize(.large)
            .frame(maxWidth: 340)
            .accessibilityLabel(L10n.tr("devices.methods"))
            SyncArtwork(cloud: method == .cloud)
                .padding(.vertical, 5)
                .accessibilityHidden(true)
            VStack(spacing: 6) {
                Text(L10n.tr(method.detail)).font(.system(size: 14, weight: .medium))
                    .foregroundStyle(palette.ink)
                Text(L10n.tr("devices.files")).font(.system(size: 13)).foregroundStyle(palette.muted)
            }
            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 470)
            if method == .direct {
                Button(action: invite) {
                    Label(L10n.tr("devices.pair"), systemImage: "qrcode").padding(.horizontal, 10)
                }.buttonStyle(.borderedProminent).controlSize(.large)
            } else {
                CloudAccountCheck()
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: method)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16).padding(.top, 5).padding(.bottom, 20)
    }
}

private struct CloudAccountCheck: View {
    @Environment(\.settingsPalette) private var palette
    @State private var checking = false
    @State private var status: String?

    var body: some View {
        HStack {
            Button(L10n.tr("devices.check"), action: checkAccount)
                .buttonStyle(.borderedProminent).controlSize(.large).disabled(checking)
            if checking { ProgressView().controlSize(.small) }
        }
        if let status {
            Text(L10n.tr(status)).font(.callout).foregroundStyle(palette.muted)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func checkAccount() {
        let identifier = "iCloud.com.lifedever.pastememo"
        guard let task = SecTaskCreateFromSelf(nil),
              let containers = SecTaskCopyValueForEntitlement(task, "com.apple.developer.icloud-container-identifiers" as CFString, nil) as? [String],
              containers.contains(identifier) else {
            status = "devices.cloud.unavailable"
            return
        }
        checking = true
        status = nil
        Task {
            defer { checking = false }
            do {
                switch try await CKContainer(identifier: identifier).accountStatus() {
                case .available: status = "devices.cloud.available"
                case .noAccount: status = "devices.cloud.login"
                default: status = "devices.cloud.unavailable"
                }
            } catch { status = "devices.cloud.unavailable" }
        }
    }
}

private struct SyncArtwork: View {
    let cloud: Bool
    @Environment(\.settingsPalette) private var palette

    var body: some View {
        ZStack {
            RadialGradient(colors: [(cloud ? Color.pm(0x419ff5) : palette.accent).opacity(0.16), .clear],
                           center: .center, startRadius: 0, endRadius: 107)
                .frame(width: 225, height: 220)
                .offset(x: 54)
            HStack(alignment: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    display(width: 159, height: 98, radius: 8, bezel: 4)
                    Capsule().fill(.linearGradient(colors: [.gray, .white, .gray, .white, .gray],
                                                  startPoint: .leading, endPoint: .trailing))
                        .frame(width: 185, height: 5)
                        .overlay(alignment: .top) {
                            Capsule().fill(.black.opacity(0.25)).frame(width: 28, height: 2)
                        }
                }
                Capsule().fill(palette.muted.opacity(0.24)).frame(width: 76, height: 2)
                    .overlay {
                        Image(systemName: cloud ? "icloud.fill" : "arrow.left.arrow.right")
                            .font(.system(size: 21, weight: .semibold))
                            .foregroundStyle(cloud ? Color.pm(0x248bef) : palette.accent)
                            .contentTransition(.symbolEffect(.replace))
                            .frame(width: 46, height: 46)
                            .background(.regularMaterial, in: .circle)
                            .overlay(Circle().strokeBorder(.white.opacity(0.48)))
                            .shadow(color: .black.opacity(0.09), radius: 5, y: 3)
                    }.offset(x: -6, y: -52)
                display(width: 54, height: 110, radius: 11, bezel: 3)
                    .overlay(alignment: .top) {
                        Capsule().fill(.black).frame(width: 16, height: 4).padding(.top, 5)
                    }.offset(x: -12)
            }
            .shadow(color: .black.opacity(0.14), radius: 6, y: 5)
        }
        .frame(height: 148)
    }

    private func display(width: CGFloat, height: CGFloat, radius: CGFloat, bezel: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return shape.fill(Color.pm(0x19191c))
            .overlay {
                (palette.dark ? SettingsArtwork.desktopDark : .desktop).image
                    .scaledToFill().frame(width: width - 2 * bezel, height: height - 2 * bezel)
                    .clipShape(RoundedRectangle(cornerRadius: radius - bezel))
                    .overlay {
                        if let icon = MobileAppBanner.icon {
                            Image(nsImage: icon).resizable().interpolation(.high)
                                .frame(width: width > 100 ? 48 : 27, height: width > 100 ? 48 : 27)
                                .shadow(color: .black.opacity(0.14), radius: 3, y: 2)
                        }
                    }
            }
            .overlay(shape.strokeBorder(.gray.gradient, lineWidth: 1))
            .frame(width: width, height: height)
    }
}
