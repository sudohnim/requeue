import AppKit
import Testing

@testable import Requeue
@testable import RequeueCore

extension AppTests {
    private func page(_ name: String) async throws -> (PanelDriver, Plan) {
        let plan = Plan(shop: .fake(name))
        plan.start()
        try await until("the plan is known") { plan.look.state != .unknown }
        let driver = PanelDriver(store, plan: plan)
        driver.main.open(.settings)
        driver.control("Open plan").performClick(nil)
        return (driver, plan)
    }

    @Test func aPersonStartsTheTrial() async throws {
        let (s, plan) = try await page("none")
        try await until("the price shows") { s.texts.contains("Try Requeue free for 14 days") }
        #expect(s.texts.contains { $0.contains("$9.99 a year after the trial") } && plan.isLocked)
        s.control("Terms").performClick(nil)
        s.control("Privacy").performClick(nil)
        s.control("Start Free Trial").performClick(nil)
        try await until("the trial is on") { s.texts.contains("Your free trial is on") }
        #expect(!plan.isLocked)
        s.control("Manage Plan…").performClick(nil)
        #expect(asked == [Plan.terms, Plan.privacy, Plan.manage].map(\.absoluteString))
    }

    @Test func anOldTrialOffersOnlyThePlan() async throws {
        let (s, plan) = try await page("used")
        try await until("the price shows") { s.texts.contains("Keep what you copy") }
        s.control("Restore").performClick(nil)
        try await until("nothing is found") { s.texts.contains("This Apple Account has no plan.") }
        s.control("Subscribe").performClick(nil)
        try await until("the plan is on") { s.texts.contains("You have Requeue Yearly") }
        #expect(plan.look.problem.isEmpty)
    }

    @Test func theAppStoreCanBeAway() async throws {
        var shop = Shop.fake("none")
        shop.offer = { throw URLError(.notConnectedToInternet) }
        shop.start = { update in Task { @MainActor in update(.active(until: nil, isTrial: false, renews: false)) } }
        let plan = Plan(shop: shop)
        #expect(!plan.isLocked, "an unknown plan locks nothing")
        await plan.ask()
        let s = PanelDriver(store, plan: plan)
        s.main.open(.plan)
        try await until("the problem shows") { s.texts.contains("The App Store does not answer. Try again.") }
        s.control("Try Again").performClick(nil)
        plan.start()
        try await until("the end shows") { s.texts.contains { $0.hasPrefix("It ends on later.") } }
    }

    @Test func aBuildFromSourceHasNoPlan() {
        #expect(Shop.current == nil && Shop.live == nil)
    }

    // MARK: Analytics

    private var events: [[String: Any]] {
        requests.filter { $0.url == Analytics.address }.flatMap {
            (try? JSONSerialization.jsonObject(with: $0.httpBody!) as? [String: Any])?["batch"] as? [[String: Any]] ?? []
        }
    }

    @Test func usageDataHasNoContent() async throws {
        Analytics.isOn = { Preferences.sharesUsage }
        await Analytics.flush()
        requests = []
        let s = try openPanel("my secret")
        s.press("Search")
        s.type("m")
        s.command("c")
        Analytics.report("a place", CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: "/Users/ana/secret"]))
        Analytics.report("a place", CocoaError(.fileNoSuchFile))
        try await until("the report waits") {
            reply.0 = 200
            return true
        }
        try await Task.sleep(for: .milliseconds(50))
        reply.0 = 500
        await Analytics.flush()
        reply.0 = 200
        requests = []
        await Analytics.flush()
        #expect(events.map { $0["event"] as! String } == ["$exception", "used"], "a failed send waits for the next one")
        let used = events[1]["properties"] as! [String: Any]
        #expect(used["opened"] as? Int == 1 && used["searched"] as? Int == 1 && used["copied"] as? Int == 1)
        #expect(events[0]["distinct_id"] as? String == Preferences.install)
        #expect(!String(decoding: requests[0].httpBody!, as: UTF8.self).contains("secret"))

        Analytics.count("opened")
        Analytics.stop()
        #expect(Preferences.unsent != nil)
        Analytics.start()
        requests = []
        await Analytics.flush()
        #expect(events.map { $0["event"] as! String } == ["used", "app started"] && Preferences.unsent == nil)
        Preferences.sharesUsage = false
        Analytics.send("never")
        requests = []
        await Analytics.flush()
        #expect(requests.isEmpty)
    }
}
