import AppKit
import SwiftUI

// Settings → Pet → Customize…: the pet's colors, shape, what's on its head,
// eyes and hand length, with a live preview. Saved as a pet file in the
// library (the built-in Sprout gets a copy; an added pet is changed, keeping
// its lines), then picked as the look.
struct PetCustomizeSheet: View {
    // The pet it starts from: "" for the built-in Sprout, else a library id.
    let from: String
    var onSave: (String) -> Void = { _ in }
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var body_ = Color.pink
    @State private var topColor = Color.green
    @State private var eyes = Color.black
    @State private var cheekColor = Color.pink
    @State private var top = "sprout"
    @State private var eyeStyle = "round"
    @State private var cheeks = true
    @State private var belly = true
    @State private var shine = true
    @State private var width = 1.0
    @State private var height = 1.0
    @State private var handLength = 1.0
    // The rest of the colors (mouth, tongue), kept as they are.
    @State private var colors: [String: String] = PetLook.defaultColors
    @State private var problem: String?
    // Body and top colors as chosen, so the derived shades follow only real changes.
    @State private var loaded = false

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
            Text("Customize Pet").font(.headline)
            HStack(alignment: .top, spacing: 18) {
                PetPreview(look: look)
                    .frame(width: 154, height: 116)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.05)))
                Form {
                    TextField("Name", text: $name)
                    LabeledContent("Presets") {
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
                    }
                    Section("Custom Colors") {
                        ColorPicker("Body", selection: $body_, supportsOpacity: false)
                        ColorPicker("Headpiece", selection: $topColor, supportsOpacity: false)
                        ColorPicker("Eyes", selection: $eyes, supportsOpacity: false)
                        ColorPicker("Cheeks", selection: $cheekColor, supportsOpacity: false)
                    }
                    Picker("Headpiece", selection: $top) {
                        ForEach(PetLook.tops.map(\.0), id: \.self) { Text(Self.topNames[$0] ?? $0).tag($0) }
                    }
                    Picker("Eye size", selection: $eyeStyle) {
                        Text("Small").tag("small")
                        Text("Medium").tag("round")
                        Text("Big").tag("big")
                    }
                    .pickerStyle(.segmented)
                    HStack(spacing: 14) {
                        Toggle("Blush", isOn: $cheeks)
                        Toggle("Belly", isOn: $belly)
                        Toggle("Shine", isOn: $shine)
                    }
                    LabeledContent("Width") { Slider(value: $width, in: 0.8...1.25) }
                    LabeledContent("Height") { Slider(value: $height, in: 0.8...1.25) }
                    LabeledContent("Hand length") { Slider(value: $handLength, in: 0.65...1.4) }
                }
                .formStyle(.columns)
            }
            if let problem {
                Text(problem).font(.callout).foregroundStyle(.red)
            }
            HStack {
                Button("Reset") { reset(to: .default) }
                    .help("Back to the built-in Sprout's look")
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 640)
        .onAppear(perform: load)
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
        return l
    }

    // The file it saves: the original's lines and author kept.
    private var file: PetFile {
        Self.makeFile(base: PetLook.file(from), name: name, colors: colors, body: NSColor(body_), top: NSColor(topColor),
                      eyes: NSColor(eyes), cheekColor: NSColor(cheekColor), width: width, height: height, belly: belly, shine: shine,
                      topKind: top, eyeStyle: eyeStyle, cheeks: cheeks, handLength: handLength)
    }

    static func makeFile(base: PetFile?, name: String, colors: [String: String], body: NSColor, top topColor: NSColor, eyes: NSColor,
                         cheekColor: NSColor, width: Double, height: Double, belly: Bool, shine: Bool, topKind top: String,
                         eyeStyle: String, cheeks: Bool, activity: Double? = nil, handLength: Double = 1) -> PetFile {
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
        f.body = PetFile.BodyFile(width: (width * 100).rounded() / 100, height: (height * 100).rounded() / 100, belly: belly, shine: shine, handLength: (handLength * 100).rounded() / 100)
        f.top = top
        f.eyes = eyeStyle
        f.cheeks = cheeks
        if let activity { f.activity = (activity * 100).rounded() / 100 }
        return f
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        let start = from.isEmpty ? PetLook.default : (PetLook.file(from).flatMap { try? JSONEncoder().encode($0) }.flatMap { PetLook.check($0).look } ?? .default)
        reset(to: start)
        name = from.isEmpty ? "My \(start.name)" : start.name
    }

    private func reset(to l: PetLook) {
        colors = l.colors
        body_ = Color(hex: l.colors["bodyBottom"] ?? "") ?? .pink
        topColor = Color(hex: l.colors["top"] ?? "") ?? .green
        eyes = Color(hex: l.colors["eyes"] ?? "") ?? .black
        cheekColor = Color(hex: l.colors["cheeks"] ?? "") ?? .pink
        top = l.top; eyeStyle = l.eyes; cheeks = l.cheeks; belly = l.belly; shine = l.shine
        width = Double(l.width); height = Double(l.height); handLength = Double(l.handLength)
    }

    private func apply(_ preset: (String, String, String)) {
        body_ = Color(hex: preset.1) ?? body_
        topColor = Color(hex: preset.2) ?? topColor
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(file) else { problem = "It couldn't be saved."; return }
        switch PetLook.save(data, over: from.isEmpty ? nil : from) {
        case .success(let id):
            onSave(id)
            dismiss()
        case .failure(let e):
            problem = e.problems.joined(separator: " ")
        }
    }
}

// The pet as it would look, breathing and blinking, its top swaying.
struct PetPreview: View {
    let look: PetLook
    var reaction = Date.distantPast
    var energy: CGFloat = 1
    var clearance: CGFloat = 9
    var active = true

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !active)) { context in
            let p = Self.pose(context.date.timeIntervalSinceReferenceDate,
                              reactingFor: context.date.timeIntervalSince(reaction), energy: energy)
            ZStack(alignment: .bottom) {
                Ellipse()
                    .fill(RadialGradient(colors: [.black.opacity(0.2), .clear], center: .center, startRadius: 0, endRadius: 40))
                    .frame(width: 92, height: 16)
                    .offset(y: -6)
                PetCreature(p: p, look: look, c: look.palette)
                    .scaleEffect(look.top == "bunnyEars" ? 0.82 : 0.9, anchor: .bottom)
                    .offset(y: -clearance - p.bob)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
    }

    static func pose(_ t: Double, reactingFor: Double = .infinity, energy: CGFloat = 1) -> PetPose {
        var p = PetPose()
        p.time = t
        p.squash = CGFloat(sin(t * 2.4)) * 0.022
        // A blink every 3 s; a happy moment every 6 s.
        let b = t.truncatingRemainder(dividingBy: 3)
        if b < 0.16 { p.lid = CGFloat(abs(b - 0.08) / 0.08) }
        let reaction = bell(reactingFor / 0.95)
        let j = max(reaction, bell(t.truncatingRemainder(dividingBy: 6) / 1.2) * min(1, energy))
        p.sprout = CGFloat(sin(t * 2)) * 5 * energy
        p.bob = reaction * (3 + 5 * energy)
        p.joy = j; p.smile = 0.4 + 0.5 * j; p.mouth = 0.4 * j; p.armL = 60 * j; p.armR = 60 * j
        p.blush = 0.35 + 0.4 * j
        return p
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
