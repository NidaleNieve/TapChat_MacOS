import Foundation
import Testing
@testable import TapChat

// Every case owns a new folder. Never initialize the shared store or read prefs.
@MainActor
struct StorageRecoveryTests {
    private func fixture(_ body: (URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try body(directory)
    }

    private func sample(_ title: String) -> Chat {
        Chat(title: title, messages: [Message(role: .user, text: title)])
    }

    @Test func rebuildsDamagedIndexAndSkipsMismatches() throws {
        try fixture { root in
            let store = ChatStore(root: root)
            let chat = sample("Recover me")
            store.save(chat)
            #expect(store.flush())
            let mismatch = store.chatsURL.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: mismatch, withIntermediateDirectories: true)
            try JSONEncoder().encode(chat).write(to: mismatch.appendingPathComponent("chat.json"))
            let index = root.appendingPathComponent("index.json")
            try Data("{".utf8).write(to: index)
            let rebuilt = ChatStore(root: root)
            #expect(rebuilt.index.map(\.id) == [chat.id])
            #expect(rebuilt.flush())
            let repaired = try JSONDecoder().decode([ChatSummary].self, from: Data(contentsOf: index))
            #expect(repaired == rebuilt.index)
            #expect(FileManager.default.fileExists(atPath: mismatch.path))
        }
    }

    @Test func persistsDeduplicationAndRepairsInterruptedRename() throws {
        try fixture { root in
            let store = ChatStore(root: root)
            var chat = sample("First")
            store.save(chat)
            #expect(store.flush())
            let row = try #require(store.index.first)
            var stale = row
            stale.updatedAt = .distantPast
            stale.title = "Stale"
            let index = root.appendingPathComponent("index.json")
            try JSONEncoder().encode([stale, row]).write(to: index)
            let clean = ChatStore(root: root)
            #expect(clean.flush())
            #expect(try JSONDecoder().decode([ChatSummary].self, from: Data(contentsOf: index)) == [row])
            chat.title = "Renamed"
            let file = store.chatsURL.appendingPathComponent(chat.id.uuidString).appendingPathComponent("chat.json")
            try JSONEncoder().encode(chat).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 0)], ofItemAtPath: index.path)
            let restored = ChatStore(root: root)
            #expect(restored.index.first?.title == chat.title)
            #expect(restored.flush())
        }
    }

    @Test func retriesOnlyLatestFailedTranscriptAndKeepsAttachments() throws {
        try fixture { root in
            let store = ChatStore(root: root)
            var chat = sample("First")
            let folder = store.chatsURL.appendingPathComponent(chat.id.uuidString)
            let blocked = folder.appendingPathComponent("chat.json")
            // A directory blocks atomic replacement even for users with elevated privileges.
            try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: true)
            try Data([1]).write(to: blocked.appendingPathComponent("blocker"))
            store.save(chat)
            chat.title = "Last"
            store.save(chat)
            for i in 0..<6 { store.save(sample(String(i))) }
            #expect(!store.flush())
            #expect(store.load(chat.id)?.title == "Last")
            try FileManager.default.removeItem(at: blocked)
            let photo = folder.appendingPathComponent("image.png")
            try Data([2]).write(to: photo)
            let interrupted = ChatStore(root: root)
            #expect(interrupted.flush())
            #expect(FileManager.default.fileExists(atPath: photo.path))
            store.retryFailedWrites()
            #expect(store.flush())
            let restored = ChatStore(root: root)
            #expect(restored.load(chat.id)?.title == "Last")
            #expect(restored.index.count == 7)
            #expect(restored.flush())
        }
    }

    @Test func deleteCancelsFailedRetryAndTemporaryChatsNeverWrite() throws {
        try fixture { root in
            let store = ChatStore(root: root)
            var chat = sample("Private")
            chat.isTemporary = true
            store.save(chat)
            #expect(store.flush())
            #expect(store.index.isEmpty)
            #expect(!store.exists(chat.id))
            chat.isTemporary = false
            let folder = store.chatsURL.appendingPathComponent(chat.id.uuidString)
            try Data().write(to: folder)
            store.save(chat)
            #expect(!store.flush())
            #expect(store.delete(chat.id))
            #expect(store.flush())
            #expect(store.load(chat.id) == nil)
            #expect(!FileManager.default.fileExists(atPath: folder.path))
        }
    }

    @Test func preservesUnreadableDraftsAndMergesAfterRecovery() throws {
        try fixture { root in
            let file = root.appendingPathComponent("drafts.json")
            let older = UUID(), newer = UUID(), removed = UUID()
            let damaged = Data("[".utf8)
            try damaged.write(to: file)
            var archive = DraftArchive(url: file)
            archive[newer] = Draft(text: "new draft")
            archive[removed] = nil
            #expect(throws: (any Error).self) { try archive.flush() }
            #expect(archive.isDirty)
            #expect(try Data(contentsOf: file) == damaged)
            let recovered = [older: Draft(text: "old draft"), newer: Draft(text: "stale"), removed: Draft(text: "removed")]
            try JSONEncoder().encode(recovered).write(to: file)
            try archive.flush()
            #expect(!archive.isDirty)
            let persisted = DraftArchive(url: file)
            #expect(persisted[older]?.text == "old draft")
            #expect(persisted[newer]?.text == "new draft")
            #expect(persisted[removed] == nil)
        }
    }
}
