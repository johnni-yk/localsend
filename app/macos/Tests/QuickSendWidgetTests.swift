import CoreGraphics
import Foundation

@main
struct QuickSendWidgetTests {
    static func main() throws {
        let now = Date(timeIntervalSince1970: 1000)
        let snapshot = QuickSendWidgetSnapshot(status: .online, checkedAt: now, alias: nil)
        precondition(snapshot.status(at: now.addingTimeInterval(599)) == .online)
        precondition(snapshot.status(at: now.addingTimeInterval(600)) == .unknown)
        precondition(QuickSendWidgetSnapshot(status: .offline, checkedAt: nil, alias: nil).status(at: now) == .unknown)

        let decoder = JSONDecoder()
        let named = try decoder.decode(QuickSendWidgetSnapshot.self, from: Data(#"{"status":"online","alias":"我的手机"}"#.utf8))
        let encoded = try JSONEncoder().encode(named)
        let payload = try JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        precondition(payload?["alias"] as? String == "我的手机", "The widget snapshot must preserve the device name")
        let legacy = try decoder.decode(QuickSendWidgetSnapshot.self, from: Data(#"{"status":"online","checkedAt":0}"#.utf8))
        precondition(legacy.status(at: Date(timeIntervalSinceReferenceDate: 0)) == .online)

        var routes = QuickSendWidgetRoutes()
        precondition(!routes.hasPendingHistory)
        precondition(routes.accept(URL(string: "localsend-quick-send://history")!) == nil)
        precondition(routes.hasPendingHistory)
        precondition(routes.markReady() == .history)
        precondition(!routes.hasPendingHistory)
        precondition(routes.markReady() == nil)
        precondition(routes.accept(URL(string: "localsend-quick-send://main")!) == .main)
        precondition(routes.accept(URL(string: "localsend-quick-send://history?files=1")!) == nil)
        precondition(routes.accept(URL(string: "https://history")!) == nil)
        let sizedHistory = QuickSendWidgetRoute.historyURL(widgetWidth: 154.6)
        precondition(QuickSendWidgetRoute.historyWidgetWidth(in: sizedHistory) == 155)
        precondition(routes.accept(sizedHistory) == .history)
        precondition(routes.accept(URL(string: "localsend-quick-send://history?width=155&files=1")!) == nil)
        precondition(routes.accept(URL(string: "localsend-quick-send://history?width=999")!) == nil)

        let screen = CGRect(x: -900, y: 30, width: 900, height: 600)
        let panel = CGSize(width: 378, height: 356)
        let right = QuickSendHistoryAnchor(click: CGPoint(x: -700, y: 500), widgetWidth: 155)
        precondition(right.origin(panel: panel, visibleFrame: screen) == CGPoint(x: -646, y: 174))
        let left = QuickSendHistoryAnchor(click: CGPoint(x: -50, y: 300), widgetWidth: 155)
        precondition(left.origin(panel: panel, visibleFrame: screen) == CGPoint(x: -577, y: 30))
        let narrow = CGRect(x: -900, y: 30, width: 450, height: 600)
        precondition(right.origin(panel: panel, visibleFrame: narrow) == CGPoint(x: -900, y: 174))
        precondition(QuickSendHistoryAnchor.clamp(.zero, panel: panel, to: screen) == CGPoint(x: -378, y: 30))

        var coldLaunch = QuickSendWidgetRoutes()
        let sendURL = URL(string: "localsend-quick-send://send")!
        precondition(coldLaunch.accept(sendURL) == nil)
        precondition(coldLaunch.markReady()?.url == sendURL, "A widget click must open Quick Send after startup")
        precondition(coldLaunch.accept(sendURL)?.url == sendURL)
    }
}
