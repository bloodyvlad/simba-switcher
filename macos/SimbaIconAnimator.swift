import AppKit
import Carbon

/// The key uses AppKit's status-item tint. The paw draws in its own colors
/// over the same image rectangle, including when the button also has a title.
private final class PawOverlay: NSView {
    private var paw: NSImage?

    init() {
        super.init(frame: .zero)
        autoresizingMask = [.width, .height]
        isHidden = true
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { return nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func display(_ image: NSImage?) {
        guard paw !== image else { return }
        paw = image
        isHidden = paw == nil
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let paw, let button = superview as? NSStatusBarButton,
              let rect = button.cell?.imageRect(forBounds: button.bounds) else { return }
        paw.draw(in: convert(rect, from: button), from: .zero, operation: .sourceOver,
                 fraction: 1, respectFlipped: true, hints: nil)
    }
}

/// The Dock and menu bar share a short, event-driven keypress animation.
final class SimbaIconAnimator {
    enum RestingPose {
        case awake, filtered, disabled
    }

    struct Source {
        let id: String
        let code: String

        init(id: String, language: String? = nil, name: String? = nil) {
            self.id = id
            let layout = id.split(separator: ".").last?.lowercased() ?? ""
            let base = language?.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first
            if id.hasPrefix("com.apple.keylayout.") {
                if layout == "us" || layout == "abc" || layout.hasPrefix("usinternational") || layout == "usextended" {
                    code = "US"
                    return
                }
                if layout.hasPrefix("british") {
                    code = "GB"
                    return
                }
            }
            switch base {
            case "ru": code = "РУ"
            case "uk": code = "УК"
            case let tag? where tag.count >= 2 && tag != "und" && tag != "mul":
                code = String(tag.prefix(3)).uppercased()
            default:
                // A just-confirmed switch can arrive before TIS lets us read the
                // destination metadata. Known keyboard IDs are unambiguous.
                if layout.hasPrefix("russian") { code = "РУ" }
                else if layout.hasPrefix("ukrainian") { code = "УК" }
                else if layout.hasPrefix("polish") { code = "PL" }
                else if layout.hasPrefix("spanish") { code = "ES" }
                else if layout.hasPrefix("german") { code = "DE" }
                else if layout.hasPrefix("french") { code = "FR" }
                else if layout.hasPrefix("brazilian") || layout.hasPrefix("portuguese") { code = "PT" }
                else {
                    let letters = (name ?? String(layout)).filter(\.isLetter)
                    code = letters.isEmpty ? "–" : String(letters.uppercased().prefix(2))
                }
            }
        }
    }

    private let artwork: MenuIconArtwork
    private let idleDock: NSImage?
    private let pressedDock: NSImage?
    private let readSource: () -> Source?
    private let reduceMotion: () -> Bool
    private let dockImage = NSImageView()
    private let pawOverlay = PawOverlay()
    private weak var button: NSStatusBarButton?
    private var source: Source?
    private var previousCode: String?
    private var menuStyle: MenuBarIconStyle = .realisticPaw
    private var phase: LayoutKeycap.Phase = .idle
    private var nextFrame: DispatchWorkItem?
    private var restingPose = RestingPose.awake
    private var isOwnedPress = false
    private var releaseCatFirst = false
    private var observationQueued = false

    init(bundle: Bundle = .main, readSource: @escaping () -> Source? = SimbaIconAnimator.currentSource,
         reduceMotion: @escaping () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }) {
        artwork = bundle == .main ? .shared : MenuIconArtwork(bundle: bundle)
        idleDock = MenuIconArtwork.loadPNG("SimbaIdle", bundle: bundle)
        pressedDock = MenuIconArtwork.loadPNG("SimbaPressed", bundle: bundle)
        self.readSource = readSource
        self.reduceMotion = reduceMotion
    }

    func attach(to button: NSStatusBarButton?) {
        pawOverlay.removeFromSuperview()
        self.button = button
        source = readSource()
        button?.imagePosition = .imageLeft
        if let button {
            pawOverlay.frame = button.bounds
            button.addSubview(pawOverlay)
        }
        let tile = NSApp.dockTile
        dockImage.frame = NSRect(origin: .zero, size: tile.size)
        dockImage.autoresizingMask = [.width, .height]
        dockImage.imageScaling = .scaleProportionallyUpOrDown
        if idleDock != nil { tile.contentView = dockImage }
        finishAnimation()
    }

    func setMenuStyle(_ style: MenuBarIconStyle) {
        guard menuStyle != style else { return }
        menuStyle = style
        finishAnimation()
    }

    func setRestingPose(_ pose: RestingPose) {
        guard pose != restingPose else { return }
        restingPose = pose
        if pose != .awake { isOwnedPress = false }
        show()
    }

    /// A confirmed switch can have the same destination as our cache if a
    /// prior system notification was missed. The supplied origin is authoritative.
    func didSelectSource(from previous: String?, to current: String) {
        guard previous != current else { return }
        let live = readSource()
        previousCode = previous == source?.id ? source?.code : previous.map { Source(id: $0).code }
        source = live?.id == current ? live : Source(id: current)
        animateSelection(owned: true)
    }

    func inputSourceChanged() {
        // TIS can broadcast before the owning select() has returned.
        guard !observationQueued else { return }
        observationQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.observationQueued = false
            guard let live = self.readSource(), live.id != self.source?.id else { return }
            let hadSource = self.source != nil
            self.source = live
            if hadSource { self.animateSelection(owned: false) }
            else { self.finishAnimation() }
        }
    }

    private var catIsPressed: Bool {
        phase != .idle && !(phase == .descending && releaseCatFirst)
    }

    private func animateSelection(owned: Bool) {
        nextFrame?.cancel()
        if reduceMotion() { finishAnimation(); return }
        releaseCatFirst = catIsPressed
        isOwnedPress = owned
        advance(to: .descending)
    }

    private func advance(to newPhase: LayoutKeycap.Phase) {
        phase = newPhase
        show()
        let next: LayoutKeycap.Phase
        let delay: Int
        switch phase {
        case .descending: (next, delay) = (.pressing, 65)
        case .pressing: (next, delay) = (.rising, 140)
        case .rising: (next, delay) = (.idle, 115)
        case .idle: nextFrame = nil; return
        }
        let work = DispatchWorkItem { [weak self] in self?.advance(to: next) }
        nextFrame = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delay), execute: work)
    }

    private func finishAnimation() {
        nextFrame?.cancel()
        nextFrame = nil
        phase = .idle
        isOwnedPress = false
        show()
    }

    deinit { nextFrame?.cancel() }

    private func show() {
        if let image = catIsPressed ? pressedDock : idleDock, dockImage.image !== image {
            dockImage.image = image
            NSApp.dockTile.display()
        }
        guard let button else { return }
        let frame: MenuIconArtwork.Frame
        let currentCode = source?.code ?? "–"
        switch menuStyle {
        case .catTappingButton:
            let asleep = restingPose == .disabled || (restingPose == .filtered && !(isOwnedPress && catIsPressed))
            frame = artwork.frame(style: menuStyle, code: currentCode, phase: catIsPressed ? .pressing : .idle,
                                  asleep: asleep)
            button.alphaValue = 1
            button.setAccessibilityValue(nil)
        case .monochromePaw, .longMonochromePaw, .drawnPaw, .realisticPaw:
            let visiblePhase = isOwnedPress && restingPose != .disabled ? phase : .idle
            let code = visiblePhase == .descending ? previousCode ?? currentCode : currentCode
            frame = artwork.frame(style: menuStyle, code: code, phase: visiblePhase)
            button.alphaValue = restingPose == .awake ? 1 : 0.7
            button.setAccessibilityValue(currentCode)
        }
        if button.image !== frame.base { button.image = frame.base }
        pawOverlay.display(frame.overlay)
    }

    private static func currentSource() -> Source? {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return nil }
        func string(_ key: CFString) -> String? {
            TISGetInputSourceProperty(source, key).map { Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String }
        }
        guard let id = string(kTISPropertyInputSourceID) else { return nil }
        let languages = TISGetInputSourceProperty(source, kTISPropertyInputSourceLanguages)
            .flatMap { Unmanaged<CFArray>.fromOpaque($0).takeUnretainedValue() as? [String] }
        return Source(id: id, language: languages?.first, name: string(kTISPropertyLocalizedName))
    }
}
