import AppKit
import SwiftUI
import UniformTypeIdentifiers

// Settings → Pet → Customize…: the pet's colors, shape, what's on its head,
// eyes and hand length, with a live preview. Saved as a pet file in the
// library (the built-in Sprout gets a copy; an added pet is changed, keeping
// its lines), then picked as the look.
struct PetCustomizeSheet: View {
    // The pet it starts from: "" for the built-in Sprout, else a library id.
    let from: String
    var creating = false
    var onSave: (String) -> Void = { _ in }
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var body_ = Color.pink
    @State private var topColor = Color.green
    @State private var eyes = Color.black
    @State private var cheekColor = Color.pink
    @State private var top = "sprout"
    private enum Page: String, CaseIterable { case colors = "Colors", head = "Head", face = "Face", body = "Body", limbs = "Limbs" }
    @State private var page: Page = .colors
    @State private var eyeSize = 1.0
    @State private var eyeSpacing = 1.0
    @State private var eyeHeight = 0.0
    @State private var mouthWidth = 1.0
    @State private var mouthHeight = 0.0
    @State private var handWidth = 1.0
    @State private var footSpacing = 1.0
    private var eyeStyle: String { eyeSize < 0.85 ? "small" : eyeSize > 1.15 ? "big" : "round" }
    @State private var cheeks = true
    @State private var belly = true
    @State private var shine = true
    @State private var width = 1.0
    @State private var height = 1.0
    @State private var handLength = 1.0
    @State private var feetSize = 1.0
    // The rest of the colors (mouth, tongue), kept as they are.
    @State private var colors: [String: String] = PetLook.defaultColors
    @State private var problem: String?
    // Body and top colors as chosen, so the derived shades follow only real changes.
    @State private var loaded = false
    @State private var original: PetFile?

    // Ready-made color sets: body, what's on its head.
    static let presets: [(String, String, String)] = [
        ("Strawberry", "#FCA3B8", "#73CC7A"), ("Mint", "#8EDDC0", "#F7A8C4"), ("Sky", "#A9D2FF", "#FFFFFF"),
        ("Lemon", "#FFE07A", "#7BC86C"), ("Lavender", "#C9B3F5", "#FFD36E"), ("Peach", "#FFBE94", "#E86F6F"),
        ("Cocoa", "#B98B6E", "#F5D0A9"), ("Snow", "#EEF1F6", "#8AB8E8"), ("Night", "#5B5F97", "#FFD36E"),
    ]

    static let topNames: [String: String] = [
        "sprout": "Sprout", "catEars": "Cat Ears", "bunnyEars": "Bunny Ears", "bearEars": "Bear Ears", "antenna": "Antenna",
        "horns": "Horns", "bow": "Bow", "crown": "Crown", "flower": "Flower", "none": "Nothing",
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(creating ? "Create Pet" : "Customize Pet").font(.headline)
                Spacer()
                TextField("Name", text: $name).frame(width: 210)
            }
            HStack(alignment: .top, spacing: 18) {
                PetPreview(look: look)
                    .frame(width: 180, height: 262)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.05)))
                VStack(spacing: 16) {
                    Picker("Customize", selection: $page) {
                        ForEach(Page.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented).labelsHidden()
                    switch page {
                    case .colors: paletteControls
                    case .head: headControls
                    case .face:
                        adjustment("Eye size", $eyeSize, 0.65...1.4)
                        adjustment("Eye spacing", $eyeSpacing, 0.72...1.28)
                        adjustment("Eye height", $eyeHeight, -4...6, center: 0)
                        adjustment("Mouth width", $mouthWidth, 0.65...1.4)
                        adjustment("Mouth height", $mouthHeight, -6...4, center: 0)
                    case .body:
                        adjustment("Width", $width, 0.8...1.25)
                        adjustment("Height", $height, 0.8...1.25)
                        HStack(spacing: 18) {
                            Toggle("Blush", isOn: $cheeks)
                            Toggle("Belly", isOn: $belly)
                            Toggle("Shine", isOn: $shine)
                        }
                    case .limbs:
                        adjustment("Hand length", $handLength, 0.65...1.4)
                        adjustment("Hand width", $handWidth, 0.65...1.4)
                        adjustment("Foot size", $feetSize, 0.65...1.4)
                        adjustment("Foot spacing", $footSpacing, 0.7...1.3)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 262, alignment: .top)
            }
            if let problem {
                Text(problem).font(.callout).foregroundStyle(.red)
            }
            HStack {
                Button("Reset") { reset(to: .default) }
                    .help("Back to the built-in Sprout's look")
                Button("Export…") { export() }.disabled(!hasName)
                Spacer()
                if !from.isEmpty { Button("Save as New") { save(asNew: true) }.disabled(!hasName) }
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(creating ? "Create" : "Save") { save(asNew: creating) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 650)
        .onAppear(perform: load)
    }

    private func adjustment(_ label: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, center: Double = 1) -> some View {
        HStack(spacing: 8) {
            Text(label).frame(width: 98, alignment: .leading)
            Slider(value: value, in: range, step: center == 0 ? 0.25 : 0.01) { Text(label) }.labelsHidden()
            Text(center == 0 ? String(format: "%+.2f", value.wrappedValue) : "\(Int((value.wrappedValue * 100).rounded()))%")
                .monospacedDigit().font(.caption).foregroundStyle(.secondary).frame(width: 40, alignment: .trailing)
            Button { value.wrappedValue = center } label: { Image(systemName: "arrow.counterclockwise") }
                .buttonStyle(.plain).disabled(abs(value.wrappedValue - center) < 0.001)
                .help("Reset \(label.lowercased())").accessibilityLabel("Reset \(label.lowercased())")
        }
    }

    private var headControls: some View {
        let palette = look.palette
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 5), spacing: 10) {
            ForEach(PetLook.tops.map(\.0), id: \.self) { kind in
                Button { top = kind } label: {
                    VStack(spacing: 4) {
                        ZStack {
                            if kind == "none" { Image(systemName: "nosign").foregroundStyle(.secondary) }
                            else { PetTop(p: PetPose(), kind: kind, c: palette).offset(y: -5) }
                        }.frame(height: 51)
                        Text(Self.topNames[kind] ?? kind).font(.caption).lineLimit(1).minimumScaleFactor(0.75)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 10).fill(top == kind ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.04)))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(top == kind ? Color.accentColor : .clear))
                }
                .buttonStyle(.plain).accessibilityAddTraits(top == kind ? .isSelected : [])
            }
        }
    }

    private var paletteControls: some View {
        Form {
            LabeledContent {
                HStack(spacing: 5) {
                    ForEach(Self.presets, id: \.0) { preset in
                        Button { apply(preset) } label: {
                            Circle().fill(Color(hex: preset.1) ?? .pink)
                                .overlay(Circle().fill(Color(hex: preset.2) ?? .green).frame(width: 7, height: 7).offset(y: -6))
                                .overlay(Circle().stroke(Color.primary.opacity(0.2), lineWidth: 0.5))
                                .frame(width: 18, height: 18)
                        }
                        .buttonStyle(.plain)
                        .help(preset.0)
                    }
                }
                .padding(.vertical, 4)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] }
            } label: {
                Text("Presets")
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] }
            }
            Section("Custom Colors") {
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                    GridRow {
                        colorSwatches("Body", $body_, hexes: ["#FCA3B8", "#8EDDC0", "#A9D2FF", "#C9B3F5"])
                        colorSwatches("Headpiece", $topColor, hexes: ["#73CC7A", "#FFD36E", "#FFFFFF", "#E86F6F"])
                    }
                    GridRow {
                        colorSwatches("Eyes", $eyes, hexes: ["#332532", "#40357F", "#244C59", "#79442F"])
                        colorSwatches("Cheeks", $cheekColor, hexes: ["#FF6B91", "#FF926D", "#E193DC", "#D7A68C"])
                    }
                }
            }
        }.formStyle(.columns)
    }

    private var hasName: Bool { !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func colorSwatches(_ title: String, _ selection: Binding<Color>, hexes: [String]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 6) {
                ForEach(hexes, id: \.self) { hex in
                    if let color = Color(hex: hex) {
                        Button { selection.wrappedValue = color } label: {
                            Circle().fill(color)
                                .overlay(Circle().strokeBorder(Color.primary.opacity(0.25), lineWidth: 0.5))
                                .frame(width: 15, height: 15)
                                .overlay {
                                    if NSColor(selection.wrappedValue).hex == hex {
                                        Circle().strokeBorder(.primary, lineWidth: 1.5).padding(-2)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(title) \(hex)")
                    }
                }
                ColorPicker("Custom \(title) color", selection: selection, supportsOpacity: false)
                    .labelsHidden()
                    .controlSize(.small)
            }
        }
    }

    // What's chosen, as the pet would look.
    private var look: PetLook {
        var l = PetLook()
        l.name = name
        l.colors = file.colors ?? colors
        l.width = CGFloat(width); l.height = CGFloat(height)
        l.belly = belly; l.shine = shine
        l.top = top; l.eyes = eyeStyle; l.cheeks = cheeks
        l.handLength = CGFloat(handLength)
        l.feetSize = CGFloat(feetSize)
        l.eyeSize = eyeSize; l.eyeSpacing = eyeSpacing; l.eyeHeight = eyeHeight
        l.mouthWidth = mouthWidth; l.mouthHeight = mouthHeight
        l.handWidth = handWidth; l.footSpacing = footSpacing
        return l
    }

    // The file it saves: the original's lines and author kept.
    private var file: PetFile {
        var result = Self.makeFile(base: original, name: name, colors: colors, body: NSColor(body_), top: NSColor(topColor),
                      eyes: NSColor(eyes), cheekColor: NSColor(cheekColor), width: width, height: height, belly: belly, shine: shine,
                      topKind: top, eyeStyle: eyeStyle, cheeks: cheeks, handLength: handLength, feetSize: feetSize)
        result.body?.eyeSize = eyeSize
        result.body?.eyeSpacing = eyeSpacing
        result.body?.eyeHeight = eyeHeight
        result.body?.mouthWidth = mouthWidth
        result.body?.mouthHeight = mouthHeight
        result.body?.handWidth = handWidth
        result.body?.footSpacing = footSpacing
        return result
    }

    static func makeFile(base: PetFile?, name: String, colors: [String: String], body: NSColor, top topColor: NSColor, eyes: NSColor,
                         cheekColor: NSColor, width: Double, height: Double, belly: Bool, shine: Bool, topKind top: String,
                         eyeStyle: String, cheeks: Bool, activity: Double? = nil, handLength: Double = 1, feetSize: Double = 1) -> PetFile {
        var f = base ?? PetFile()
        f.format = 1
        f.name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(30))
        var c = colors
        if let base = body.usingColorSpace(.sRGB), base.hex != colors["bodyBottom"]?.uppercased() {
            c["bodyBottom"] = base.hex
            c["bodyTop"] = base.mixed(with: .white, 0.55).hex
            c["outline"] = base.shade(brightness: 0.8, saturation: 1.15).hex
            c["limbs"] = base.shade(brightness: 0.98, saturation: 1.0).hex
            c["feet"] = base.shade(brightness: 0.9, saturation: 1.12).hex
            c["belly"] = base.mixed(with: .white, 0.85).hex
        }
        if let t = topColor.usingColorSpace(.sRGB), t.hex != colors["top"]?.uppercased() {
            c["top"] = t.hex
            c["topAccent"] = t.shade(brightness: 0.82, saturation: 1.1).hex
        }
        if let e = eyes.usingColorSpace(.sRGB) { c["eyes"] = e.hex }
        if let k = cheekColor.usingColorSpace(.sRGB) { c["cheeks"] = k.hex }
        f.colors = c
        f.body = PetFile.BodyFile(width: (width * 100).rounded() / 100, height: (height * 100).rounded() / 100, belly: belly, shine: shine, handLength: (handLength * 100).rounded() / 100, feetSize: (feetSize * 100).rounded() / 100)
        f.top = top
        f.eyes = eyeStyle
        f.cheeks = cheeks
        if let activity { f.activity = (activity * 100).rounded() / 100 }
        return f
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        original = from.isEmpty ? nil : PetLook.file(from)
        let start = from.isEmpty ? PetLook.default : (original.flatMap { try? JSONEncoder().encode($0) }.flatMap { PetLook.check($0).look } ?? .default)
        reset(to: start)
        name = creating ? "New Pet" : from.isEmpty ? "My \(start.name)" : start.name
    }

    private func reset(to l: PetLook) {
        colors = l.colors
        body_ = Color(hex: l.colors["bodyBottom"] ?? "") ?? .pink
        topColor = Color(hex: l.colors["top"] ?? "") ?? .green
        eyes = Color(hex: l.colors["eyes"] ?? "") ?? .black
        cheekColor = Color(hex: l.colors["cheeks"] ?? "") ?? .pink
        eyeSize = l.eyeSize; eyeHeight = l.eyeHeight; eyeSpacing = l.eyeSpacing
        mouthWidth = l.mouthWidth; mouthHeight = l.mouthHeight
        handWidth = l.handWidth; footSpacing = l.footSpacing
        top = l.top; cheeks = l.cheeks; belly = l.belly; shine = l.shine
        width = Double(l.width); height = Double(l.height); handLength = Double(l.handLength); feetSize = Double(l.feetSize)
    }

    private func apply(_ preset: (String, String, String)) {
        body_ = Color(hex: preset.1) ?? body_
        topColor = Color(hex: preset.2) ?? topColor
    }

    private func encodedPet() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(file)
    }

    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = name + ".json"
        panel.begin { result in
            guard result == .OK, let url = panel.url else { return }
            do { try encodedPet().write(to: url, options: .atomic) }
            catch { problem = error.localizedDescription }
        }
    }

    private func save(asNew: Bool) {
        guard let data = try? encodedPet() else { problem = "It couldn't be saved."; return }
        switch PetLook.save(data, over: asNew || from.isEmpty ? nil : from) {
        case .success(let id):
            onSave(id)
            dismiss()
        case .failure(let e):
            problem = e.problems.joined(separator: " ")
        }
    }
}

extension NSColor {
    // "#RRGGBB" (sRGB).
    var hex: String {
        let c = usingColorSpace(.sRGB) ?? self
        func v(_ x: CGFloat) -> Int { Int((min(1, max(0, x)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", v(c.redComponent), v(c.greenComponent), v(c.blueComponent))
    }
    func mixed(with other: NSColor, _ amount: CGFloat) -> NSColor {
        let a = usingColorSpace(.sRGB) ?? self, b = other.usingColorSpace(.sRGB) ?? other
        return NSColor(srgbRed: a.redComponent + (b.redComponent - a.redComponent) * amount,
                       green: a.greenComponent + (b.greenComponent - a.greenComponent) * amount,
                       blue: a.blueComponent + (b.blueComponent - a.blueComponent) * amount, alpha: 1)
    }
    // Darker or lighter, more or less saturated.
    func shade(brightness: CGFloat, saturation: CGFloat) -> NSColor {
        let c = usingColorSpace(.sRGB) ?? self
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return NSColor(hue: h, saturation: min(1, s * saturation), brightness: min(1, b * brightness), alpha: 1).usingColorSpace(.sRGB) ?? c
    }
}
