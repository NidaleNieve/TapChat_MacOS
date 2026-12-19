import SwiftUI
import Testing
@testable import TapChat

// Opt-in and offline. Measure actual SwiftUI views, layout and rasterization
// without opening the user's panel, invoking the provider or writing chats.
@MainActor @Test func measurePanel() throws {
    guard ProcessInfo.processInfo.environment["TAPCHAT_REVIEW"] != nil else { return }
    let dir = try #require(Paths.fixtureRoot)
    defer { try? FileManager.default.removeItem(at:dir) }
    _ = NSApplication.shared
    let model = ChatModel(side:true)
    let chats = [Bench.chat(exchanges:150), Bench.chat(exchanges:151)]
    let window = NSWindow(contentRect:CGRect(x:0,y:0,width:480,height:600),styleMask:.borderless,backing:.buffered,defer:false)
    let view = NSHostingView(rootView:MessagesView(model:model))
    view.sizingOptions = []
    window.contentView = view
    func time(_ name:String, _ count:Int, change:(Int)->Void) throws {
        var samples = [Double]()
        for i in 0..<count {
            let start = DispatchTime.now().uptimeNanoseconds
            change(i)
            Bench.render(window)
            try autoreleasepool {
                let rep = try #require(view.bitmapImageRepForCachingDisplay(in:view.bounds))
                view.cacheDisplay(in:view.bounds,to:rep)
            }
            samples.append(Bench.ms(start))
        }
        let values = samples.sorted()
        print("panel \(name) frames \(count) median \(values[count/2]) p95 \(values[Int(ceil(Double(count)*0.95))-1])")
    }
    try time("cold",20) { i in
        MarkdownCache.shared.removeAll()
        model.chat = chats[i%2]
    }
    Bench.settle(window,seconds:0.2)
    try time("switch",30) { i in model.chat = chats[i%2] }
    try time("resize",30) { i in window.setContentSize(NSSize(width:360 + 14*(i%15),height:600)) }
    let n = model.chat.messages.count - 1
    model.chat.messages[n].text = ""
    try time("stream",80) { i in model.chat.messages[n].text += Bench.answer(i) + "\n\n" }
    #expect(model.chat.messages[n].text.count > 40_000)
    #expect(Bench.chatScrollView(in:window) != nil)
    window.contentView = nil
    model.onWidthResize = nil
}
