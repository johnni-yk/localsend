import Foundation

@main
struct QuickSendWidgetTests {
    static func main() {
        let now = Date(timeIntervalSince1970: 1000)
        let snapshot = QuickSendWidgetSnapshot(status: .online, checkedAt: now)
        precondition(snapshot.status(at: now.addingTimeInterval(599)) == .online)
        precondition(snapshot.status(at: now.addingTimeInterval(600)) == .unknown)
        precondition(QuickSendWidgetSnapshot(status: .offline, checkedAt: nil).status(at: now) == .unknown)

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
    }
}
