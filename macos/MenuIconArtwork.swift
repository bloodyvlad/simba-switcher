import AppKit

/// The Settings previews and the live status button use the same two layers.
/// AppKit tints the template base and leaves the optional colored paw alone.
final class MenuIconArtwork {
    struct Frame {
        let base: NSImage?
        let overlay: NSImage?
    }

    static let shared = MenuIconArtwork()

    private struct Pose: Hashable {
        let style: MenuBarIconStyle
        let phase: LayoutKeycap.Phase
    }

    private let idleCat: NSImage?
    private let pressedCat: NSImage?
    private let sleepingCat: NSImage?
    private let photo: NSImage?
    // Retain only one caption per pose; a user may switch through arbitrary
    // third-party layout identifiers over the lifetime of the app.
    private var keys: [Pose: (code: String, image: NSImage)] = [:]
    private var paws: [Pose: NSImage] = [:]

    init(bundle: Bundle = .main) {
        func cat(_ name: String) -> NSImage? {
            let image = Self.loadPNG(name, bundle: bundle)
            image?.size = NSSize(width: 20, height: 20)
            image?.isTemplate = true
            return image
        }
        idleCat = cat("SimbaMenuIdle")
        pressedCat = cat("SimbaMenuPressed")
        sleepingCat = cat("SimbaMenuSleeping")
        photo = Self.loadPNG("SimbaPawPhoto", bundle: bundle)
    }

    static func loadPNG(_ name: String, bundle: Bundle) -> NSImage? {
        bundle.url(forResource: name, withExtension: "png").flatMap(NSImage.init(contentsOf:))
    }

    func frame(style: MenuBarIconStyle, code: String, phase: LayoutKeycap.Phase, asleep: Bool = false) -> Frame {
        if style == .catTappingButton {
            let cat = phase == .idle ? idleCat : pressedCat
            return Frame(base: asleep ? sleepingCat ?? cat : cat, overlay: nil)
        }
        let pose = Pose(style: style, phase: phase)
        if keys[pose]?.code != code {
            keys[pose] = (code, LayoutKeycap.image(code: code, phase: phase, style: style))
        }
        if paws[pose] == nil, let image = LayoutKeycap.pawImage(phase: phase, style: style, photo: photo) {
            paws[pose] = image
        }
        return Frame(base: keys[pose]?.image, overlay: paws[pose])
    }
}
