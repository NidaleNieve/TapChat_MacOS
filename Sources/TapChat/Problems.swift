import Foundation
import Network

// What went wrong with an answer, read back from its error text (errors are
// saved as text, so this also works for chats from before): for a fitting
// hint, a button to fix it, and the pet's reaction.
enum AnswerProblem: Equatable {
    case stopped, usageLimit, signedOut, missingTool, offline, other

    // The first line of an answer that failed for lack of a connection.
    static let offlineHint = "Couldn't connect. Check your internet connection, then try again."

    init(_ error: String) {
        let first = error.prefix { $0 != "\n" }
        if error == "Stopped." { self = .stopped }
        else if first == Self.offlineHint { self = .offline }
        else if first.hasSuffix(" usage limit reached.") { self = .usageLimit }
        else if first.hasPrefix("Claude Code isn't signed in.") || first.hasPrefix("Codex isn't signed in.") { self = .signedOut }
        else if first.hasPrefix("Claude Code CLI not found.") || first.hasPrefix("Codex CLI not found.") { self = .missingTool }
        else { self = .other }
    }

    // Setup can fix it (sign in, or install the tool).
    var setupFixes: Bool { self == .signedOut || self == .missingTool }

    // A CLI's own words for a failed connection, or the Mac being offline
    // when it failed (then even "stopped responding" was the network).
    static func looksOffline(_ message: String) -> Bool {
        if Connectivity.offline { return true }
        return message.range(of: #"ENOTFOUND|ECONNREFUSED|ECONNRESET|ETIMEDOUT|EAI_AGAIN|getaddrinfo|network is unreachable|could ?n[o']t resolve|failed to resolve|dns error|fetch failed|socket hang up|connection (error|refused|reset|failed|timed out)|error sending request|unable to connect|no internet|internet connection appears to be offline"#,
                             options: [.regularExpression, .caseInsensitive]) != nil
    }
}

// Whether the Mac has a network connection at all. Watched from launch (a
// system callback when it changes; nothing runs in between).
enum Connectivity {
    private static let monitor = NWPathMonitor()
    private static let lock = NSLock()
    nonisolated(unsafe) private static var satisfied = true
    nonisolated(unsafe) private static var started = false

    static func start() {
        lock.lock(); defer { lock.unlock() }
        guard !started else { return }
        started = true
        monitor.pathUpdateHandler = { path in
            lock.lock(); satisfied = path.status == .satisfied; lock.unlock()
        }
        monitor.start(queue: DispatchQueue(label: "connectivity", qos: .utility))
    }

    // Known to be offline (unknown counts as online).
    static var offline: Bool {
        lock.lock(); defer { lock.unlock() }
        return started && !satisfied
    }
}
