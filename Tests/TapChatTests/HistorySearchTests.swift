import Foundation
import Testing
@testable import TapChat

@Test @MainActor func searchReadsPendingAndInvalidatesStaleSnapshots() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = ChatStore(root: root)
    defer { store.flush() }
    var chat = Chat(title:"Café",messages:[Message(role:.user,text:"blue sky")])
    store.save(chat)
    let old = store.searchSnapshot()
    chat.messages[0].text = "red sky"
    store.save(chat)
    _ = try await old.backgroundResults("blue")
    let scan = store.searchSnapshot()
    #expect(try await scan.backgroundResults("blue").isEmpty)
    #expect(try await scan.backgroundResults("cafe \"red sky\"").map(\.id) == [chat.id])
    store.delete(chat.id)
    #expect(try await store.searchSnapshot().backgroundResults("red").isEmpty)
}

@Test func largeHistorySearch() async throws {
    guard ProcessInfo.processInfo.environment["TAPCHAT_LARGE"] != nil else { return }
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    var index = [ChatSummary]()
    let encoder = JSONEncoder()
    for n in 0..<10000 {
        let chat = Chat(title:n == 7500 ? "Sky" : "Thread \(n)", messages:[Message(role:.user,text:"Café " + String(repeating:"notes ", count:100) + (n % 500 == 0 ? "sky" : "clouds"))])
        let dir = root.appendingPathComponent(chat.id.uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        try encoder.encode(chat).write(to:dir.appendingPathComponent("chat.json"))
        index.append(ChatSummary(id:chat.id,title:chat.title,updatedAt:chat.updatedAt))
    }
    let cache = HistorySearch()
    let scan = cache.snapshot(index:index,directory:root,live:[:])
    let task = Task { try await scan.backgroundResults("notes") }
    task.cancel()
    do { _ = try await task.value; Issue.record("Canceled scan returned hits") } catch is CancellationError {}
    for q in ["sky","cafe sky"] {
        let start = DispatchTime.now().uptimeNanoseconds
        let hits = try await scan.backgroundResults(q)
        print("10k search \(q) ms \(Bench.ms(start))")
        #expect(hits.count == 20)
        if q == "sky" { #expect(hits.first?.summary.title == "Sky") }
    }
}

@Test func historyKeepsOrphansAndBrokenForksReachable() {
    let root = ChatSummary(id:UUID(),title:"Topic",updatedAt:Date())
    let fork = ChatSummary(id:UUID(),title:"Branch 1",updatedAt:Date(),parentId:root.id)
    var other = ChatSummary(id:UUID(),title:"Topic 2",updatedAt:Date())
    other.parentId = other.id
    let orphan = ChatSummary(id:UUID(),title:"Orphan",updatedAt:Date(),parentId:UUID())
    let items = [fork,other,orphan,root]
    let rows = HistoryItem.group(items,collapsed:[])
    #expect(rows.map(\.id) == [root.id, fork.id, other.id, orphan.id])
    #expect(HistoryItem.group(items,collapsed:[root.id]).map(\.id) == [root.id, other.id, orphan.id])
}
