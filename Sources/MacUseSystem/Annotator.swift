import CoreGraphics
import CoreText
import Foundation
import MacUseCore

public enum Annotator {
    /// Renders optional crop, coordinate grid (labeled in original full-image coordinates),
    /// and Set-of-Mark `#N` element badges directly in CoreGraphics (~10–20ms).
    public static func render(
        image: CGImage,
        elements: [IndexedUIElement] = [],
        annotate: Bool = false,
        grid: Bool = false,
        crop: RectInt? = nil
    ) throws -> (image: CGImage, appliedCrop: RectInt?) {
        if !annotate && !grid && crop == nil {
            return (image, nil)
        }

        let origW = image.width
        let origH = image.height
        var baseImage = image
        var ox = 0
        var oy = 0
        var appliedCrop: RectInt? = nil

        if let crop {
            let x0 = max(0, min(origW - 1, crop.x))
            let y0 = max(0, min(origH - 1, crop.y))
            let x1 = max(x0 + 1, min(origW, crop.x + max(1, crop.w)))
            let y1 = max(y0 + 1, min(origH, crop.y + max(1, crop.h)))
            let rect = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
            if let cropped = image.cropping(to: rect) {
                baseImage = cropped
                ox = x0
                oy = y0
                appliedCrop = RectInt(x: x0, y: y0, w: x1 - x0, h: y1 - y0)
            }
        }

        let viewW = baseImage.width
        let viewH = baseImage.height
        let scale = (appliedCrop != nil && max(viewW, viewH) < 500) ? 2 : 1
        let outW = viewW * scale
        let outH = viewH * scale

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: outW * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return (baseImage, appliedCrop)
        }

        ctx.interpolationQuality = .high
        // Draw base image in standard bottom-left CoreGraphics coordinates.
        ctx.draw(baseImage, in: CGRect(x: 0, y: 0, width: outW, height: outH))

        let fontSize: CGFloat = scale == 1 ? 11.0 : 13.0
        let font = CTFontCreateWithName("Menlo-Bold" as CFString, fontSize, nil)

        // Helper to convert top-left (x, y, w, h) to CoreGraphics bottom-left CGRect.
        func cgRect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
            CGRect(x: x, y: CGFloat(outH) - y - h, width: w, height: h)
        }

        func drawTag(_ text: String, atTopLeft x: CGFloat, y: CGFloat, bg: CGColor, fg: CGColor, border: CGColor? = nil) -> CGRect {
            let attrs: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): fg,
            ]
            let attrStr = NSAttributedString(string: text, attributes: attrs)
            let line = CTLineCreateWithAttributedString(attrStr)
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            let textW = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
            let bw = ceil(textW) + 6
            let bh = ceil(ascent + descent) + 4
            let clampedX = max(0, min(CGFloat(outW) - bw, x))
            let clampedY = max(0, min(CGFloat(outH) - bh, y))
            let boxCG = cgRect(clampedX, clampedY, bw, bh)

            ctx.setFillColor(bg)
            ctx.fill(boxCG)
            if let border {
                ctx.setStrokeColor(border)
                ctx.setLineWidth(1.0)
                ctx.stroke(boxCG.insetBy(dx: 0.5, dy: 0.5))
            }

            ctx.textMatrix = .identity
            ctx.textPosition = CGPoint(x: boxCG.minX + 3, y: boxCG.minY + descent + 2)
            CTLineDraw(line, ctx)
            return CGRect(x: clampedX, y: clampedY, width: bw, height: bh)
        }

        let white = CGColor(red: 1, green: 1, blue: 1, alpha: 1)

        if grid {
            let step = (appliedCrop != nil && max(viewW, viewH) <= 400) ? 50 : (appliedCrop != nil ? 100 : 200)
            let gridColor = CGColor(red: 0.0, green: 0.78, blue: 1.0, alpha: 0.45)
            let chipBg = CGColor(red: 0.06, green: 0.09, blue: 0.16, alpha: 0.85)
            ctx.setStrokeColor(gridColor)
            ctx.setLineWidth(1.0)

            let startX = ((ox + step - 1) / step) * step
            var gx = startX
            while gx < ox + viewW {
                let px = CGFloat((gx - ox) * scale)
                ctx.move(to: CGPoint(x: px, y: 0))
                ctx.addLine(to: CGPoint(x: px, y: CGFloat(outH)))
                ctx.strokePath()
                _ = drawTag("\(gx)", atTopLeft: px + 2, y: 2, bg: chipBg, fg: white)
                gx += step
            }

            let startY = ((oy + step - 1) / step) * step
            var gy = startY
            while gy < oy + viewH {
                let py = CGFloat((gy - oy) * scale)
                let cgY = CGFloat(outH) - py
                ctx.move(to: CGPoint(x: 0, y: cgY))
                ctx.addLine(to: CGPoint(x: CGFloat(outW), y: cgY))
                ctx.strokePath()
                _ = drawTag("\(gy)", atTopLeft: 2, y: py + 2, bg: chipBg, fg: white)
                gy += step
            }
        }

        if annotate && !elements.isEmpty {
            let boxStroke = CGColor(red: 0.94, green: 0.27, blue: 0.27, alpha: 0.75)
            let badgeBg = CGColor(red: 0.86, green: 0.15, blue: 0.15, alpha: 0.92)
            let badgeBorder = CGColor(red: 1, green: 1, blue: 1, alpha: 0.85)
            var placed: [CGRect] = []

            for el in elements {
                guard el.cx >= ox, el.cx < ox + viewW, el.cy >= oy, el.cy < oy + viewH else { continue }
                let rx = CGFloat((el.rect.x - ox) * scale)
                let ry = CGFloat((el.rect.y - oy) * scale)
                let rw = max(2, CGFloat(el.rect.w * scale))
                let rh = max(2, CGFloat(el.rect.h * scale))

                ctx.setStrokeColor(boxStroke)
                ctx.setLineWidth(1.0)
                ctx.stroke(cgRect(rx, ry, rw, rh))

                let label = "\(el.id)"
                let estW = CGFloat(label.count * 7 + 8)
                let estH: CGFloat = fontSize + 6
                let candidates: [(CGFloat, CGFloat)] = [
                    (rx, max(0, ry - estH)),
                    (rx, ry),
                    (max(0, rx + rw - estW), ry),
                    (rx, min(CGFloat(outH) - estH, ry + rh)),
                    (rx + (rw - estW) / 2, ry + (rh - estH) / 2),
                ]
                var pick = candidates[0]
                for c in candidates {
                    let test = CGRect(
                        x: max(0, min(CGFloat(outW) - estW, c.0)),
                        y: max(0, min(CGFloat(outH) - estH, c.1)),
                        width: estW,
                        height: estH
                    )
                    if !placed.contains(where: { $0.intersects(test) }) {
                        pick = (test.minX, test.minY)
                        break
                    }
                }
                let actual = drawTag(label, atTopLeft: pick.0, y: pick.1, bg: badgeBg, fg: white, border: badgeBorder)
                placed.append(actual)
            }
        }

        guard let outImage = ctx.makeImage() else {
            return (baseImage, appliedCrop)
        }
        return (outImage, appliedCrop)
    }
}
