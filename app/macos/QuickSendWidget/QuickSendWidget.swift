import SwiftUI
import WidgetKit

private struct PhoneEntry: TimelineEntry {
    let date: Date
    let status: QuickSendPhoneStatus
    let alias: String?
    let widgetWidth: CGFloat
}

private struct PhoneTimeline: TimelineProvider {
    func placeholder(in context: Context) -> PhoneEntry {
        PhoneEntry(date: .now, status: .unknown, alias: nil, widgetWidth: context.displaySize.width)
    }

    func getSnapshot(in context: Context, completion: @escaping (PhoneEntry) -> Void) {
        if context.isPreview {
            completion(PhoneEntry(date: .now, status: .online, alias: "iPhone", widgetWidth: context.displaySize.width))
        } else {
            completion(currentEntry(at: .now, snapshot: readSnapshot(), width: context.displaySize.width))
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<PhoneEntry>) -> Void) {
        let now = Date()
        let snapshot = readSnapshot()
        let entry = currentEntry(at: now, snapshot: snapshot, width: context.displaySize.width)
        var entries = [entry]
        if entry.status != .unknown, let expiresAt = snapshot?.expiresAt {
            entries.append(PhoneEntry(date: expiresAt, status: .unknown, alias: entry.alias, widgetWidth: entry.widgetWidth))
        }
        completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(300))))
    }

    private func currentEntry(at date: Date, snapshot: QuickSendWidgetSnapshot?, width: CGFloat) -> PhoneEntry {
        let status = snapshot?.status(at: date) ?? .unknown
        return PhoneEntry(date: date, status: status, alias: snapshot?.alias, widgetWidth: width)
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
            HStack(alignment: .top, spacing: 8) {
                Link(destination: QuickSendWidgetRoute.send.url) {
                    VStack(alignment: .leading, spacing: 3) {
                        PhoneGlyph(status: entry.status)
                        if let alias = entry.alias, !alias.isEmpty {
                            Text(alias)
                                .font(.system(size: 10))
                                .foregroundStyle(.white.opacity(0.75))
                                .lineLimit(1)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .accessibilityHint(Text(Locale.preferredLanguages.first?.hasPrefix("zh") == true ? "打开快捷发送" : "Opens Quick Send"))
                Spacer(minLength: 0)
                Link(destination: QuickSendWidgetRoute.historyURL(widgetWidth: entry.widgetWidth)) {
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
            ? "查看手机状态，点击手机图标打开快捷发送。"
            : "See your phone's status and click the phone icon to open Quick Send."))
        .supportedFamilies([.systemSmall])
        .contentMarginsDisabled()
    }
}
