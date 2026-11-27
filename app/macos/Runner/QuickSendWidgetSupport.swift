import CoreGraphics
import Foundation

enum QuickSendPhoneStatus: String, Codable {
    case online
    case offline
    case unknown
}

struct QuickSendWidgetSnapshot: Codable {
    static let key = "quickSendPhoneSnapshot"
    static let widgetKind = "LocalSendQuickSend"
    static let lifetime: TimeInterval = 600

    let status: QuickSendPhoneStatus
    let checkedAt: Date?
    let alias: String?

    var expiresAt: Date? { checkedAt?.addingTimeInterval(Self.lifetime) }

    func status(at date: Date) -> QuickSendPhoneStatus {
        guard let checkedAt, let expiresAt, date >= checkedAt, date < expiresAt else { return .unknown }
        return status
    }
}

enum QuickSendWidgetRoute: String {
    static let scheme = "localsend-quick-send"
    case main
    case history
    case send

    var url: URL { URL(string: "\(Self.scheme)://\(rawValue)")! }

    static func historyURL(widgetWidth: CGFloat) -> URL {
        guard widgetWidth.isFinite, (100...500).contains(widgetWidth) else { return Self.history.url }
        return URL(string: "\(Self.history.url.absoluteString)?width=\(Int(widgetWidth.rounded()))")!
    }

    static func historyWidgetWidth(in url: URL) -> CGFloat? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let width = components.queryItems?.first?.value.flatMap(Int.init),
              (100...500).contains(width), historyURL(widgetWidth: CGFloat(width)) == url else { return nil }
        return CGFloat(width)
    }
}

struct QuickSendHistoryAnchor {
    let click: CGPoint
    let widgetWidth: CGFloat

    func origin(panel: CGSize, visibleFrame: CGRect) -> CGPoint {
        // The button is 32 points wide and 14 points from the top and trailing edges.
        let edgeOffset: CGFloat = 30
        let gap: CGFloat = 8
        let right = click.x + edgeOffset + 16 + gap
        let left = click.x + edgeOffset - 16 - widgetWidth - gap - panel.width
        let x = right + panel.width <= visibleFrame.maxX ? right : left
        return Self.clamp(CGPoint(x: x, y: click.y + edgeOffset - panel.height), panel: panel, to: visibleFrame)
    }

    static func clamp(_ origin: CGPoint, panel: CGSize, to frame: CGRect) -> CGPoint {
        CGPoint(
            x: max(frame.minX, min(origin.x, frame.maxX - panel.width)),
            y: max(frame.minY, min(origin.y, frame.maxY - panel.height))
        )
    }
}

struct QuickSendWidgetRoutes {
    private var isReady = false
    private var pending: QuickSendWidgetRoute?

    var hasPendingHistory: Bool { pending == .history }

    mutating func accept(_ url: URL) -> QuickSendWidgetRoute? {
        guard url.scheme == QuickSendWidgetRoute.scheme,
              let host = url.host,
              let route = QuickSendWidgetRoute(rawValue: host),
              route.url == url || (route == .history && QuickSendWidgetRoute.historyWidgetWidth(in: url) != nil) else { return nil }
        if isReady { return route }
        pending = route
        return nil
    }

    mutating func markReady() -> QuickSendWidgetRoute? {
        isReady = true
        defer { pending = nil }
        return pending
    }
}
