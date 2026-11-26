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

    var url: URL { URL(string: "\(Self.scheme)://\(rawValue)")! }
}

struct QuickSendWidgetRoutes {
    private var isReady = false
    private var pending: QuickSendWidgetRoute?

    var hasPendingHistory: Bool { pending == .history }

    mutating func accept(_ url: URL) -> QuickSendWidgetRoute? {
        guard url.scheme == QuickSendWidgetRoute.scheme,
              let host = url.host,
              let route = QuickSendWidgetRoute(rawValue: host),
              route.url == url else { return nil }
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
