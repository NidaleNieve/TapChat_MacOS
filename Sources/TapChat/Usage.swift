import Foundation

// A provider's 5-hour and weekly windows, as each CLI last reported them.
struct Usage: Codable, Equatable {
    var provider: Provider
    var fiveHourPercent: Double
    var resetsAt: Date?
    var weekPercent: Double?
    var weekResetsAt: Date?
    // Out of the 5-hour or the weekly allowance right now.
    var limitReached: Bool
    var checkedAt = Date()
    // Older cached readings recorded only the aggregate rejection flag.
    private var fiveHourRejected: Bool?
    private var weekRejected: Bool?

    // Main and side windows can receive reports out of order. An equally
    // recent limit is more useful than a stale success at the same instant.
    static func latest(_ a: Usage?, _ b: Usage?) -> Usage? {
        guard let a else { return b }
        guard let b else { return a }
        if a.checkedAt == b.checkedAt { return b.isExhausted ? b : a }
        return a.checkedAt > b.checkedAt ? a : b
    }

    // Some failed requests have no accompanying usage event. Share a short
    // rejection with the other window, without inventing a percentage or
    // claiming the account is exhausted for an entire week.
    static func rejection(_ provider: Provider, previous: Usage?, now: Date = Date()) -> Usage {
        guard var reading = previous, reading.provider == provider else { return Usage(rejected: provider, now: now) }
        if reading.isExhausted { return reading }
        guard reading.isCurrent, reading.resetsAt != nil else { return Usage(rejected: provider, now: now) }
        // A stale weekly rejection must not mask this new, unclassified one.
        if !reading.weekIsCurrent {
            reading.weekRejected = nil
            reading.weekPercent = nil
            reading.weekResetsAt = nil
        }
        reading.limitReached = true
        reading.checkedAt = now
        return reading
    }

    private init(rejected: Provider, now: Date) {
        provider = rejected
        checkedAt = now
        fiveHourPercent = 0
        limitReached = true
    }

    // rate_limit_event.rate_limit_info from `claude -p` (utilization is 0-1).
    init?(claude info: [String: Any]) {
        guard let windows = info["unifiedWindows"] as? [String: Any],
              let five = windows["five_hour"] as? [String: Any] else { return nil }
        provider = .claude
        fiveHourPercent = ((five["utilization"] as? Double) ?? 0) * 100
        resetsAt = (five["resetsAt"] as? Double).map { Date(timeIntervalSince1970: $0) }
        if let week = windows["seven_day"] as? [String: Any] {
            weekPercent = (week["utilization"] as? Double).map { $0 * 100 }
            weekResetsAt = (week["resetsAt"] as? Double).map { Date(timeIntervalSince1970: $0) }
        }
        let rejected = { (w: Any?) in ((w as? [String: Any])?["status"] as? String).map { $0 != "allowed" && $0 != "allowed_warning" } ?? false }
        fiveHourRejected = rejected(five)
        weekRejected = rejected(windows["seven_day"])
        limitReached = fiveHourRejected == true || weekRejected == true || (info["status"] as? String == "rejected")
    }

    // rateLimits from the Codex app-server (usedPercent is 0-100).
    init?(codex limits: [String: Any]) {
        guard let primary = limits["primary"] as? [String: Any] else { return nil }
        provider = .codex
        fiveHourPercent = (primary["usedPercent"] as? Double) ?? 0
        resetsAt = (primary["resetsAt"] as? Double).map { Date(timeIntervalSince1970: $0) }
        let week = limits["secondary"] as? [String: Any]
        weekPercent = week?["usedPercent"] as? Double
        weekResetsAt = (week?["resetsAt"] as? Double).map { Date(timeIntervalSince1970: $0) }
        let secondary = weekPercent ?? 0
        limitReached = !(limits["rateLimitReachedType"] is NSNull || limits["rateLimitReachedType"] == nil)
            || fiveHourPercent >= 100 || secondary >= 100
    }

    // A reading from before the window reset says nothing about now.
    private var unknownReset: Date { checkedAt.addingTimeInterval(300) }
    var isCurrent: Bool { (resetsAt ?? unknownReset) > Date() }
    var weekIsCurrent: Bool { (weekResetsAt ?? unknownReset) > Date() }
    var isExhausted: Bool {
        guard limitReached else { return false }
        let five = fiveHourRejected == true || fiveHourPercent >= 100
        let weekly = weekRejected == true || (weekPercent ?? 0) >= 100
        // An unrelated future weekly reset must not extend a five-hour block.
        if five || weekly { return (five && isCurrent) || (weekly && weekIsCurrent) }
        return isCurrent && unknownReset > Date()
    }
    // Shown (in orange) from 90% of either window; red from 95% or at the limit.
    var fiveHourShown: Double? { isCurrent && fiveHourPercent >= 90 ? fiveHourPercent : nil }
    var weekShown: Double? { weekIsCurrent ? weekPercent.flatMap { $0 >= 90 ? $0 : nil } : nil }
    var isHigh: Bool { fiveHourShown != nil || weekShown != nil || isExhausted }
    var isCritical: Bool { isExhausted || (fiveHourShown ?? 0) >= 95 || (weekShown ?? 0) >= 95 }

    // Keep provider readings and warning thresholds in units consumed.
    static func remaining(_ used: Double) -> String {
        guard used.isFinite else { return "unknown" }
        let left = 100 - min(100, max(0, used))
        if left > 0 && left < 1 { return "<1% left" }
        return "\(Int(left.rounded()))% left"
    }

    var badge: String {
        if isExhausted { return "limit" }
        return [fiveHourShown.map { "\(Self.remaining($0))" }, weekShown.map { "week \(Self.remaining($0))" }]
            .compactMap { $0 }.joined(separator: " · ")
    }

    var summary: String {
        let f = DateFormatter()
        f.timeStyle = .short
        var s: String
        if let resetsAt, isCurrent {
            s = isExhausted ? "\(provider.name) limit reached · resets \(f.string(from: resetsAt))"
                : "\(provider.name) 5-hour · \(Self.remaining(fiveHourPercent)) · resets \(f.string(from: resetsAt))"
        } else if isExhausted {
            s = "\(provider.name) limit reached"
        } else if resetsAt != nil || !isCurrent {
            // That 5-hour window is over: what's used since isn't known here.
            s = "\(provider.name): no current reading"
        } else {
            s = "\(provider.name) \(Self.remaining(fiveHourPercent))"
        }
        if let week = weekPercent, weekIsCurrent {
            f.dateStyle = .short
            s += "\nWeekly · \(Self.remaining(week))" + (weekResetsAt.map { " · resets \(f.string(from: $0))" } ?? "")
        }
        return s
    }
}
