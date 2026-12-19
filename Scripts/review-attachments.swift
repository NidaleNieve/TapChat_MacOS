// Run with Scripts/review-attachments.sh. Uses the production import and
// thumbnail code with local synthetic PNGs, without launching TapChat.
import AppKit
import UniformTypeIdentifiers

@main enum Measure {
    static func main() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        let context = CGContext(data: nil, width: 1920, height: 1080, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        for i in 0..<1920 {
            context.setFillColor(red: CGFloat(i) / 1920, green: 0.4, blue: 0.2, alpha: 1)
            context.fill(CGRect(x: i, y: 0, width: 1, height: 1080))
        }
        let sample = folder.appendingPathComponent("0.png")
        let writer = CGImageDestinationCreateWithURL(sample as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(writer, context.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(writer))
        let sources = try (0..<500).map { i -> URL in
            let url = folder.appendingPathComponent("\(i).png")
            if i > 0 { try fm.copyItem(at: sample, to: url) }
            return url
        }
        var last: [Attachment] = []
        for _ in 0..<5 {
            let start = DispatchTime.now().uptimeNanoseconds
            last = autoreleasepool { Attachments.importFiles(sources, into: folder) }
            print(String(format: "500-image import %.1f ms", Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6))
            precondition(last.map(\.name) == sources.map(\.lastPathComponent) && last.allSatisfy { $0.kind == .image })
        }
        var received = 0
        let start = DispatchTime.now().uptimeNanoseconds
        for file in last {
            Thumbnails.load(file.path) { image in
                precondition(image != nil)
                received += 1
                if received == last.count { CFRunLoopStop(CFRunLoopGetMain()) }
            }
        }
        CFRunLoopRunInMode(.defaultMode, 30, false)
        precondition(received == last.count)
        print(String(format: "500 cold thumbnails %.1f ms", Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6))
    }
}
