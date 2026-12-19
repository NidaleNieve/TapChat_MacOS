import SwiftUI
import Testing
@testable import TapChat

@Test func windowsLineEndingsAndInterruptedFences() throws {
    let doc = MarkdownDocument()
    let first = "Café 🪴\r\n\r\n```json\r\n{\"name\":\"Ísland\"}"
    let initial = doc.update(first)
    #expect(initial.count == 2)
    #expect(initial.last?.open == true)
    let closed = doc.update(first + "\r\n```\r\n\r\nAfter")
    #expect(closed.count == 3)
    #expect(closed[0] === initial[0])
    #expect(closed[1].open == false)
    #expect(closed[1].plainTexts == ["{\"name\":\"Ísland\"}"])
    #expect(closed[2].plainTexts == ["After"])
    #expect(doc.update("Edited\n\nNew").last?.plainTexts == ["New"])
}

@Test @MainActor func wideRaggedTableDoesNotAllocateEmptyCells() {
    let headers = (0..<512).map { AttributedString("column \($0)") }
    let rows = [headers] + Array(repeating: [AttributedString("value")],count: 100)
    let text = tableText(rows)
    #expect(text.string.contains("column 511"))
    #expect(text.string.split(separator:"\n").count == 101)
    #expect(text.length < 10000)
}

@Test func hugeJSONKeepsAllText() {
    let body = "{\"data\":\"" + String(repeating:"a", count:11_000_000) + "\"}"
    let start = DispatchTime.now().uptimeNanoseconds
    let parsed = parseBlocks(body[...])
    #expect(parsed.blocks.count == 1)
    #expect(parsed.blocks.first?.plainTexts.first == body)
    #expect(CodeScanner.tokens(body,language:"json").isEmpty)
    print("11 MB JSON parse, read back and token guard ms \(Bench.ms(start))")
}

@Test @MainActor func inputCompositionOwnsReturnAndEscape() {
    _ = NSApplication.shared
    var actions = 0
    let field = ComposerTextView(text:.constant(""),height:.constant(40),maxHeight:180,focusToken:0,
        onSubmit:{ actions += 1 },onAttach:{ _ in },attachmentFolder:{ FileManager.default.temporaryDirectory },
        onEscape:{ actions += 1 },onUpWhenEmpty:{ actions += 1 })
    let coordinator = field.makeCoordinator()
    let view = NSTextView(frame:NSRect(x:0,y:0,width:300,height:44))
    for text in ["にほん","한글"] {
        let range = NSRange(location:0,length:(text as NSString).length)
        view.setMarkedText(text,selectedRange:range,replacementRange:NSRange(location:0,length:view.string.utf16.count))
        #expect(view.hasMarkedText())
        for command in [#selector(NSResponder.insertNewline(_:)), #selector(NSResponder.cancelOperation(_:)), #selector(NSResponder.moveUp(_:))] {
            let handled = coordinator.textView(view,doCommandBy:command)
            #expect(!handled)
        }
        view.unmarkText()
    }
    #expect(actions == 0)
    let handled = coordinator.textView(view,doCommandBy:#selector(NSResponder.insertNewline(_:)))
    #expect(handled && actions == 1)
}

@Test @MainActor func delayedDropStaysInOriginalChatAndOrder() {
    let chat = UUID(), edit = UUID()
    let destination = DropDestination(chat: chat, editing: edit)
    let edits = [edit:MessageEdit(text:"draft")]
    #expect(!destination.matches(chat: UUID(), edits: edits))
    #expect(!destination.matches(chat: chat, edits: [:]))
    #expect(destination.matches(chat: chat, edits: edits))
    var received = [[String]]()
    let batch = OrderedDrop(count: 3) { items in
        received.append(items.map { item in
            if case let .file(url) = item { return url.lastPathComponent }
            return "-"
        })
    }
    batch.receive(.file(URL(fileURLWithPath:"/c")), at:2)
    batch.receive(.failed, at:1)
    batch.receive(.failed, at:1)
    #expect(received.isEmpty)
    batch.receive(.file(URL(fileURLWithPath:"/a")), at:0)
    batch.receive(.failed, at:0)
    #expect(received == [["a","-","c"]])
}

@Test @MainActor func multilineComposerAndUndo() throws {
    _ = NSApplication.shared
    let w = NSWindow(contentRect:CGRect(x:0,y:0,width:320,height:160),styleMask:.borderless,backing:.buffered,defer:false)
    let view = ComposerNSTextView(frame:w.contentView!.bounds)
    w.contentView = view
    view.isRichText = false
    view.allowsUndo = true
    var submits = 0
    let field = ComposerTextView(text:.constant(""),height:.constant(40),maxHeight:180,focusToken:0,
        onSubmit:{ submits += 1 },onAttach:{ _ in },attachmentFolder:{ FileManager.default.temporaryDirectory },
        onEscape:{})
    let coordinator = field.makeCoordinator()
    let enter = #selector(NSResponder.insertNewline(_:))
    // The fixture synthesizes two key events and a paste without a run
    // loop. Give the paste its own top-level undo group as AppKit does.
    let undo = try #require(view.undoManager)
    undo.groupsByEvent = false
    undo.beginUndoGrouping()
    for key in [NSEvent.ModifierFlags.shift, .option] {
        let handled = coordinator.handleCommand(view,selector:enter,flags:key)
        #expect(handled)
    }
    #expect(submits == 0 && view.string == "\n\n")
    view.breakUndoCoalescing()
    undo.endUndoGrouping()
    let large = String(repeating:"안녕 こんにちは 🌿 ",count:5000)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.setString(large,forType:.string)
    undo.beginUndoGrouping()
    let pasted = view.readSelection(from:board,type:.string)
    undo.endUndoGrouping()
    #expect(pasted && view.string.hasSuffix(large))
    undo.undo()
    #expect(view.string == "\n\n")
}
