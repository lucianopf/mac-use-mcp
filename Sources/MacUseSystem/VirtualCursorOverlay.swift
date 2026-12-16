import AppKit
import CoreGraphics
import Foundation
import QuartzCore

/// Transparent, click-through virtual cursor overlay rendered natively with CoreAnimation.
/// Shows a smooth animated virtual pointer, click ripple, and short status pill so the user
/// can watch what the agent is doing without losing control of their real mouse cursor.
public final class VirtualCursorOverlay: @unchecked Sendable {
    public static let shared = VirtualCursorOverlay()

    private var enabled: Bool = true
    private var panel: NSPanel?
    private var canvas: VirtualCursorView?
    private var hideTimer: Timer?
    private var lastQuartzPoint: CGPoint?

    private init() {
        if ProcessInfo.processInfo.environment["MAC_USE_CURSOR"] == "0" {
            enabled = false
        }
    }

    public func move(to quartzPoint: CGPoint, label: String? = nil, clickRipple: Bool = false) {
        guard enabled else { return }
        DispatchQueue.main.async { [weak self] in
            self?.present(at: quartzPoint, label: label, clickRipple: clickRipple)
        }
    }

    public func pulse(label: String) {
        guard enabled else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let pt = self.lastQuartzPoint ?? CGPoint(x: 120, y: 120)
            self.present(at: pt, label: label, clickRipple: false)
        }
    }

    private func ensureWindow(for screen: NSScreen) {
        let frame = screen.frame
        if let panel, let canvas {
            if panel.frame != frame {
                panel.setFrame(frame, display: false)
                canvas.frame = NSRect(origin: .zero, size: frame.size)
            }
            return
        }
        let p = NSPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        p.hidesOnDeactivate = false

        let view = VirtualCursorView(frame: NSRect(origin: .zero, size: frame.size))
        p.contentView = view
        self.panel = p
        self.canvas = view
    }

    /// Converts Quartz global screen points (top-left origin of primary display) to AppKit coordinates.
    private func appKitPoint(from quartz: CGPoint) -> (NSScreen, CGPoint)? {
        guard let primary = NSScreen.screens.first else { return nil }
        let primaryHeight = primary.frame.height
        let globalAppKit = CGPoint(x: quartz.x, y: primaryHeight - quartz.y)
        let screen = NSScreen.screens.first(where: { $0.frame.contains(globalAppKit) }) ?? primary
        let local = CGPoint(x: globalAppKit.x - screen.frame.minX, y: globalAppKit.y - screen.frame.minY)
        return (screen, local)
    }

    private func present(at quartzPoint: CGPoint, label: String?, clickRipple: Bool) {
        guard let (screen, localPt) = appKitPoint(from: quartzPoint) else { return }
        lastQuartzPoint = quartzPoint
        ensureWindow(for: screen)
        guard let panel, let canvas else { return }

        panel.alphaValue = 1.0
        panel.orderFrontRegardless()
        canvas.animate(to: localPt, label: label, clickRipple: clickRipple)

        hideTimer?.invalidate()
        hideTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: false) { [weak self] _ in
            guard let self, let panel = self.panel else { return }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.35
                panel.animator().alphaValue = 0.0
            } completionHandler: {
                if panel.alphaValue < 0.05 {
                    panel.orderOut(nil)
                }
            }
        }
    }
}

private final class VirtualCursorView: NSView {
    private let cursorLayer = CAShapeLayer()
    private let pillBgLayer = CALayer()
    private let pillTextLayer = CATextLayer()
    private var currentPos: CGPoint?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        setupLayers()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    private func setupLayers() {
        guard let root = layer else { return }

        // Crisp macOS-style pointer arrow in vibrant teal/emerald with white outline.
        let path = CGMutablePath()
        // Tip sits at (0, 0); body extends down-right (in AppKit bottom-left coords, negative Y is down).
        path.move(to: CGPoint(x: 0, y: 0))
        path.addLine(to: CGPoint(x: 0, y: -22))
        path.addLine(to: CGPoint(x: 5.5, y: -16.8))
        path.addLine(to: CGPoint(x: 9.8, y: -24.5))
        path.addLine(to: CGPoint(x: 13.0, y: -22.8))
        path.addLine(to: CGPoint(x: 8.8, y: -15.2))
        path.addLine(to: CGPoint(x: 15.5, y: -15.0))
        path.closeSubpath()

        cursorLayer.path = path
        cursorLayer.fillColor = NSColor(calibratedRed: 0.06, green: 0.72, blue: 0.51, alpha: 0.96).cgColor
        cursorLayer.strokeColor = NSColor.white.cgColor
        cursorLayer.lineWidth = 1.6
        cursorLayer.lineJoin = .round
        cursorLayer.shadowColor = NSColor.black.cgColor
        cursorLayer.shadowOpacity = 0.38
        cursorLayer.shadowRadius = 4.0
        cursorLayer.shadowOffset = CGSize(width: 0, height: -2)
        cursorLayer.zPosition = 20
        root.addSublayer(cursorLayer)

        pillBgLayer.backgroundColor = NSColor(calibratedRed: 0.07, green: 0.10, blue: 0.16, alpha: 0.90).cgColor
        pillBgLayer.borderColor = NSColor(calibratedRed: 0.16, green: 0.84, blue: 0.62, alpha: 0.75).cgColor
        pillBgLayer.borderWidth = 1.0
        pillBgLayer.cornerRadius = 8.0
        pillBgLayer.shadowColor = NSColor.black.cgColor
        pillBgLayer.shadowOpacity = 0.28
        pillBgLayer.shadowRadius = 5.0
        pillBgLayer.shadowOffset = CGSize(width: 0, height: -2)
        pillBgLayer.zPosition = 15
        pillBgLayer.isHidden = true

        pillTextLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2.0
        pillTextLayer.font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        pillTextLayer.fontSize = 11.5
        pillTextLayer.foregroundColor = NSColor.white.cgColor
        pillTextLayer.alignmentMode = .left
        pillTextLayer.truncationMode = .end
        pillBgLayer.addSublayer(pillTextLayer)
        root.addSublayer(pillBgLayer)
    }

    func animate(to point: CGPoint, label: String?, clickRipple: Bool) {
        let hadPos = currentPos != nil
        currentPos = point

        CATransaction.begin()
        CATransaction.setAnimationDuration(hadPos ? 0.18 : 0.0)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        cursorLayer.position = point

        if let label, !label.isEmpty {
            let trimmed = label.count > 34 ? String(label.prefix(33)) + "…" : label
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11.5, weight: .semibold)]
            let textSize = (trimmed as NSString).size(withAttributes: attrs)
            let pillW = ceil(textSize.width) + 16
            let pillH: CGFloat = 22
            let px = min(max(8, point.x + 18), bounds.width - pillW - 8)
            let py = min(max(8, point.y - 34), bounds.height - pillH - 8)

            pillBgLayer.isHidden = false
            pillBgLayer.frame = CGRect(x: px, y: py, width: pillW, height: pillH)
            pillTextLayer.string = trimmed
            pillTextLayer.frame = CGRect(x: 8, y: 3, width: pillW - 14, height: 16)
        } else {
            pillBgLayer.isHidden = true
        }
        CATransaction.commit()

        if clickRipple {
            spawnRipple(at: point)
        }
    }

    private func spawnRipple(at point: CGPoint) {
        guard let root = layer else { return }
        let ripple = CAShapeLayer()
        let r: CGFloat = 6
        ripple.path = CGPath(ellipseIn: CGRect(x: -r, y: -r, width: r * 2, height: r * 2), transform: nil)
        ripple.position = point
        ripple.fillColor = NSColor(calibratedRed: 0.06, green: 0.72, blue: 0.51, alpha: 0.25).cgColor
        ripple.strokeColor = NSColor(calibratedRed: 0.16, green: 0.90, blue: 0.65, alpha: 0.95).cgColor
        ripple.lineWidth = 2.0
        ripple.zPosition = 10
        root.addSublayer(ripple)

        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 0.6
        scale.toValue = 4.2
        scale.duration = 0.36
        scale.timingFunction = CAMediaTimingFunction(name: .easeOut)

        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1.0
        fade.toValue = 0.0
        fade.duration = 0.36
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)

        let group = CAAnimationGroup()
        group.animations = [scale, fade]
        group.duration = 0.36
        group.fillMode = .forwards
        group.isRemovedOnCompletion = false

        CATransaction.begin()
        CATransaction.setCompletionBlock {
            ripple.removeFromSuperlayer()
        }
        ripple.add(group, forKey: "ripple")
        CATransaction.commit()
    }
}
