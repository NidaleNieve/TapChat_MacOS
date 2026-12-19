import Foundation
import CoreGraphics
import Testing
@testable import TapChat

private func withAttachmentFolder(_ body: (URL) throws -> Void) throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try body(folder)
}

@Test func attachmentImportPreservesOrderAndCopiesLinkContents() throws {
    try withAttachmentFolder { directory in
        let names = ["a.txt", "b.txt", String(repeating: "c", count: 250) + ".txt", "d.txt"]
        let paths = names.map { directory.appendingPathComponent($0) }
        for file in paths { try Data(file.lastPathComponent.utf8).write(to: file) }
        let link = directory.appendingPathComponent("linked.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: paths[0])
        let result = Attachments.importFiles(paths + [link, URL(fileURLWithPath: "/dev/null")], into: directory)
        #expect(result.map(\.name) == names + ["linked.txt"])
        try FileManager.default.removeItem(at: paths[0])
        let copy = try #require(result.last)
        #expect(extractText(copy.url) == names[0])
    }
}

@Test func unicodeAttachmentsAndLargeText() throws {
    try withAttachmentFolder { directory in
        for (i, encoding) in [String.Encoding.utf16, .utf32, .utf8].enumerated() {
            let path = directory.appendingPathComponent("\(i).txt")
            let sample = "Þetta er próf 🎈"
            try sample.write(to: path, atomically: false, encoding: encoding)
            #expect(extractText(path) == sample)
        }
        let path = directory.appendingPathComponent("long.txt")
        let part = String(repeating: "😺", count: 200_000)
        try Data((part + "stop").utf8).write(to: path)
        #expect(extractText(path) == part + "\n…(truncated)")
        try Data([0, 0, 1, 2]).write(to: path)
        #expect(extractText(path).contains("Binary"))
    }
}

@Test func externalPDFDoesNotExposeItsFolder() throws {
    try withAttachmentFolder { directory in
        let file = directory.appendingPathComponent("outside.pdf")
        var rect = CGRect(x: 0, y: 0, width: 100, height: 100)
        let pdf = try #require(CGContext(file as CFURL, mediaBox: &rect, nil))
        pdf.beginPDFPage(nil)
        pdf.endPDFPage()
        pdf.closePDF()
        let external = Attachment(name: file.lastPathComponent, kind: .file, path: file.path)
        let input = Message(role: .user, text: "Read", attachments: [external])
        let request = RunRequest(model: "test", webSearch: false, history: [], question: input)
        #expect(request.readableDirs.isEmpty)
        for part in promptParts(request) {
            if case .text(let text) = part { #expect(!text.contains(directory.path)) }
        }
    }
}

@Test func failedSavePreservesExistingDocument() throws {
    try withAttachmentFolder { directory in
        let old = directory.appendingPathComponent("old.txt")
        let new = directory.appendingPathComponent("new.txt")
        try Data("original".utf8).write(to: old)
        #expect(throws: (any Error).self) { try MadeFiles.saveCopy(from: new, to: old) }
        #expect(try Data(contentsOf: old) == Data("original".utf8))
        try Data("replacement".utf8).write(to: new)
        try MadeFiles.saveCopy(from: new, to: old)
        #expect(try Data(contentsOf: old) == Data("replacement".utf8))
        #expect(MadeFiles.canOpen(old))
        let link = directory.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: old)
        #expect(!MadeFiles.canOpen(link))
    }
}

@Test func generatedFileNamesFitFilesystem() {
    let name = FileInfo.safeName("../../" + String(repeating: "🏔️", count: 100) + ".docx")
    #expect(name.utf8.count <= 240)
    #expect(name.hasSuffix(".docx"))
    #expect(!name.contains("/"))
    #expect(FileInfo.safeName("/") == "file.txt")
}

@Test func fileCardsKeepLiteralPercentAndPunctuation() throws {
    try withAttachmentFolder { directory in
        let names = ["Budget 2026.txt", "Budget%202026.txt", "Expenses!"]
        let files = names.map { directory.appendingPathComponent($0) }
        for file in files { try Data().write(to: file) }
        let tags = files.map { "<file>\($0.absoluteString)</file>" }.joined(separator: "\n")
        #expect(MadeFiles.find(tags, since: .distantFuture).map(\.lastPathComponent) == names)
        let literal = "<file>\(files[1].path)</file>"
        #expect(MadeFiles.find(literal, since: .distantFuture).map(\.lastPathComponent) == [names[1]])
    }
}

@Test func finderAliasCopiesAndUnavailableTargets() throws {
    try withAttachmentFolder { root in
        let source = root.appendingPathComponent("source.txt")
        let alias = root.appendingPathComponent("alias")
        try Data("original".utf8).write(to: source)
        let bookmark = try source.bookmarkData(options: .suitableForBookmarkFile)
        try URL.writeBookmarkData(bookmark, to: alias)
        #expect(!Attachments.available(alias))
        let snapshot = try #require(Attachments.importFile(alias, into: root))
        #expect(snapshot.kind == .file)
        try FileManager.default.removeItem(at: source)
        #expect(extractText(snapshot.url) == "original")
        #expect(Attachments.importFile(alias, into: root) == nil)
    }
}

@Test func replacedFolderCannotRedirectHistory() throws {
    try withAttachmentFolder { root in
        let fm = FileManager.default
        let dir = root.appendingPathComponent("selected")
        let other = root.appendingPathComponent("other")
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        try fm.createDirectory(at: other, withIntermediateDirectories: false)
        let folder = try #require(Attachments.importFile(dir, into: root))
        let file = Attachment(name: "test.txt", kind: .file, path: dir.appendingPathComponent("test.txt").path)
        let request = RunRequest(model: "test", webSearch: false, history: [],
                                 question: Message(role: .user, text: "Read", attachments: [folder, file]))
        #expect(request.readableDirs == [folder.path])
        try Data("unrelated".utf8).write(to: other.appendingPathComponent("test.txt"))
        try fm.removeItem(at: dir)
        try fm.createSymbolicLink(at: dir, withDestinationURL: other)
        #expect(request.readableDirs.isEmpty)
        #expect(!file.isAvailable)
        for part in promptParts(request) {
            if case .text(let text) = part { #expect(!text.contains("unrelated")) }
        }
    }
}

@MainActor @Test func thumbnailCancellationReleasesCallbacksImmediately() throws {
    final class Probe {}
    let path = "/tmp/\(UUID()).png"
    weak var observed: Probe?
    var tickets: [UUID] = []
    for _ in 0..<500 {
        let probe = Probe()
        observed = probe
        let id = Thumbnails.load(path) { [probe] _ in
            _ = withExtendedLifetime(probe) { Issue.record("Cancelled callback ran") }
        }
        tickets.append(try #require(id))
    }
    #expect(observed != nil)
    for id in tickets { Thumbnails.cancel(path, id: id) }
    #expect(observed == nil)
}

@MainActor @Test func panoramicThumbnailsRetainOnlyVisibleSquarePixels() throws {
    for (width, height) in [(2048, 108), (108, 2048), (4096, 1), (256, 256)] {
        let ctx = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                         bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let path = UUID().uuidString
        Thumbnails.store(try #require(ctx.makeImage()), for: path)
        let cached = try #require(Thumbnails.cached(path))
        let representation = try #require(cached.representations.first)
        #expect(representation.pixelsWide == min(108, width, height))
        #expect(representation.pixelsHigh == representation.pixelsWide)
    }
}
