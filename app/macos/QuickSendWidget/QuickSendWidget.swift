import SwiftUI
import WidgetKit

private struct PhoneEntry: TimelineEntry {
    let date: Date
    let status: QuickSendPhoneStatus
}

private struct PhoneTimeline: TimelineProvider {
    func placeholder(in context: Context) -> PhoneEntry {
        PhoneEntry(date: .now, status: .unknown)
    }

    func getSnapshot(in context: Context, completion: @escaping (PhoneEntry) -> Void) {
        if context.isPreview {
            completion(PhoneEntry(date: .now, status: .online))
        } else {
            completion(PhoneEntry(date: .now, status: readSnapshot()?.status(at: .now) ?? .unknown))
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<PhoneEntry>) -> Void) {
        let now = Date()
        let snapshot = readSnapshot()
        let status = snapshot?.status(at: now) ?? .unknown
        var entries = [PhoneEntry(date: now, status: status)]
        if status != .unknown, let expiresAt = snapshot?.expiresAt {
            entries.append(PhoneEntry(date: expiresAt, status: .unknown))
        }
        completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(300))))
    }

    private func readSnapshot() -> QuickSendWidgetSnapshot? {
        guard let prefix = Bundle.main.object(forInfoDictionaryKey: "AppIdentifierPrefix") as? String,
              let defaults = UserDefaults(suiteName: "\(prefix)localsend.shared_group"),
              let data = defaults.data(forKey: QuickSendWidgetSnapshot.key) else { return nil }
        return try? JSONDecoder().decode(QuickSendWidgetSnapshot.self, from: data)
    }
}

private struct PhoneGlyph: View {
    let status: QuickSendPhoneStatus

    private var color: Color {
        status == .online ? Color(red: 0.68, green: 0.96, blue: 0.82) : .white.opacity(0.74)
    }

    private var accessibilityStatus: Text {
        let chinese = Locale.preferredLanguages.first?.hasPrefix("zh") == true
        switch status {
        case .online: return Text(chinese ? "手机可达" : "Phone reachable")
        case .offline: return Text(chinese ? "手机不可达" : "Phone unreachable")
        case .unknown: return Text(chinese ? "手机连接状态未确认" : "Phone status unconfirmed")
        }
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            RoundedRectangle(cornerRadius: 4)
                .fill(status == .online ? color : .clear)
                .overlay {
                    RoundedRectangle(cornerRadius: 4).strokeBorder(color, lineWidth: 1.5)
                }
                .frame(width: 15, height: 24)
                .overlay(alignment: .bottom) {
                    Capsule().fill(status == .online ? .black.opacity(0.55) : color)
                        .frame(width: 4, height: 1.25).padding(.bottom, 3)
                }
                .frame(width: 27, height: 28)

            if status == .online {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.black.opacity(0.7), color)
            } else if status == .offline {
                Capsule().fill(color).frame(width: 25, height: 1.7)
                    .rotationEffect(.degrees(-48))
                    .frame(width: 27, height: 28)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityStatus)
    }
}

private struct QuickSendWidgetView: View {
    let entry: PhoneEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                PhoneGlyph(status: entry.status)
                Spacer()
                Link(destination: QuickSendWidgetRoute.history.url) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 15, weight: .medium))
                        .frame(width: 32, height: 32)
                        .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 9))
                        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(.white.opacity(0.23)) }
                }
                .accessibilityLabel(Text(Locale.preferredLanguages.first?.hasPrefix("zh") == true ? "文件历史" : "File history"))
            }
            Spacer()
            Text("LocalSend").font(.system(size: 17, weight: .semibold)).tracking(-0.5)
        }
        .foregroundStyle(.white)
        .padding(14)
        .containerBackground(for: .widget) {
            LinearGradient(
                colors: [Color(red: 0.03, green: 0.45, blue: 0.40), Color(red: 0, green: 0.28, blue: 0.25)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        .widgetURL(QuickSendWidgetRoute.main.url)
    }
}

@main
struct QuickSendWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: QuickSendWidgetSnapshot.widgetKind, provider: PhoneTimeline()) {
            QuickSendWidgetView(entry: $0)
        }
        .configurationDisplayName("LocalSend")
        .description(Text(Locale.preferredLanguages.first?.hasPrefix("zh") == true
            ? "查看默认手机的连接状态并打开文件历史。"
            : "See the default phone's status and open file history."))
        .supportedFamilies([.systemSmall])
        .contentMarginsDisabled()
    }
}
