import AppKit

enum MenuBarIcon {
    static func makeImage(size: CGFloat = 18) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }

            // Geometry matches Sources/ClipsterApp/Resources/AppIcon.icon (1024x1024 canvas).
            let glyphScale = (rect.height * 0.88) / 708.0
            let tx = rect.minX + (rect.width - 1024.0 * glyphScale) / 2.0
            let ty = rect.minY + (rect.height - (156.0 + 864.0) * glyphScale) / 2.0

            ctx.saveGState()
            // Isolate `.clear` blending so clearing behind the clip never erases the status bar background.
            ctx.beginTransparencyLayer(in: rect, auxiliaryInfo: nil)
            ctx.translateBy(x: tx, y: ty)
            ctx.scaleBy(x: glyphScale, y: glyphScale)

            let strokeWidth: CGFloat = 56.0
            ctx.setStrokeColor(NSColor.black.cgColor)
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.setLineWidth(strokeWidth)

            let boardRect = CGRect(
                x: 236 + strokeWidth / 2,
                y: 220 + strokeWidth / 2,
                width: 552 - strokeWidth,
                height: 644 - strokeWidth
            )
            ctx.addPath(CGPath(roundedRect: boardRect, cornerWidth: 84, cornerHeight: 84, transform: nil))
            ctx.strokePath()

            ctx.setBlendMode(.clear)
            let clipClear = CGRect(x: 364, y: 132, width: 296, height: 160)
            ctx.addPath(CGPath(roundedRect: clipClear, cornerWidth: 56, cornerHeight: 56, transform: nil))
            ctx.fillPath()

            ctx.setBlendMode(.normal)
            let clipPath = CGMutablePath()
            clipPath.addRoundedRect(in: CGRect(x: 388, y: 156, width: 248, height: 112), cornerWidth: 40, cornerHeight: 40)
            clipPath.addRoundedRect(in: CGRect(x: 470, y: 198, width: 84, height: 28), cornerWidth: 14, cornerHeight: 14)
            ctx.addPath(clipPath)
            ctx.fillPath(using: .evenOdd)

            let bars = [
                CGRect(x: 344, y: 408, width: 336, height: 62),
                CGRect(x: 344, y: 520, width: 268, height: 62),
                CGRect(x: 344, y: 632, width: 192, height: 62)
            ]
            for bar in bars {
                ctx.addPath(CGPath(roundedRect: bar, cornerWidth: 31, cornerHeight: 31, transform: nil))
            }
            ctx.fillPath()

            ctx.endTransparencyLayer()
            ctx.restoreGState()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Clipster"
        return image
    }
}
