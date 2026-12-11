import AppKit
import SwiftUI

/// A panel's drop shadow drawn once and stretched to any size.
///
/// `.shadow` on a panel blurs the silhouette of everything inside it again on
/// every frame that scrolls, and the moving preview behind the glass makes
/// every frame a new one. A bitmap costs one textured quad instead.
struct AuraPanelShadow: View {
    let cornerRadius: CGFloat
    let opacity: Double
    let radius: CGFloat
    let y: CGFloat
    /// For a control too small to stretch, whose blurred corners meet.
    var fixedSize: CGSize?

    var body: some View {
        let shadow = AuraPanelShadowImage.shared(cornerRadius: cornerRadius, opacity: opacity, radius: radius, y: y,
            fixedSize: fixedSize)
        Image(nsImage: shadow.image)
            .resizable(capInsets: EdgeInsets(top: shadow.cap, leading: shadow.cap, bottom: shadow.cap, trailing: shadow.cap))
            .padding(-shadow.margin)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

@MainActor
struct AuraPanelShadowImage {
    private struct Key: Hashable {
        let cornerRadius, radius, y: CGFloat
        let opacity: Double
        let width, height: CGFloat?
    }

    private static var cache: [Key: AuraPanelShadowImage] = [:]

    let image: NSImage
    /// How far the shadow reaches past the panel.
    let margin: CGFloat
    /// The part of the image that keeps its size: the margin plus a corner. Zero for a fixed size.
    let cap: CGFloat

    static func shared(cornerRadius: CGFloat, opacity: Double, radius: CGFloat, y: CGFloat,
                       fixedSize: CGSize? = nil) -> AuraPanelShadowImage {
        let key = Key(cornerRadius: cornerRadius, radius: radius, y: y, opacity: opacity,
            width: fixedSize?.width, height: fixedSize?.height)
        if let image = cache[key] { return image }
        let image = AuraPanelShadowImage(cornerRadius: cornerRadius, opacity: opacity, radius: radius, y: y, fixedSize: fixedSize)
        cache[key] = image
        return image
    }

    private init(cornerRadius: CGFloat, opacity: Double, radius: CGFloat, y: CGFloat, fixedSize: CGSize?) {
        let margin = (radius * 3 + abs(y)).rounded(.up)
        let cap = margin + (cornerRadius + radius * 2).rounded(.up)
        let size = fixedSize.map { CGSize(width: $0.width + margin * 2, height: $0.height + margin * 2) }
            ?? CGSize(width: cap * 2 + 2, height: cap * 2 + 2)
        let scale: CGFloat = 2
        self.margin = margin; self.cap = fixedSize == nil ? cap : 0
        guard let context = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale),
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            image = NSImage(size: size); return
        }
        context.scaleBy(x: scale, y: scale)
        let bounds = CGRect(origin: .zero, size: size)
        let panel = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .path(in: bounds.insetBy(dx: margin, dy: margin)).cgPath
        // Only the part around the panel. Glass is see-through, and a shadow
        // under it would darken the text the glass has to keep readable.
        context.addRect(bounds); context.addPath(panel); context.clip(using: .evenOdd)
        // The panel itself is drawn out of sight, so no dark seam is left on its edge.
        let away = size.width * 4
        context.setShadow(offset: CGSize(width: away * scale, height: -y * scale), blur: radius * 2 * scale,
            color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: opacity))
        context.translateBy(x: -away, y: 0)
        context.addPath(panel)
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        context.fillPath()
        image = context.makeImage().map { NSImage(cgImage: $0, size: size) } ?? NSImage(size: size)
    }
}
