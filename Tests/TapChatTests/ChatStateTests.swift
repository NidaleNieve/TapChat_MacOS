import Foundation
import Testing
@testable import TapChat

@Test func temporaryComposersNeverEnterTheDraftArchive() throws {
    let file = Attachment(name: "secret", kind: .file, path: "/example")
    let edits = [UUID(): MessageEdit(text: "private edit")]
    let replies = [ReplyNote(quote: "quote", note: "reply")]
    func snapshot(_ chat: Chat, side: Bool) -> Draft? {
        Draft.snapshot(for: chat, side: side, text: "draft", files: [file], replies: replies, note: "note", edits: edits)
    }
    var chat = Chat()
    let saved = try #require(snapshot(chat, side: false))
    let restored = try JSONDecoder().decode(Draft.self, from: JSONEncoder().encode(saved))
    #expect(restored.replyNote == "note")
    #expect(restored.allEdits == edits)
    #expect(restored.allReplies == replies)
    #expect(restored.attachments == [file])
    #expect(snapshot(chat, side: true) == nil)
    chat.isTemporary = true
    #expect(snapshot(chat, side: false) == nil)
    #expect(snapshot(chat, side: true) == nil)
}

@Test func replyNoteAloneIsADraft() throws {
    let legacy = try JSONDecoder().decode(Draft.self, from: Data(#"{"text":"","attachments":[],"editText":"","editAttachments":[]}"#.utf8))
    #expect(legacy.isEmpty)
    #expect(!Draft(replyNote: "unsent").isEmpty)
}

@Test func fallbackPreservesTheOriginalQuestionAndQueueOrder() {
    let request = Message(role: .user, text: "first")
    let failed = Message(role: .assistant, text: "")
    let later = [Message(role: .user, text: "second"), Message(role: .user, text: "third")]
    var messages = [request, failed] + later
    let queued = ChatModel.prepareFallback(&messages, answerAt: 1)
    #expect(messages == [request])
    #expect(queued == later)
    messages.append(failed)
    #expect(ChatModel.prepareFallback(&messages, answerAt: 1).isEmpty)
    #expect(messages == [request])
}

@Test func findPositionsRespectGraphemeClustersAndAccents() {
    let positions = ChatModel.matchPositions(of: "e", in: "É🌿ée")
    #expect(positions == [0, 0.5, 0.75])
    #expect(ChatModel.matchPositions(of: "z", in: "").isEmpty)
    let hits = ChatModel.matchPositions(of: "a", in: String(repeating: "a", count: 10_000))
    #expect(hits.count == 10_000)
    #expect(hits.last == 0.9999)
}

@Test func historySnippetAllowsFoldingToChangeLength() {
    let text = String(repeating: "ß", count: 100) + "\nCafé 🌿"
    #expect(ChatStore.snippet(text, term: "cafe")?.hasSuffix(" Café 🌿") == true)
    #expect(ChatStore.snippet("Café", term: "coffee") == nil)
}
