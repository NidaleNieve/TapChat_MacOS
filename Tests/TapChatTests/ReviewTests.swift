import SwiftUI
import Testing
@testable import TapChat

// Opt-in only. Use synthetic content so comparisons never include user messages.
@MainActor @Test func renderReview() throws {
    guard let folder = ProcessInfo.processInfo.environment["TAPCHAT_REVIEW"] else { return }
    let root = try #require(Paths.fixtureRoot)
    defer { try? FileManager.default.removeItem(at: root) }
    _ = NSApplication.shared
    func snap(_ window: NSWindow, _ name: String) {
        window.appearance = NSAppearance(named: .aqua)
        Bench.settle(window, seconds: 0.25)
        DebugHooks.snapshot(window, to: folder + "/" + name + ".png")
    }
    func card<V: View>(_ name: String, _ v: V, _ h: CGFloat) {
        let w = NSWindow(contentRect: CGRect(x: 0,y: 0,width: 400,height:h),styleMask: .borderless,backing: .buffered,defer:false)
        w.contentView = NSHostingView(rootView: v.padding(16).frame(width:400,height:h).background(Color.white))
        snap(w,name)
    }
    let setup = SetupModel()
    setup.claude = .signedOut
    setup.codex = .signedOut
    let w = NSWindow(contentRect: CGRect(x:0,y:0,width:400,height:248),styleMask:.borderless,backing:.buffered,defer:false)
    w.contentView = NSHostingView(rootView: SetupView(setup:setup,flow:SetupFlow(),done:{}).padding(.top,18).background(Color.white))
    snap(w,"setup")
    setup.codex = .notInstalled
    snap(w,"install")
    setup.codex = .signingIn
    setup.links[.codex] = URL(string:"https://example.com")
    snap(w,"pending")
    let file = root.appendingPathComponent("Notes.txt")
    try Data().write(to:file)
    card("document",MadeFileCard(url:file),110)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath:file.path)
    card("file",MadeFileCard(url:file),110)
    let model = ChatModel(side:true)
    model.findQuery = "violet"
    card("find", FindBar(model:model), 84)
    let a = Approval(kind:.command,title:"Run command",detail:"rm ./Drafts/old.txt") { _ in }
    card("approval",ApprovalCard(approval:a,provider:"Codex",onAnswer:{_ in}),190)
    let hit = ChatStore.Hit(summary: ChatSummary(id:UUID(), title:"Travel ideas for the northern lights in Iceland and Norway",updatedAt:Date().addingTimeInterval(-3600)),snippet:"Compare the train schedules and check the weather in December.",terms:["train"])
    card("history", HistoryRow(model:model,hit:hit,children:3,collapsed:true,onToggle:{},onRename:{}),122)

    // Verify real store writes only when running in the isolated fixture folder.
    let store = ChatStore.shared
    #expect(store.index.isEmpty)
    var chats = (0..<8).map { Bench.chat(exchanges: $0+1) }
    for chat in chats { store.save(chat) }
    let first = chats[0].id
    #expect(store.load(first)?.messages.count == 2)
    #expect(store.search("violet").isEmpty)
    chats[0].messages[0].text = "Violet mountain"
    store.save(chats[0])
    #expect(store.search("violet").map(\.id) == [first])
    #expect(store.index.count == 8)
    store.delete(first)
    store.flush()
    #expect(store.search("violet").isEmpty)
    #expect(store.load(first) == nil)
    #expect(store.index.count == 7)
}
