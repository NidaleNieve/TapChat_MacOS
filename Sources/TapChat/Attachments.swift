import AppKit
import ImageIO
import PDFKit
import UniformTypeIdentifiers

enum Attachments {
    static let maxImageSide: CGFloat = 2048
    fileprivate static let maxTextChars = 200_000

    // Small upright images are just copies. Let their metadata checks and
    // file I/O overlap, but bound the expensive bitmap path separately.
    private static let imageConversions = DispatchSemaphore(value: 3)

    static func importFiles(_ urls: [URL], into folder: URL) -> [Attachment] {
        guard urls.count > 1 else { return urls.compactMap { importFile($0, into: folder) } }
        var results = [Attachment?](repeating: nil, count: urls.count)
        results.withUnsafeMutableBufferPointer { out in
            let workers = min(8, urls.count)
            DispatchQueue.concurrentPerform(iterations: workers) { worker in
                for i in stride(from: worker, to: urls.count, by: workers) {
                    out[i] = autoreleasepool { importFile(urls[i], into: folder) }
                }
            }
        }
        return results.compactMap { $0 }
    }

    // Keep the original name for display. Leave room for the UUID even
    // when Finder has already used the full filesystem name limit.
    private static func destination(_ folder: URL, name: String) -> URL {
        let id = UUID().uuidString
        if name.utf8.count <= 210 { return folder.appendingPathComponent(id + "-" + name) }
        let ext = (name as NSString).pathExtension
        let suffix = ext.isEmpty || ext.utf8.count > 40 ? "" : "." + ext
        return folder.appendingPathComponent(id + suffix)
    }

    // Resolve at import only. Later replacements with links (including a
    // linked parent folder) must not redirect a chat to a different target.
    static func available(_ url: URL, folder: Bool = false) -> Bool {
        guard url.isFileURL, url.resolvingSymlinksInPath().path == url.path,
              let info = try? url.resourceValues(forKeys: [.isAliasFileKey, .isRegularFileKey, .isDirectoryKey, .isReadableKey]),
              info.isAliasFile == false, info.isReadable == true else { return false }
        return folder ? info.isDirectory == true : info.isRegularFile == true
    }

    // Copy a snapshot of a linked file, never the link itself (which can
    // break on relocation or start pointing to a different document).
    static func importFile(_ source: URL, into folder: URL) -> Attachment? {
        guard source.isFileURL else { return nil }
        var url = source.resolvingSymlinksInPath()
        // Query file metadata in one pass. Resolve Finder aliases once,
        // without prompting or mounting a disconnected volume.
        let keys: Set<URLResourceKey> = [.isAliasFileKey, .isReadableKey, .isRegularFileKey, .isDirectoryKey, .fileSizeKey]
        guard var info = try? url.resourceValues(forKeys: keys) else { return nil }
        if info.isAliasFile == true {
            guard let target = try? URL(resolvingAliasFileAt: url, options: [.withoutUI, .withoutMounting]),
                  let resolved = try? target.resourceValues(forKeys: keys), resolved.isAliasFile == false else { return nil }
            url = target.resolvingSymlinksInPath()
            info = resolved
        }
        guard info.isReadable == true else { return nil }
        let name = source.lastPathComponent
        if info.isDirectory == true { return Attachment(name: name, kind: .folder, path: url.path) }
        // Pipes and devices can block even a bounded read indefinitely.
        guard info.isRegularFile == true else { return nil }
        let size = info.fileSize ?? 0
        if UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true,
           let a = importImageFile(url, into: folder) { return a }
        if size > 100 << 20 { return Attachment(name: name, kind: .file, path: url.path) }
        let dest = destination(folder, name: url.lastPathComponent)
        do { try FileManager.default.copyItem(at: url, to: dest) } catch { return nil }
        return Attachment(name: name, kind: .file, path: dest.path)
    }

    // An image file, through ImageIO: a PNG or JPEG that's small enough,
    // upright and without a location is copied as it is; anything else is decoded straight at its
    // final size (no full-size bitmap) and saved as PNG (with transparency)
    // or JPEG.
    private static func importImageFile(_ url: URL, into folder: URL) -> Attachment? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let stem = url.deletingPathExtension().lastPathComponent
        let base = stem.isEmpty ? "image" : stem
        let upright = (props[kCGImagePropertyOrientation] as? Int ?? 1) == 1
        // A photo's location would go to the model with it: re-encoded, it's dropped.
        let located = props[kCGImagePropertyGPSDictionary] != nil
        let type = CGImageSourceGetType(src) as String?
        if max(w, h) <= Int(maxImageSide), upright, !located, type == UTType.png.identifier || type == UTType.jpeg.identifier {
            let ext = type == UTType.png.identifier ? "png" : "jpg"
            let dest = destination(folder, name: "\(base).\(ext)")
            do { try FileManager.default.copyItem(at: url, to: dest) } catch { return nil }
            return Attachment(name: "\(base).\(ext)", kind: .image, path: dest.path)
        }
        imageConversions.wait()
        defer { imageConversions.signal() }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(Int(maxImageSide), max(w, h)),
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else { return nil }
        return save(cg, name: base, alpha: hasAlpha(cg), into: folder)
    }

    static func importImage(_ image: NSImage, name: String, into folder: URL) -> Attachment? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let alpha = hasAlpha(cg)
        let w = CGFloat(cg.width), h = CGFloat(cg.height)
        let scale = min(1, maxImageSide / max(w, h))
        var out = cg
        if scale < 1 {
            let size = CGSize(width: max(1, (w * scale).rounded()), height: max(1, (h * scale).rounded()))
            let info = alpha ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast
            guard let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info.rawValue) else { return nil }
            ctx.interpolationQuality = .high
            ctx.draw(cg, in: CGRect(origin: .zero, size: size))
            guard let scaled = ctx.makeImage() else { return nil }
            out = scaled
        }
        return save(out, name: (name as NSString).deletingPathExtension, alpha: alpha, into: folder)
    }

    private static func hasAlpha(_ cg: CGImage) -> Bool {
        cg.alphaInfo != .none && cg.alphaInfo != .noneSkipLast && cg.alphaInfo != .noneSkipFirst
    }

    // PNG when the image has transparency, JPEG otherwise; also makes its thumbnail.
    private static func save(_ cg: CGImage, name: String, alpha: Bool, into folder: URL) -> Attachment? {
        let base = name.isEmpty ? "image" : (name as NSString).lastPathComponent
        let ext = alpha ? "png" : "jpg"
        let dest = destination(folder, name: "\(base).\(ext)")
        let type = (alpha ? UTType.png : UTType.jpeg).identifier as CFString
        guard let out = CGImageDestinationCreateWithURL(dest as CFURL, type, 1, nil) else { return nil }
        // PNG: one fixed row filter instead of trying all five per row, the
        // slowest part of writing a PNG; files come out a little larger.
        let properties: [CFString: Any] = alpha
            ? [kCGImagePropertyPNGDictionary: [kCGImagePropertyPNGCompressionFilter: IMAGEIO_PNG_FILTER_SUB]]
            : [kCGImageDestinationLossyCompressionQuality: 0.85]
        CGImageDestinationAddImage(out, cg, properties as CFDictionary)
        guard CGImageDestinationFinalize(out) else {
            try? FileManager.default.removeItem(at: dest)
            return nil
        }
        Thumbnails.store(cg, for: dest.path)
        return Attachment(name: "\(base).\(ext)", kind: .image, path: dest.path)
    }

    // What Continuity Camera ("Import from iPhone") can hand over.
    static let deviceImportTypes: [NSPasteboard.PasteboardType] = [.png, .tiff, .pdf, .init("public.jpeg"), .init("public.heic")]

    // From the iPhone: a scanned document arrives as a PDF (kept as a file,
    // so its text is read); a photo or sketch as an image.
    static func fromDevice(_ pb: NSPasteboard, into folder: URL) -> [Attachment] {
        if pb.availableType(from: [.pdf]) != nil, let data = pb.data(forType: .pdf) {
            let url = folder.appendingPathComponent("\(UUID().uuidString.prefix(8))-Scanned Document.pdf")
            guard (try? data.write(to: url)) != nil else { return [] }
            return [Attachment(name: "Scanned Document.pdf", kind: .file, path: url.path)]
        }
        return fromPasteboard(pb, into: folder)
    }

    // Files and images on the pasteboard (copied in Finder, or a screenshot).
    static func fromPasteboard(_ pb: NSPasteboard, into folder: URL) -> [Attachment] {
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            return importFiles(urls, into: folder)
        }
        if pb.availableType(from: imageTypes) != nil, let image = NSImage(pasteboard: pb) {
            return importImage(image, name: "Pasted Image", into: folder).map { [$0] } ?? []
        }
        return []
    }

    private static let imageTypes: [NSPasteboard.PasteboardType] = [.png, .tiff, .init("public.jpeg"), .init("public.heic")]

    static func pasteboardHasAttachments(_ pb: NSPasteboard) -> Bool {
        if pb.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) { return true }
        guard pb.availableType(from: imageTypes) != nil else { return false }
        // An image and text together. Rich text apps (Pages, Word, Notes) add
        // a picture of the copied text: there the text is what's meant. A
        // copied image (browser, Preview, Photos, a screenshot) comes with at
        // most its address or name as text, or lists the image first.
        let text = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if text.isEmpty { return true }
        if let first = pb.types?.first, imageTypes.contains(first) { return true }
        if !text.contains(where: \.isWhitespace), let url = URL(string: text), url.scheme != nil { return true }
        if let html = pb.string(forType: .html), html.range(of: "<img", options: .caseInsensitive) != nil,
           html.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
               .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        return false
    }
}

// Small images for attachment chips, made once per file: a chip never
// decodes the full image. Emptied when the window has been hidden a while.
enum Thumbnails {
    // Twice the chip's 54 pt, for Retina, on the short side.
    private static let side: CGFloat = 108
    private static let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 64
        c.totalCostLimit = 3 << 20
        return c
    }()
    private static let icons: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 128
        return c
    }()
    private static let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "TapChat.thumbnails"
        queue.qualityOfService = .userInitiated
        // Decoding a second PNG concurrently can keep two full-resolution buffers live.
        queue.maxConcurrentOperationCount = 1
        return queue
    }()

    // Only the main thread owns pending requests and UI callbacks. Two
    // chips for the same attachment share a decode but cancel independently.
    private final class Pending {
        let operation = BlockOperation()
        var callbacks: [UUID: (NSImage?) -> Void] = [:]
    }
    private static var pending: [String: Pending] = [:]

    static func cached(_ path: String) -> NSImage? { cache.object(forKey: path as NSString) }

    private static func remember(_ image: NSImage, for path: String) {
        let cost = image.representations.reduce(0) { $0 + $1.pixelsWide * $1.pixelsHigh * 4 }
        cache.setObject(image, forKey: path as NSString, cost: cost)
    }

    @discardableResult
    static func load(_ path: String, done: @escaping (NSImage?) -> Void) -> UUID? {
        dispatchPrecondition(condition: .onQueue(.main))
        if let image = cached(path) { done(image); return nil }
        let id = UUID()
        if let request = pending[path] {
            request.callbacks[id] = done
            return id
        }
        let request = Pending()
        request.callbacks[id] = done
        pending[path] = request
        request.operation.addExecutionBlock { [weak request] in
            guard request != nil else { return }
            let image = autoreleasepool { make(path) }
            DispatchQueue.main.async { [weak request] in
                guard let request, pending[path] === request else { return }
                pending[path] = nil
                if let image { remember(image, for: path) }
                for done in request.callbacks.values { done(image) }
            }
        }
        queue.addOperation(request.operation)
        return id
    }

    static func cancel(_ path: String, id: UUID) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard let request = pending[path] else { return }
        request.callbacks[id] = nil
        if request.callbacks.isEmpty {
            pending[path] = nil
            request.operation.cancel()
        }
    }

    static func store(_ cg: CGImage, for path: String) {
        if let image = square(cg) { remember(image, for: path) }
    }

    // Chips always use center-aligned square aspect fill. Render just the
    // visible pixels into their own backing store. A CGImage crop alone can
    // retain the entire source, especially for very wide screenshots.
    private static func square(_ cg: CGImage) -> NSImage? {
        let edge = min(cg.width, cg.height)
        let pixels = min(Int(side), edge)
        guard pixels > 0,
              let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let scale = CGFloat(pixels) / CGFloat(edge)
        let size = CGSize(width: CGFloat(cg.width) * scale, height: CGFloat(cg.height) * scale)
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: (CGFloat(pixels) - size.width) / 2, y: (CGFloat(pixels) - size.height) / 2,
                                width: size.width, height: size.height))
        guard let small = ctx.makeImage() else { return nil }
        let points = CGFloat(pixels) / 2
        return NSImage(cgImage: small, size: NSSize(width: points, height: points))
    }

    private static func make(_ path: String) -> NSImage? {
        let url = URL(fileURLWithPath: path, isDirectory: false)
        guard Attachments.available(url),
              let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? CGFloat, let h = props[kCGImagePropertyPixelHeight] as? CGFloat else { return nil }
        // Bound the ImageIO request even for older panoramic images.
        guard w > 0, h > 0, w.isFinite, h.isFinite else { return nil }
        let long = Int(min(Attachments.maxImageSide, (max(w, h) * min(1, side / min(w, h))).rounded(.up)))
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, long),
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else { return nil }
        return square(cg)
    }

    // A file's icon: one per file type, or per file when it has no extension.
    static func icon(_ path: String) -> NSImage {
        let ext = (path as NSString).pathExtension.lowercased()
        let key = (ext.isEmpty ? path : ext) as NSString
        if let icon = icons.object(forKey: key) { return icon }
        let icon = NSWorkspace.shared.icon(forFile: path)
        icons.setObject(icon, forKey: key)
        return icon
    }

    static func removeAll() {
        dispatchPrecondition(condition: .onQueue(.main))
        pending.removeAll()
        queue.cancelAllOperations()
        cache.removeAllObjects()
        icons.removeAllObjects()
        ExtractedText.cache.removeAllObjects()
    }
}

// The text the model gets for a file attachment. Every answer sends the
// whole chat again, so it's kept (until the file changes) instead of read and
// parsed again each time; and of a plain file only the start that can be sent
// is read, not all of it (a 2 GB file was read whole, on every question).
func extractText(_ url: URL) -> String {
    guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
          attrs[.type] as? FileAttributeType == .typeRegular,
          FileManager.default.isReadableFile(atPath: url.path) else {
        return "(File is unavailable or unreadable.)"
    }
    let size = (attrs[.size] as? NSNumber)?.int64Value ?? -1
    let stamp = "\(attrs[.systemFileNumber] ?? 0)|\(size)|\((attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
    if let hit = ExtractedText.cache.object(forKey: url.path as NSString), hit.stamp == stamp { return hit.text }
    let text = readText(url)
    ExtractedText.cache.setObject(ExtractedText(stamp: stamp, text: text), forKey: url.path as NSString, cost: text.utf8.count)
    return text
}

private final class ExtractedText {
    let stamp: String, text: String
    init(stamp: String, text: String) { self.stamp = stamp; self.text = text }
    nonisolated(unsafe) static let cache: NSCache<NSString, ExtractedText> = {
        let c = NSCache<NSString, ExtractedText>()
        c.totalCostLimit = 24 << 20
        c.countLimit = 256
        return c
    }()
}

private func readText(_ url: URL) -> String {
    let limit = Attachments.maxTextChars
    var text: String?
    var cut = false
    let ext = url.pathExtension.lowercased()
    if ext == "pdf" {
        // Stop at the same prompt budget as plain files. PDFDocument.string
        // would render and concatenate every page of a long scanned book.
        if let pdf = PDFDocument(url: url) {
            if pdf.isLocked { return "(This PDF is password protected.)" }
            var pages = ""
            var remaining = limit
            for index in 0..<pdf.pageCount {
                guard remaining > 0 else { cut = true; break }
                let page = autoreleasepool { pdf.page(at: index)?.string ?? "" }
                guard !page.isEmpty else { continue }
                if !pages.isEmpty { pages.append("\n"); remaining -= 1 }
                let prefix = page.prefix(remaining)
                pages += prefix
                remaining -= prefix.count
                if prefix.endIndex < page.endIndex { cut = true; break }
            }
            text = pages
        }
    } else if ["rtf", "rtfd", "doc", "docx", "odt", "html", "htm", "webarchive", "wordml"].contains(ext) {
        text = (try? NSAttributedString(url: url, options: [:], documentAttributes: nil))?.string
    }
    // At most 4 bytes a character: this much always holds the part that's sent.
    if text == nil, let handle = try? FileHandle(forReadingFrom: url) {
        defer { try? handle.close() }
        var data = (try? handle.read(upToCount: limit * 4 + 4)) ?? Data()
        cut = (try? handle.read(upToCount: 1))?.isEmpty == false
        // Files exported by Windows tools often include a UTF-16 BOM.
        let encoding: String.Encoding
        if data.starts(with: [0xff, 0xfe, 0, 0]) || data.starts(with: [0, 0, 0xfe, 0xff]) {
            encoding = .utf32
        } else if data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff]) {
            encoding = .utf16
        } else {
            if data.prefix(8000).contains(0) { return "(Binary file; its contents can't be read as text.)" }
            if data.starts(with: [0xef, 0xbb, 0xbf]) { data.removeFirst(3) }
            encoding = .utf8
        }
        text = String(data: data, encoding: encoding)
        // Try a shorter prefix only for the clipped tail, never discard
        // bytes from the Latin-1 fallback when the file isn't UTF-8.
        if text == nil, cut {
            for trim in 1...3 where text == nil { text = String(data: data.dropLast(trim), encoding: encoding) }
        }
        if text == nil, encoding == .utf8 { text = String(data: data, encoding: .isoLatin1) }
    }
    guard let text, !text.isEmpty else { return "(No text could be read from this file.)" }
    let prefix = text.prefix(limit)
    return prefix.endIndex < text.endIndex || cut ? String(prefix) + "\n…(truncated)" : text
}
