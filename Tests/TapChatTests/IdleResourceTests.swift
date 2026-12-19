import AppKit
import Testing
@testable import TapChat

@MainActor
struct IdleResourceTests {
    @Test func dismissingAndCheckingVisibilityDoNotInitializePanel() throws {
        guard ProcessInfo.processInfo.environment["TAPCHAT_REVIEW"] != nil else { return }
        let root = try #require(Paths.fixtureRoot)
        defer { try? FileManager.default.removeItem(at: root) }
        _ = NSApplication.shared
        let model = ChatModel(side: true)
        let controller = PanelController(model: model)
        for _ in 0..<100 {
            #expect(!controller.isVisible)
            #expect(!controller.isKeyWindow)
            controller.updatePassThrough()
            controller.hide()
            model.clearSelection?()
        }
        #expect(controller.loadedPanel == nil)
        let window = controller.panel
        #expect(controller.panel === window)
        #expect(!window.isVisible)
    }

    @Test func idleCleanupEvictsClosedChatsWhilePreservingPendingWrites() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ChatStore(root: root)
        var chat = Chat(title: "Draft", messages: [Message(role: .user, text: "Hello")])
        store.save(chat)
        store.releaseSearchCache()
        #expect(store.load(chat.id)?.title == "Draft")
        #expect(store.flush())
        chat.title = "Saved"
        let url = store.chatsURL.appendingPathComponent(chat.id.uuidString).appendingPathComponent("chat.json")
        try JSONEncoder().encode(chat).write(to: url, options: .atomic)
        // A second store has no queued writes. Changing its disk copy
        // distinguishes a retained cache hit from a real reload.
        let reader = ChatStore(root: root)
        defer { reader.flush() }
        #expect(reader.load(chat.id)?.title == "Saved")
        chat.title = "Updated"
        try JSONEncoder().encode(chat).write(to: url, options: .atomic)
        #expect(reader.load(chat.id)?.title == "Saved")
        reader.releaseSearchCache()
        #expect(reader.load(chat.id)?.title == "Updated")
    }
}
