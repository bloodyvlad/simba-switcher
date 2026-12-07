import AppKit
import CoreText

enum LayoutKeycap {
    enum Phase: CaseIterable {
        case idle, descending, pressing, rising
    }

    private static let size = NSSize(width: 22, height: 22)

    static func image(code: String, phase: Phase, style: MenuBarIconStyle) -> NSImage {
        let long = style == .longMonochromePaw
        let label = CTLineCreateWithAttributedString(NSAttributedString(
            string: code,
            attributes: [.font: NSFont.systemFont(ofSize: long ? 12.5 : 10.5, weight: .bold),
                         .foregroundColor: NSColor.black]))
        let image = NSImage(size: long ? NSSize(width: 30, height: 22) : size, flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.saveGState()
            // Cutouts in the template reveal the menu bar in any appearance.
            // Isolate them from the surface onto which AppKit draws the icon.
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            let travel: CGFloat
            switch phase {
            case .idle, .descending: travel = 0
            case .pressing: travel = long ? 2.5 : 1.5
            case .rising: travel = long ? 0.75 : 0.5
            }
            if long { drawLongKey(in: context, travel: travel) }
            else { drawKey(in: context, travel: travel) }
            // At full contact the diagonal paw covers the caption. Avoid
            // isolated slivers of letters showing between the toes.
            if long || phase != .pressing {
                drawLabel(label, in: context, travel: travel, long: long)
            }
            if phase != .idle {
                context.saveGState()
                if long { drawLongPaw(in: context, phase: phase) }
                else if style == .monochromePaw {
                    placePaw(in: context, phase: phase)
                    drawTemplatePaw(in: context)
                }
                context.restoreGState()
            }
            context.endTransparencyLayer()
            context.restoreGState()
            return true
        }
        image.isTemplate = true
        return image
    }

    // The status item tints the cap for its current background. Keep Simba's
    // fur in a separate image so that tint never reaches it.
    static func pawImage(phase: Phase, style: MenuBarIconStyle, photo: NSImage?) -> NSImage? {
        guard phase != .idle, style == .drawnPaw || style == .realisticPaw else { return nil }
        return NSImage(size: size, flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.saveGState()
            placePaw(in: context, phase: phase)
            if style == .realisticPaw, let photo, photo.size.width > 0 {
                let width: CGFloat = 17.5
                let rect = CGRect(x: 11 - width / 2, y: 2.8, width: width,
                                  height: width * photo.size.height / photo.size.width)
                context.interpolationQuality = .high
                photo.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
            } else {
                drawTabbyPaw(in: context)
            }
            context.restoreGState()
            return true
        }
    }

    private static func drawKey(in context: CGContext, travel: CGFloat) {
        // The 18-point square sits low in its slot. The narrow front bevel
        // and slightly tapered sides give the top face a little depth.
        let top = 18.75 - travel
        let body = CGMutablePath()
        body.move(to: CGPoint(x: 5.6, y: top))
        body.addLine(to: CGPoint(x: 16.4, y: top))
        body.addQuadCurve(to: CGPoint(x: 19.35, y: top - 2.8), control: CGPoint(x: 19.2, y: top))
        body.addLine(to: CGPoint(x: 20.0, y: 3.6))
        body.addQuadCurve(to: CGPoint(x: 17.2, y: 0.75), control: CGPoint(x: 20.15, y: 0.75))
        body.addLine(to: CGPoint(x: 4.8, y: 0.75))
        body.addQuadCurve(to: CGPoint(x: 2.0, y: 3.6), control: CGPoint(x: 1.85, y: 0.75))
        body.addLine(to: CGPoint(x: 2.65, y: top - 2.8))
        body.addQuadCurve(to: CGPoint(x: 5.6, y: top), control: CGPoint(x: 2.8, y: top))
        body.closeSubpath()
        context.setFillColor(gray: 0, alpha: 1)
        context.addPath(body)
        context.fillPath()

        let lip = 3.0 - travel
        context.saveGState()
        context.setBlendMode(.destinationOut)
        context.setStrokeColor(gray: 0, alpha: 1)
        context.setLineWidth(0.9)
        context.setLineCap(.round)
        context.move(to: CGPoint(x: 3.5, y: lip + 0.9))
        context.addQuadCurve(to: CGPoint(x: 5.1, y: lip), control: CGPoint(x: 3.8, y: lip))
        context.addLine(to: CGPoint(x: 16.9, y: lip))
        context.addQuadCurve(to: CGPoint(x: 18.5, y: lip + 0.9), control: CGPoint(x: 18.2, y: lip))
        context.strokePath()
        context.restoreGState()
    }

    private static func drawLabel(_ line: CTLine, in context: CGContext, travel: CGFloat, long: Bool) {
        let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        guard bounds.width > 0 else { return }
        let scale = min(1, (long ? 20.5 : 12.5) / bounds.width)
        context.saveGState()
        context.setBlendMode(.destinationOut)
        context.translateBy(x: long ? 15 : 11, y: (long ? 12.8 : 10.8) - travel)
        context.scaleBy(x: scale, y: scale)
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: -bounds.midX, y: -bounds.midY)
        CTLineDraw(line, context)
        context.restoreGState()
    }

    // Original 0.6.10 template. Its wide face, deeper bevel and offset paw
    // are deliberately kept at their original point sizes.
    private static func drawLongKey(in context: CGContext, travel: CGFloat) {
        let top = 20 - travel
        let body = CGMutablePath()
        body.move(to: CGPoint(x: 6.4, y: top))
        body.addLine(to: CGPoint(x: 23.6, y: top))
        body.addQuadCurve(to: CGPoint(x: 27.5, y: top - 3.3), control: CGPoint(x: 27.0, y: top))
        body.addLine(to: CGPoint(x: 28.5, y: 5.0))
        body.addQuadCurve(to: CGPoint(x: 24.8, y: 1.5), control: CGPoint(x: 28.8, y: 1.5))
        body.addLine(to: CGPoint(x: 5.2, y: 1.5))
        body.addQuadCurve(to: CGPoint(x: 1.5, y: 5.0), control: CGPoint(x: 1.2, y: 1.5))
        body.addLine(to: CGPoint(x: 2.5, y: top - 3.3))
        body.addQuadCurve(to: CGPoint(x: 6.4, y: top), control: CGPoint(x: 3.0, y: top))
        body.closeSubpath()
        context.setFillColor(gray: 0, alpha: 1)
        context.addPath(body)
        context.fillPath()

        let lip = 5.5 - travel
        context.saveGState()
        context.setBlendMode(.destinationOut)
        context.setStrokeColor(gray: 0, alpha: 1)
        context.setLineWidth(1)
        context.setLineCap(.round)
        context.move(to: CGPoint(x: 3.6, y: lip + 1.6))
        context.addQuadCurve(to: CGPoint(x: 6.2, y: lip), control: CGPoint(x: 4.1, y: lip))
        context.addLine(to: CGPoint(x: 23.8, y: lip))
        context.addQuadCurve(to: CGPoint(x: 26.4, y: lip + 1.6), control: CGPoint(x: 25.9, y: lip))
        context.strokePath()
        context.restoreGState()
    }

    private static func drawLongPaw(in context: CGContext, phase: Phase) {
        let lift: CGFloat = phase == .pressing ? 0 : (phase == .descending ? 7 : 4)
        context.translateBy(x: lift * 0.22, y: lift)
        let paw = CGMutablePath()
        paw.move(to: CGPoint(x: 20.7, y: 26))
        paw.addLine(to: CGPoint(x: 18.6, y: 18.1))
        paw.addQuadCurve(to: CGPoint(x: 17.3, y: 14.4), control: CGPoint(x: 17.3, y: 16.3))
        paw.addQuadCurve(to: CGPoint(x: 19.6, y: 12.5), control: CGPoint(x: 17.4, y: 11.7))
        paw.addQuadCurve(to: CGPoint(x: 22.7, y: 11.9), control: CGPoint(x: 21.2, y: 10.7))
        paw.addQuadCurve(to: CGPoint(x: 25.8, y: 13.5), control: CGPoint(x: 24.5, y: 11.0))
        paw.addQuadCurve(to: CGPoint(x: 26.9, y: 17.0), control: CGPoint(x: 27.1, y: 14.9))
        paw.addLine(to: CGPoint(x: 29.8, y: 26))
        paw.closeSubpath()
        context.setLineJoin(.round)
        context.setBlendMode(.destinationOut)
        context.setStrokeColor(gray: 0, alpha: 1)
        context.setLineWidth(2.4)
        context.addPath(paw)
        context.strokePath()
        context.setBlendMode(.normal)
        context.setFillColor(gray: 0, alpha: 1)
        context.addPath(paw)
        context.fillPath()
        context.setBlendMode(.destinationOut)
        context.setLineWidth(1)
        context.setLineCap(.round)
        context.move(to: CGPoint(x: 19.6, y: 12.4))
        context.addLine(to: CGPoint(x: 19.9, y: 14.0))
        context.move(to: CGPoint(x: 22.7, y: 11.9))
        context.addLine(to: CGPoint(x: 23.0, y: 13.6))
        context.move(to: CGPoint(x: 20.0, y: 18.8))
        context.addLine(to: CGPoint(x: 22.6, y: 18.1))
        context.move(to: CGPoint(x: 26.8, y: 21.0))
        context.addLine(to: CGPoint(x: 24.3, y: 20.4))
        context.strokePath()
    }

    private static func placePaw(in context: CGContext, phase: Phase) {
        let lift: CGFloat = phase == .pressing ? 0 : (phase == .descending ? 12 : 14)
        // Pivot at the key face, then move along the tilted foreleg's axis.
        context.translateBy(x: 11, y: 9)
        context.rotate(by: -.pi / 9)
        context.translateBy(x: -11, y: -9 + lift)
    }

    private static let paw: CGPath = {
        // Simba's two middle toes project beyond the shorter outside pair.
        // The narrow foreleg continues beyond the upper menu-bar edge.
        let paw = CGMutablePath()
        paw.move(to: CGPoint(x: 6.4, y: 25))
        paw.addQuadCurve(to: CGPoint(x: 4.7, y: 16.8), control: CGPoint(x: 6.5, y: 20.1))
        paw.addQuadCurve(to: CGPoint(x: 2.6, y: 8.4), control: CGPoint(x: 2.3, y: 12.9))
        paw.addCurve(to: CGPoint(x: 6.0, y: 4.9),
                     control1: CGPoint(x: 2.75, y: 6.25), control2: CGPoint(x: 4.65, y: 4.45))
        paw.addCurve(to: CGPoint(x: 10.65, y: 3.65),
                     control1: CGPoint(x: 6.95, y: 3.25), control2: CGPoint(x: 9.25, y: 2.95))
        paw.addCurve(to: CGPoint(x: 15.8, y: 4.35),
                     control1: CGPoint(x: 12.0, y: 2.75), control2: CGPoint(x: 14.55, y: 2.95))
        paw.addCurve(to: CGPoint(x: 19.3, y: 7.8),
                     control1: CGPoint(x: 17.5, y: 4.1), control2: CGPoint(x: 19.05, y: 5.75))
        paw.addQuadCurve(to: CGPoint(x: 18.4, y: 14.7), control: CGPoint(x: 19.8, y: 11.5))
        paw.addQuadCurve(to: CGPoint(x: 17.2, y: 25), control: CGPoint(x: 16.6, y: 19.2))
        paw.closeSubpath()
        return paw
    }()

    private static let toeSeams: CGPath = {
        let seams = CGMutablePath()
        // The short creases disappear under the fur across the ball of the paw.
        for (x, y, dx, length) in [(6.0, 4.9, -0.1, 1.3), (10.65, 3.65, 0.32, 1.8), (15.8, 4.35, -0.35, 1.5)] {
            seams.move(to: CGPoint(x: x, y: y - 0.16))
            seams.addQuadCurve(to: CGPoint(x: x + dx, y: y + length),
                               control: CGPoint(x: x + dx * 0.15, y: y + length * 0.45))
        }
        return seams
    }()

    private static func drawTemplatePaw(in context: CGContext) {
        context.setStrokeColor(gray: 0, alpha: 1)
        context.setFillColor(gray: 0, alpha: 1)
        context.setLineJoin(.round)
        context.setBlendMode(.destinationOut)
        context.setLineWidth(2.2)
        context.addPath(paw)
        context.strokePath()
        context.setBlendMode(.normal)
        context.addPath(paw)
        context.fillPath()
        context.addPath(paw)
        context.clip()
        context.setBlendMode(.destinationOut)
        drawStripes(in: context)
        context.setLineCap(.round)
        context.setStrokeColor(gray: 0, alpha: 0.76)
        context.setLineWidth(0.86)
        context.addPath(toeSeams)
        context.strokePath()
    }

    private static func drawTabbyPaw(in context: CGContext) {
        let charcoal = sRGB(0.19, 0.18, 0.16)
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -0.35), blur: 0.55,
                          color: sRGB(0.15, 0.12, 0.10, 0.6))
        context.setFillColor(charcoal)
        context.addPath(paw)
        context.fillPath()
        context.restoreGState()

        context.addPath(paw)
        context.clip()
        let ends: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        let coat = gradient([sRGB(0.31, 0.31, 0.29), sRGB(0.59, 0.57, 0.51),
                             sRGB(0.68, 0.65, 0.58), sRGB(0.44, 0.43, 0.39)])
        context.drawLinearGradient(coat, start: CGPoint(x: 1.5, y: 9), end: CGPoint(x: 20, y: 12), options: ends)
        let light = sRGB(0.90, 0.86, 0.77, 0.7)
        let highlight = gradient([light, light.copy(alpha: 0)!])
        // One soft reflection extends across the joined toes.
        context.saveGState()
        context.translateBy(x: 10.4, y: 6.7)
        context.scaleBy(x: 8.6, y: 7.4)
        context.drawRadialGradient(highlight, startCenter: .zero, startRadius: 0,
                                   endCenter: .zero, endRadius: 1, options: [])
        context.restoreGState()

        // The tabby markings taper as they wrap around the foreleg.
        context.setFillColor(charcoal.copy(alpha: 0.73)!)
        drawStripes(in: context)

        context.setLineCap(.round)
        context.setLineWidth(0.23)
        for (index, path) in strands.enumerated() {
            context.setStrokeColor(index == 0 ? sRGB(0.18, 0.18, 0.16, 0.41) : sRGB(0.98, 0.95, 0.87, 0.57))
            context.addPath(path)
            context.strokePath()
        }
        context.setStrokeColor(charcoal.copy(alpha: 0.53)!)
        context.setLineWidth(0.72)
        context.addPath(toeSeams)
        context.strokePath()
        context.setLineWidth(0.6)
        context.addPath(paw)
        context.strokePath()
    }

    private static func drawStripes(in context: CGContext) {
        context.move(to: CGPoint(x: 4.5, y: 17.8))
        context.addQuadCurve(to: CGPoint(x: 10.1, y: 16.1), control: CGPoint(x: 8.1, y: 17.6))
        context.addQuadCurve(to: CGPoint(x: 4.1, y: 16.1), control: CGPoint(x: 7.4, y: 15.7))
        context.closePath()
        context.move(to: CGPoint(x: 18.1, y: 20.9))
        context.addQuadCurve(to: CGPoint(x: 12.7, y: 18.7), control: CGPoint(x: 14.9, y: 20.4))
        context.addQuadCurve(to: CGPoint(x: 18.1, y: 19.2), control: CGPoint(x: 16.1, y: 18.7))
        context.closePath()
        context.move(to: CGPoint(x: 3.3, y: 14.9))
        context.addQuadCurve(to: CGPoint(x: 7.5, y: 13.1), control: CGPoint(x: 6.2, y: 14.6))
        context.addQuadCurve(to: CGPoint(x: 3.1, y: 13.6), control: CGPoint(x: 5.1, y: 13.5))
        context.closePath()
        context.fillPath()

    }

    private static func sRGB(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }

    private static func gradient(_ colors: [CGColor]) -> CGGradient {
        CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: nil)!
    }

    // Build two vector paths once. The seed keeps each guard hair anchored to
    // the same spot through the animation and at different backing scales.
    private static let strands: [CGPath] = {
        let paths = [CGMutablePath(), CGMutablePath()]
        var seed: UInt32 = 0x51_6D_62_61
        func fraction() -> CGFloat {
            seed = 1_664_525 &* seed &+ 1_013_904_223
            return CGFloat(seed) / CGFloat(UInt32.max)
        }
        for index in 0..<330 {
            let x = 2 + 18 * fraction(), y = 2 + 23 * fraction()
            let length = 0.45 + 1.1 * fraction()
            let dx = (x - 11) * 0.05 + 0.22 * (fraction() - 0.5)
            let path = paths[index % paths.count]
            path.move(to: CGPoint(x: x, y: y))
            path.addQuadCurve(to: CGPoint(x: x + dx, y: y - length),
                              control: CGPoint(x: x + dx * 0.25, y: y - length * 0.6))
        }
        return paths
    }()
}
