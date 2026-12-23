import Foundation
import MetricKit

/// Counts what people use. It never sends a copy, a name or an account.
enum Analytics {
    private static let key = "phc_qK3CDEQLmHch2zjSMy7vRUEr5QddJJVFcimuGeU8mtTG"
    static let address = URL(string: "https://us.i.posthog.com/batch/")!
    static let limit = 200

    /// A new person sees the switch in the guide before the first event leaves.
    static var isOn: () -> Bool = {
        (Preferences.home == nil || ProcessInfo.processInfo.environment["REQUEUE_ANALYTICS"] != nil)
            && Preferences.sharesUsage && Preferences.welcomed
    }
    static var plan = "none"

    private static let queue = DispatchQueue(label: "requeue.analytics", qos: .utility)
    private static var waiting: [[String: Any]] = []
    private static var counts: [String: Int] = [:]
    private static var reported: Set<String> = []
    private static var soon = false

    private static let shared: [String: Any] = {
        let info = Bundle.main.infoDictionary ?? [:], os = ProcessInfo.processInfo.operatingSystemVersion
        #if STORE
            let channel = "store"
        #else
            let channel = "source"
        #endif
        return [
            "app_version": info["CFBundleShortVersionString"] ?? "", "app_build": info["CFBundleVersion"] ?? "",
            "os_version": "\(os.majorVersion).\(os.minorVersion)", "channel": channel, "$lib": "requeue",
            "$geoip_disable": true, "$process_person_profile": false,
        ]
    }()

    /// For things that happen often. One event an hour carries the numbers.
    static func count(_ use: String) {
        guard isOn() else { return }
        queue.async { counts[use, default: 0] += 1 }
    }

    static func send(_ event: String, _ properties: [String: Any] = [:]) {
        guard isOn() else { return }
        queue.async {
            add(event, properties)
            guard !soon else { return }
            soon = true
            queue.asyncAfter(deadline: .now() + 10) {
                soon = false
                Task { await flush() }
            }
        }
    }

    /// Sends the type of an error, because its description can name a file.
    static func report(_ place: String, _ error: Error) {
        let type = "\(Swift.type(of: error)) \((error as NSError).domain) \((error as NSError).code)"
        queue.async {
            guard reported.insert(place).inserted else { return }
            send("$exception", problem(type, place, handled: true))
        }
    }

    static func problem(_ type: String, _ value: String, handled: Bool, frames: [[String: Any]] = []) -> [String: Any] {
        var item: [String: Any] = ["type": type, "value": value, "mechanism": ["handled": handled, "type": "generic"]]
        if !frames.isEmpty { item["stacktrace"] = ["type": "raw", "frames": frames] }
        return ["$exception_list": [item], "$exception_level": handled ? "error" : "fatal"]
    }

    private static func add(_ event: String, _ properties: [String: Any]) {
        waiting.append([
            "event": event, "uuid": UUID().uuidString, "distinct_id": Preferences.install,
            "timestamp": Date().ISO8601Format(), "properties": shared.merging(properties) { $1 }.merging(["plan": plan]) { $1 },
        ])
        waiting.removeFirst(max(0, waiting.count - limit))
    }

    private static func take() -> [[String: Any]] {
        if !counts.isEmpty { add("used", counts) }
        defer { (waiting, counts) = ([], [:]) }
        return waiting
    }

    /// Without a network, the events wait for the next time.
    static func flush() async {
        let events = queue.sync { take() }
        guard isOn(), !events.isEmpty else { return }
        var request = URLRequest(url: address)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: ["api_key": key, "batch": events])
            try await Relay.send(request)
        } catch { queue.sync { waiting = (events + waiting).suffix(limit) } }
    }

    static func start() {
        queue.sync {
            waiting = (Preferences.unsent.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [[String: Any]]) ?? []
        }
        Preferences.unsent = nil
        send("app started")
        MXMetricManager.shared.add(crashes)
    }

    /// A quit does not wait for the network.
    static func stop() {
        let events = queue.sync { take() }
        guard isOn(), !events.isEmpty else { return }
        Preferences.unsent = try? JSONSerialization.data(withJSONObject: events)
    }

    private static let crashes = Crashes()
}

/// macOS gives the crashes of the last start to the next one.
private final class Crashes: NSObject, MXMetricManagerSubscriber {
    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for crash in payloads.flatMap({ $0.crashDiagnostics ?? [] }) {
            let type = "Crash \(crash.exceptionType ?? 0) signal \(crash.signal ?? 0)"
            let frames = Self.frames(crash.callStackTree.jsonRepresentation())
            Analytics.send(
                "$exception",
                Analytics.problem(type, crash.terminationReason ?? "", handled: false, frames: frames)
                    .merging(["app_version": crash.applicationVersion]) { $1 })
        }
    }

    /// The thread that crashed, as names of binaries and offsets.
    static func frames(_ tree: Data) -> [[String: Any]] {
        let root = try? JSONSerialization.jsonObject(with: tree) as? [String: Any]
        let stacks = root?["callStacks"] as? [[String: Any]] ?? []
        let stack = stacks.first { $0["threadAttributed"] as? Bool == true } ?? stacks.first
        var next = (stack?["callStackRootFrames"] as? [[String: Any]])?.first, found: [[String: Any]] = []
        while let frame = next, found.count < 60 {
            let binary = frame["binaryName"] as? String ?? "?", offset = frame["offsetIntoBinaryTextSegment"] as? Int ?? 0
            found.append([
                "platform": "custom", "lang": "swift", "filename": binary, "resolved": true, "in_app": binary == "Requeue",
                "function": "\(binary) + 0x\(String(offset, radix: 16))",
            ])
            next = (frame["subFrames"] as? [[String: Any]])?.first
        }
        return found
    }
}
