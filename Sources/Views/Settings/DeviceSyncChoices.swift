import SwiftUI
import CloudKit
import Security

struct DeviceSyncChoices: View {
    var invite: () -> Void
    @Environment(\.settingsPalette) private var palette
    @Environment(\.settingsLayout) private var layout
    @State private var checking = false
    @State private var status: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.tr("devices.methods")).font(.system(size: 16, weight: .semibold))
                .padding(.horizontal, 4).accessibilityAddTraits(.isHeader)
            let flow = layout.small ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 14))
            flow {
                option(symbol: "laptopcomputer.and.iphone", title: "direct", action: "devices.pair", perform: invite)
                option(symbol: "icloud", title: "cloud", action: "devices.check", perform: checkAccount)
            }
            .fixedSize(horizontal: false, vertical: true)
            if let status {
                Text(L10n.tr(status)).fixedSize(horizontal: false, vertical: true)
                    .font(.callout).foregroundStyle(palette.muted).padding(.horizontal, 4)
            }
            Label(L10n.tr("devices.files"), systemImage: "arrow.left.arrow.right")
                .font(.callout).foregroundStyle(palette.muted).padding(.horizontal, 4)
        }
    }

    private func option(symbol: String, title: String, action: String, perform: @escaping () -> Void) -> some View {
        let tint = title == "cloud" ? Color.pm(0x268bdc) : palette.accent
        return VStack(alignment: .leading, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 28, weight: .medium))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(tint.gradient)
                .frame(width: 56, height: 53)
                .background(tint.opacity(0.12), in: .rect(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(tint.opacity(0.13)))
                .accessibilityHidden(true)
            Text(L10n.tr("devices." + title)).font(.system(size: 21, weight: .semibold))
            Text(L10n.tr("devices." + title + ".hint"))
                .lineSpacing(3).font(.system(size: 13)).foregroundStyle(palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            HStack {
                Button(L10n.tr(action), action: perform)
                    .buttonStyle(.bordered).controlSize(.large)
                    .disabled(title == "cloud" && checking)
                if title == "cloud" && checking { ProgressView().controlSize(.small) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(22)
        .background(
            RadialGradient(colors: [tint.opacity(0.085), .clear], center: .topLeading, startRadius: 0, endRadius: 300),
            in: .rect(cornerRadius: 15))
        .settingsCard()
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
