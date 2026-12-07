import AppKit

// Record actual status-button assignments, including a brief release between
// two switches, even if the test process doesn't sample a timer on that frame.
private final class RecordingButton: NSStatusBarButton {
    var frames: [NSImage] = []

    override var image: NSImage? {
        didSet {
            if let image { frames.append(image) }
        }
    }
}

@main enum IconAnimatorTests {
    private static func rgba(_ image: NSImage, overlay: NSImage? = nil, scale: Int = 1) -> [UInt8] {
        let width = Int(image.size.width) * scale, height = Int(image.size.height) * scale
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { bytes in
            let ctx = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)!
            ctx.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            image.draw(in: NSRect(origin: .zero, size: image.size))
            overlay?.draw(in: NSRect(origin: .zero, size: image.size))
            NSGraphicsContext.restoreGraphicsState()
        }
        return pixels
    }

    private static func mask(_ image: NSImage, overlay: NSImage? = nil, scale: Int = 1) -> [UInt8] {
        let pixels = rgba(image, overlay: overlay, scale: scale)
        return stride(from: 3, to: pixels.count, by: 4).map { pixels[$0] }
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        precondition(app.activationPolicy() == .prohibited)
        let bundle = Bundle(url: URL(fileURLWithPath: CommandLine.arguments[1]))!
        let poses = ["Idle", "Pressed", "Sleeping"]
        let masks = poses.map { pose in
            let url = bundle.url(forResource: "SimbaMenu" + pose, withExtension: "png")!
            let cat = NSImage(contentsOf: url)!
            cat.size = NSSize(width: 20, height: 20)
            return mask(cat)
        }
        precondition(Set(masks).count == 3, "The tray templates must look different at 20 points")

        var source: String? = "en"
        let animator = SimbaIconAnimator(bundle: bundle,
            readSource: { source.map { SimbaIconAnimator.Source(id: $0) } }, reduceMotion: { false })
        animator.setMenuStyle(.catTappingButton)
        let button = RecordingButton(frame: .zero)
        func check(_ expected: [String], _ scenario: String) {
            let observed = button.frames.map { image -> String in
                guard image.isTemplate, let index = masks.firstIndex(of: mask(image)) else { return "unknown" }
                return poses[index]
            }
            precondition(observed == expected, "\(scenario): expected \(expected), got \(observed)")
            button.frames.removeAll()
        }
        func drain() { RunLoop.main.run(until: Date().addingTimeInterval(0.65)) }

        animator.attach(to: button)
        check(["Idle"], "Starting pose")

        // A source change made outside Simba was never announced: its cache
        // still says 'en', but Simba just verified an actual 'ru' → 'en'.
        animator.didSelectSource(from: "ru", to: "en")
        check(["Pressed"], "Confirmed switch with stale cache")
        animator.inputSourceChanged()
        drain()
        check(["Idle"], "Owned switch followed by its system notification")

        source = "uk"
        animator.inputSourceChanged()  // May arrive synchronously inside TISSelectInputSource.
        animator.didSelectSource(from: "en", to: "uk")
        animator.inputSourceChanged()
        drain()
        check(["Pressed", "Idle"], "System notification before owned confirmation")

        animator.didSelectSource(from: "uk", to: "uk")
        animator.inputSourceChanged()
        drain()
        check([], "No-op selection and duplicate notification")

        source = nil
        animator.attach(to: button)
        button.frames.removeAll()
        source = "en"
        animator.didSelectSource(from: "uk", to: "en")
        source = "ru"
        animator.didSelectSource(from: "en", to: "ru")
        animator.inputSourceChanged()
        drain()
        check(["Pressed", "Idle", "Pressed", "Idle"], "Missing startup source and rapid confirmed switches")

        source = "en"
        animator.inputSourceChanged()
        drain()
        check(["Pressed", "Idle"], "External switch while awake")

        animator.setRestingPose(.filtered)
        check(["Sleeping"], "Filtered or disabled app")
        source = "ru"
        animator.inputSourceChanged()
        drain()
        check([], "External switch while asleep")

        source = "en"
        animator.didSelectSource(from: "ru", to: "en")
        animator.inputSourceChanged()
        drain()
        check(["Pressed", "Sleeping"], "Explicit manual switch in an automatically filtered app")
        source = "uk"
        animator.didSelectSource(from: "en", to: "uk")
        check(["Pressed"], "Second explicit switch while filtered")
        animator.setRestingPose(.disabled)
        check(["Sleeping"], "Disabled immediately interrupts a manual press")
        drain()
        check([], "Queued release while disabled")
        animator.setRestingPose(.awake)
        check(["Idle"], "Resuming")
        testKeycap(bundle)
        testKeycapArtwork(bundle)
        testStatusButtonOverlay(bundle)
        print("Five menu styles, layout codes, shared artwork, paw animation, dimming and rapid switches passed.")
    }

    private static func testKeycap(_ bundle: Bundle) {
        typealias Source = SimbaIconAnimator.Source
        let us = Source(id: "com.apple.keylayout.US", language: "en")
        let ru = Source(id: "com.apple.keylayout.RussianWin", language: "ru")
        let uk = Source(id: "com.apple.keylayout.Ukrainian", language: "uk")
        let pl = Source(id: "com.apple.keylayout.PolishPro", language: "pl")
        precondition([us, ru, uk, pl].map(\.code) == ["US", "РУ", "УК", "PL"])
        precondition(Source(id: "com.apple.keylayout.British-PC", language: "en").code == "GB")
        precondition(Source(id: "com.apple.keylayout.Spanish-ISO", language: "es-ES").code == "ES")
        precondition(Source(id: "com.apple.keylayout.German", language: "de").code == "DE")
        for (id, language, code) in [("French", "fr", "FR"), ("Brazilian-Pro", "pt-BR", "PT")] {
            let sourceID = "com.apple.keylayout." + id
            precondition(Source(id: sourceID, language: language).code == code)
            precondition(Source(id: sourceID).code == code)
        }
        precondition(Source(id: "some.ime", language: "ja-JP").code == "JA")
        precondition(Source(id: "some.custom", language: nil, name: "Custom").code == "CU")

        var source = us
        var reduced = false
        let animator = SimbaIconAnimator(bundle: bundle, readSource: { source }, reduceMotion: { reduced })
        let button = RecordingButton(frame: .zero)
        func check(_ expected: [(String, LayoutKeycap.Phase)], _ scenario: String) {
            let masks = expected.map { mask(LayoutKeycap.image(code: $0.0, phase: $0.1, style: .realisticPaw)) }
            precondition(button.frames.allSatisfy { $0.isTemplate } && button.frames.map { mask($0) } == masks, scenario)
            button.frames.removeAll()
        }
        func drain() { RunLoop.main.run(until: Date().addingTimeInterval(0.55)) }
        animator.attach(to: button)
        check([("US", .idle)], "Default keycap uses the current system source")
        precondition(button.alphaValue == 1 && button.accessibilityValue() as? String == "US")

        source = ru
        animator.inputSourceChanged()
        animator.didSelectSource(from: us.id, to: ru.id)
        animator.inputSourceChanged()
        drain()
        check([("US", .descending), ("РУ", .pressing), ("РУ", .rising), ("РУ", .idle)],
              "One paw tap, with the new code at contact and no duplicate notification")

        animator.setRestingPose(.filtered)
        check([], "Filtering dims the existing keycap without changing its image")
        precondition(button.alphaValue == 0.7)
        source = pl
        animator.didSelectSource(from: ru.id, to: pl.id)
        check([("РУ", .descending)], "Explicit Right Option in a filtered editor can still press the key")
        animator.setRestingPose(.disabled)
        check([("PL", .idle)], "Disabling cancels the visible paw and uses the actual layout")
        source = uk
        animator.inputSourceChanged()
        drain()
        check([("УК", .idle)], "External change while disabled updates the label without a paw")
        precondition(button.accessibilityValue() as? String == "УК" && button.alphaValue == 0.7)

        animator.setRestingPose(.awake)
        source = pl
        animator.didSelectSource(from: uk.id, to: pl.id)
        source = us
        animator.didSelectSource(from: pl.id, to: us.id)
        drain()
        check([("УК", .descending), ("PL", .descending), ("US", .pressing), ("US", .rising), ("US", .idle)],
              "Rapid switches settle on the latest system layout")

        source = ru
        animator.didSelectSource(from: us.id, to: ru.id)
        animator.setMenuStyle(.catTappingButton)
        precondition(button.alphaValue == 1 && button.accessibilityValue() as? String != "РУ")
        animator.setMenuStyle(.realisticPaw)
        button.frames.removeAll()
        drain()
        check([], "Changing style discards the old sequence")
        precondition(mask(button.image!) == mask(LayoutKeycap.image(code: "РУ", phase: .idle, style: .realisticPaw)))

        reduced = true
        source = us
        animator.didSelectSource(from: ru.id, to: us.id)
        check([("US", .idle)], "Reduce Motion updates the code immediately")
    }

    private static func testKeycapArtwork(_ bundle: Bundle) {
        precondition(bundle.url(forResource: "SimbaPawPhoto", withExtension: "png") != nil,
                     "The installed app must include the photographic paw")
        let artwork = MenuIconArtwork(bundle: bundle)
        let codes = ["US", "PL", "РУ", "УК"]
        let blank = artwork.frame(style: .drawnPaw, code: "", phase: .idle).base!
        var distinctStomps = Set<[UInt8]>()
        for style in MenuBarIconStyle.allCases {
            let rest = artwork.frame(style: style, code: "US", phase: .idle)
            let contact = artwork.frame(style: style, code: "РУ", phase: .pressing)
            let colored = style == .drawnPaw || style == .realisticPaw
            precondition(rest.overlay == nil && rest.base!.isTemplate && contact.base!.isTemplate)
            precondition((contact.overlay != nil) == colored && contact.overlay?.isTemplate != true)
            precondition((rest.base!.size.width > rest.base!.size.height) == (style == .longMonochromePaw))
            precondition(rest.base!.size == contact.base!.size)
            let stamp = rgba(contact.base!, overlay: contact.overlay, scale: 2)
            distinctStomps.insert(stamp)
        }
        precondition(distinctStomps.count == MenuBarIconStyle.allCases.count,
                     "Each style must present its own press artwork, including the bundled photographic cutout")
        precondition(blank.size.width == blank.size.height && (20...24).contains(blank.size.width),
                     "The keycap should occupy a square menu-bar slot")
        for scale in [1, 2] {
            let width = Int(blank.size.width) * scale
            let face = mask(blank, scale: scale)
            // The buffer's first row is the top of the menu bar.
            let ink = face.indices.filter { face[$0] >= 128 }
            let columns = ink.map { $0 % width }
            let left = columns.min()!, right = columns.max()!
            let top = ink.first! / width, bottom = ink.last! / width
            precondition(abs((right - left) - (bottom - top)) <= 2 * scale,
                         "The idle button itself should be square")
            precondition(top >= 3 * scale && top >= width - 1 - bottom + 2 * scale,
                         "The cap should sit low, leaving room above for the paw")

            let labels = codes.map { mask(artwork.frame(style: .drawnPaw, code: $0, phase: .idle).base!, scale: scale) }
            precondition(Set(labels).count == codes.count)
            for label in labels {
                let letters = label.indices.filter { Int(face[$0]) - Int(label[$0]) >= 96 }
                let glyphX = letters.map { $0 % width }
                precondition(!letters.isEmpty && glyphX.max()! - glyphX.min()! + 1 >= 8 * scale
                             && letters.last! / width - letters.first! / width + 1 >= 6 * scale,
                             "Both layout letters must occupy a readable area of the idle face")
            }
            let squareStyles: [MenuBarIconStyle] = [.monochromePaw, .drawnPaw, .realisticPaw]
            for style in squareStyles {
                let contacts = codes.map { code in
                    let frame = artwork.frame(style: style, code: code, phase: .pressing)
                    return mask(frame.base!, overlay: frame.overlay, scale: scale)
                }
                precondition(Set(contacts).count == 1 && contacts[0].prefix(width).contains { $0 >= 128 },
                             "The paw must enter from the top and obscure the lettering at contact: \(style)")
            }
        }
    }

    private static func testStatusButtonOverlay(_ bundle: Bundle) {
        let bar = NSStatusBar.system
        let item = bar.statusItem(withLength: NSStatusItem.variableLength)
        defer { bar.removeStatusItem(item) }
        let button = item.button!
        let existing = Set(button.subviews.map(ObjectIdentifier.init))
        var live = SimbaIconAnimator.Source(id: "com.apple.keylayout.US", language: "en")
        let animator = SimbaIconAnimator(bundle: bundle, readSource: { live }, reduceMotion: { false })
        animator.attach(to: button)
        let overlay = button.subviews.first { !existing.contains(ObjectIdentifier($0)) }!
        precondition(overlay.isHidden && !overlay.isAccessibilityElement())

        let styles: [MenuBarIconStyle] = [.realisticPaw, .drawnPaw, .monochromePaw, .longMonochromePaw]
        for (index, style) in styles.enumerated() {
            animator.setMenuStyle(style)
            button.title = index.isMultiple(of: 2) ? "" : "!"
            button.highlight(!index.isMultiple(of: 2))
            RunLoop.main.run(until: Date().addingTimeInterval(0.08))
            let before = live.id
            live = index.isMultiple(of: 2) ? .init(id: "com.apple.keylayout.RussianWin", language: "ru")
                              : .init(id: "com.apple.keylayout.US", language: "en")
            animator.didSelectSource(from: before, to: live.id)
            let colored = style == .drawnPaw || style == .realisticPaw
            precondition(overlay.isHidden != colored && overlay.hitTest(.zero) == nil)
            let rect = button.cell!.imageRect(forBounds: button.bounds)
            precondition(button.hitTest(NSPoint(x: rect.midX, y: rect.midY)) === button)
            let rep = button.bitmapImageRepForCachingDisplay(in: button.bounds)!
            button.cacheDisplay(in: button.bounds, to: rep)
            let scale = CGFloat(rep.pixelsWide) / button.bounds.width
            var pawColumns = Set<Int>()
            for y in 0..<rep.pixelsHigh {
                for x in 0..<rep.pixelsWide {
                    let pixel = rep.colorAt(x: x, y: y)!.usingColorSpace(.deviceRGB)!
                    if pixel.alphaComponent > 0.8 && pixel.redComponent - pixel.blueComponent > 0.08 {
                        pawColumns.insert(x)
                    }
                }
            }
            precondition(pawColumns.isEmpty != colored, "Only the color paw styles show fur color in the native button")
            precondition(pawColumns.allSatisfy { CGFloat($0) >= floor(rect.minX * scale) && CGFloat($0) < ceil(rect.maxX * scale) },
                         "The paw stays in the key’s native image rect")
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            precondition(overlay.isHidden)
        }
    }
}
