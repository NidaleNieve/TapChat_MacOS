import SwiftUI
import Testing
@testable import TapChat

@MainActor @Test func compactReview() throws {
    guard let folder = ProcessInfo.processInfo.environment["TAPCHAT_REVIEW"] else { return }
    let root = try #require(Paths.fixtureRoot)
    _ = NSApplication.shared
    func snap<V: View>(_ name: String, _ v: V, _ width: CGFloat, _ h: CGFloat, dark: Bool = false, rtl: Bool = false) throws {
        let w = NSWindow(contentRect: CGRect(x:0,y:0,width:width,height:h),styleMask:.borderless,backing:.buffered,defer:false)
        w.appearance = NSAppearance(named: dark ? .accessibilityHighContrastDarkAqua : .aqua)
        w.contentView = NSHostingView(rootView: v.padding(10).frame(width:width,height:h)
            .background(Color(nsColor:.windowBackgroundColor))
            .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)
            .environment(\.colorScheme, dark ? .dark : .light)
            .dynamicTypeSize(.accessibility3))
        Bench.settle(w,seconds:0.18)
        let path = folder + "/" + name + ".png"
        DebugHooks.snapshot(w,to:path)
        #expect(FileManager.default.fileExists(atPath:path))
    }
    let setup = SetupModel()
    setup.claude = .ready
    setup.codex = .signingIn
    setup.links[.codex] = URL(string:"https://auth.openai.com")
    setup.openPage(.codex, using:{ _ in false })
    try snap("browser",SetupView(setup:setup,flow:SetupFlow(),done:{}),420,264)
    let file = root.appendingPathComponent("Reykjavík — تقرير 2026.txt")
    try Data("Draft".utf8).write(to:file)
    defer { try? FileManager.default.removeItem(at:file) }
    try snap("file",MadeFileCard(url:file),270,150)
    try snap("dark",MadeFileCard(url:file),320,150,dark:true,rtl:true)
    let a = Approval(kind:.command,title:"Run command",detail:"rm ./Drafts/old.txt") { _ in }
    try snap("approval",ApprovalCard(approval:a,provider:"Codex",onAnswer:{_ in}),215,230,dark:true)
    let model = ChatModel(side:true)
    let attachments = (1...9).map { Attachment(name:"Report \($0).txt",kind:.file,path:file.path) }
    let msg = Message(role:.user,text:"Compare these reports",attachments:attachments)
    try snap("many",MessageRow(model:model,message:msg),415,238)
    model.findQuery = "Reykjavík"
    try snap("find", FindBar(model:model),246,80)
    let hit = ChatStore.Hit(summary:ChatSummary(id:UUID(),title:"ملاحظات الرحلة إلى Reykjavík في ديسمبر",updatedAt:Date().addingTimeInterval(-86400)),snippet:"رحلة في شهر ديسمبر",terms:["ديسمبر"])
    try snap("history",HistoryRow(model:model,hit:hit,children:42,collapsed:true,onToggle:{},onRename:{}),285,155,dark:true,rtl:true)
}
