import SwiftUI

struct RecordTransition: Hashable {
    let page: String
    let id: UUID
}

extension View {
    @ViewBuilder func recordTransition(_ key: RecordTransition, in namespace: Namespace.ID,
                                       enabled: Bool, destination: Bool = false) -> some View {
        if #available(iOS 18, *), enabled {
            if destination {
                navigationTransition(.zoom(sourceID: key, in: namespace))
            } else {
                matchedTransitionSource(id: key, in: namespace) { source in
                    source.background(Color(uiColor: .systemBackground))
                        .clipShape(.rect(cornerRadius: 16))
                }
            }
        } else { self }
    }
}

struct RecordCopyButton: View {
    @AppStorage("settingsAccent") private var accent = MobileAccent.orange
    @Environment(\.colorScheme) private var scheme
    let copied: Bool
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(copied ? accent.color.opacity(0.15) : Color(uiColor: .tertiarySystemFill))
                Image(systemName: copied ? "checkmark" : "square.on.square")
                    .font(.system(size: 16, weight: copied ? .bold : .medium))
                    .foregroundStyle(copied ? accent.ink(scheme) : Color(uiColor: .secondaryLabel))
                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
            }
            .frame(width: 35, height: 35)
            .frame(width: 44, height: 44).contentShape(Circle())
            .animation(reduceMotion ? nil : .snappy(duration: 0.23), value: copied)
        }.buttonStyle(CopyPress())
            .accessibilityLabel(Text(LocalizedStringKey(copied ? "copied" : "copy")))
    }

    private struct CopyPress: ButtonStyle {
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.86 : 1)
                .opacity(configuration.isPressed ? 0.68 : 1)
                .animation(reduceMotion ? nil : .spring(duration: 0.25, bounce: 0.34), value: configuration.isPressed)
        }
    }
}

struct RecordMetadata: View {
    let row: Record
    var body: some View {
        HStack(spacing: 6) {
            if row.pinned {
                Image(systemName: "pin.fill").rotationEffect(.degrees(30)).foregroundStyle(.tint)
                    .accessibilityLabel(Text("pin"))
            } else {
                Image(systemName: symbol).font(.caption.weight(.medium))
            }
            Text(row.sourceTitle).truncationMode(.tail)
            if !row.group.isEmpty {
                Text(verbatim: "·")
                Text(row.group).layoutPriority(-1)
            }
            Text(verbatim: "·")
            Text(row.lastUsed ?? row.created, format: .relative(presentation: .named))
        }.font(.footnote).foregroundStyle(.secondary).lineLimit(1)
    }

    private var symbol: String {
        if row.phrase { return "text.bubble" }
        if row.localOnly { return "lock" }
        switch row.kind {
        case "link": return "link"
        case "image": return "photo"
        case "file": return "doc"
        default: return "text.alignleft"
        }
    }
}
