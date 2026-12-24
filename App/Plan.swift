import AppKit

/// The App Store behind the plan. A build from source has none, and it locks nothing.
struct Shop {
    struct Offer: Equatable {
        let price: String
        let hasTrial: Bool
    }

    var start: (@escaping @MainActor (Plan.State) -> Void) -> Void
    var offer: () async throws -> Offer
    /// False when the person cancels.
    var buy: () async throws -> Bool
    var restore: () async throws -> Void
}

/// The yearly plan. Without it, the history still opens, but nothing new goes in.
@MainActor final class Plan {
    enum State: Equatable {
        case unknown, none
        case active(until: Date?, isTrial: Bool, renews: Bool)
    }

    static let changed = Notification.Name("RequeuePlanChanged")
    static let terms = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!
    static let privacy = URL(string: "https://sudohnim.com/privacy")!
    static let manage = URL(string: "https://apps.apple.com/account/subscriptions")!

    struct Look: Equatable {
        var state = State.unknown
        var offer: Shop.Offer?
        var isBusy = false
        var problem = ""
    }

    let shop: Shop?
    private(set) var look = Look() {
        didSet { if look != oldValue { NotificationCenter.default.post(name: Self.changed, object: self) } }
    }
    /// An unknown plan locks nothing, because the App Store can be out of reach.
    var isLocked: Bool { look.state == .none }

    init(shop: Shop?) { self.shop = shop }

    func start() {
        shop?.start { [weak self] state in
            switch state {
            case .unknown: Analytics.plan = "unknown"
            case .none: Analytics.plan = "none"
            case .active(_, let isTrial, _): Analytics.plan = isTrial ? "trial" : "yearly"
            }
            self?.look.state = state
        }
    }

    func ask() async {
        guard look.offer == nil else { return }
        await run { [self] in look.offer = try await shop?.offer() }
    }

    func buy() async {
        let hadTrial = look.offer?.hasTrial == true
        await run { [self] in
            let bought = try await shop?.buy() == true
            Analytics.send(bought ? "plan started" : "purchase cancelled", ["trial": hadTrial])
        }
    }

    func restore() async {
        await run { [self] in
            try await shop?.restore()
            Analytics.send("purchases restored", ["found": look.state != .none])
            if look.state == .none { look.problem = "This Apple Account has no plan." }
        }
    }

    private func run(_ work: () async throws -> Void) async {
        guard !look.isBusy else { return }
        look.isBusy = true
        look.problem = ""
        do { try await work() } catch {
            Analytics.report("the App Store did not answer", error)
            look.problem = "The App Store does not answer. Try again."
        }
        look.isBusy = false
    }
}

final class PlanView: NSStackView {
    private let plan: Plan

    init(_ plan: Plan) {
        self.plan = plan
        super.init(frame: .zero)
        show()
        NotificationCenter.default.addObserver(self, selector: #selector(show), name: Plan.changed, object: plan)
        Task { await plan.ask() }
    }

    required init?(coder: NSCoder) { nil }

    @objc private func show() {
        let look = plan.look, title: String, text: String, main: LargeButton
        if case .active(let until, let isTrial, let renews) = look.state {
            let day = until?.formatted(date: .long, time: .omitted) ?? "later"
            title = isTrial ? "Your free trial is on" : "You have Requeue Yearly"
            text = renews ? "It renews on \(day)\(look.offer.map { " for \($0.price)" } ?? ""). You can cancel before then in the App Store."
                : "It ends on \(day). Your copies stay on this Mac."
            main = LargeButton("Manage Plan…") { System.open(Plan.manage) }
        } else if let offer = look.offer {
            title = offer.hasTrial ? "Try Requeue free for 14 days" : "Keep what you copy"
            text = "Requeue Yearly is \(offer.price) a year\(offer.hasTrial ? " after the trial" : ""). It renews each year until you cancel in the App Store."
            main = LargeButton(look.isBusy ? "One Moment…" : offer.hasTrial ? "Start Free Trial" : "Subscribe") { [plan] in
                Task { await plan.buy() }
            }
            main.isEnabled = !look.isBusy
        } else {
            title = "Requeue Yearly"
            text = look.isBusy ? "Requeue asks the App Store for the price." : "Your copies are safe on this Mac."
            main = LargeButton(look.isBusy ? "One Moment…" : "Try Again") { [plan] in Task { await plan.ask() } }
            main.isEnabled = !look.isBusy
        }
        let links = [
            PillButton("Restore") { [plan] _ in Task { await plan.restore() } },
            PillButton("Terms") { _ in System.open(Plan.terms) },
            PillButton("Privacy") { _ in System.open(Plan.privacy) },
        ]
        for link in links { link.tint = Theme.onGlass }
        let row = NSStackView(views: links)
        row.spacing = 0
        let hint = label(look.problem, .systemFont(ofSize: 13), Theme.alert)
        hint.isHidden = look.problem.isEmpty
        let controls = NSStackView(views: [main, row, hint])
        controls.orientation = .vertical
        controls.spacing = 6
        setViews([Banner(title, text, controls)], in: .center)
    }
}
