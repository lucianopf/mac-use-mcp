import AppKit
import CoreGraphics
import Foundation
import QuartzCore

/// Transparent, click-through virtual cursor overlay rendered natively with CoreAnimation.
/// Stays visible on screen throughout active MCP usage (list_windows, read_ui, observe, act)
/// with smooth gliding, click ripples, and a live status pill, fading out only after idle timeout.
public final class VirtualCursorOverlay: @unchecked Sendable {
    public static let shared = VirtualCursorOverlay()

    private var enabled: Bool = true
    private var panel: NSPanel?
    private var canvas: VirtualCursorView?
    private var hideTimer: Timer?
    private var lastQuartzPoint: CGPoint?
    private let idleTimeoutSeconds: TimeInterval = 15.0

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

    /// Shows or keeps the virtual cursor visible with an updated status pill (e.g. "Reading Chrome").
    /// If no prior target coordinate exists yet, anchors near the upper-right of the active screen.
    public func pulse(label: String, at quartzPoint: CGPoint? = nil) {
        guard enabled else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let pt = quartzPoint ?? self.lastQuartzPoint ?? self.defaultAnchorPoint()
            self.present(at: pt, label: label, clickRipple: false)
        }
    }

    private func defaultAnchorPoint() -> CGPoint {
        if let primary = NSScreen.screens.first {
            return CGPoint(x: max(120, primary.frame.width - 240), y: 110)
        }
        return CGPoint(x: 240, y: 110)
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
        let clampedX = min(max(screen.frame.minX + 12, globalAppKit.x), screen.frame.maxX - 12)
        let clampedY = min(max(screen.frame.minY + 12, globalAppKit.y), screen.frame.maxY - 12)
        let local = CGPoint(x: clampedX - screen.frame.minX, y: clampedY - screen.frame.minY)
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
        hideTimer = Timer.scheduledTimer(withTimeInterval: idleTimeoutSeconds, repeats: false) { [weak self] _ in
            guard let self, let panel = self.panel else { return }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.4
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
    private let auraLayer = CAShapeLayer()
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

        // Soft pulsing aura behind the virtual cursor tip so it is always easy to spot.
        let ar: CGFloat = 11
        auraLayer.path = CGPath(ellipseIn: CGRect(x: -ar, y: -ar, width: ar * 2, height: ar * 2), transform: nil)
        auraLayer.fillColor = NSColor(calibratedRed: 0.06, green: 0.78, blue: 0.56, alpha: 0.20).cgColor
        auraLayer.strokeColor = NSColor(calibratedRed: 0.16, green: 0.88, blue: 0.65, alpha: 0.55).cgColor
        auraLayer.lineWidth = 1.2
        auraLayer.zPosition = 12
        let pulse = CABasicAnimation(keyPath: "transform.scale")
        pulse.fromValue = 0.85
        pulse.toValue = 1.25
        pulse.duration = 1.1
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        auraLayer.add(pulse, forKey: "idlePulse")
        root.addSublayer(auraLayer)

        // Crisp macOS-style pointer arrow in vibrant teal/emerald with white outline.
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 0, y: 0))
        path.addLine(to: CGPoint(x: 0, y: -24))
        path.addLine(to: CGPoint(x: 6.0, y: -18.2))
        path.addLine(to: CGPoint(x: 10.6, y: -26.5))
        path.addLine(to: CGPoint(x: 14.0, y: -24.6))
        path.addLine(to: CGPoint(x: 9.5, y: -16.4))
        path.addLine(to: CGPoint(x: 16.8, y: -16.2))
        path.closeSubpath()

        cursorLayer.path = path
        cursorLayer.fillColor = NSColor(calibratedRed: 0.06, green: 0.72, blue: 0.51, alpha: 0.98).cgColor
        cursorLayer.strokeColor = NSColor.white.cgColor
        cursorLayer.lineWidth = 1.8
        cursorLayer.lineJoin = .round
        cursorLayer.shadowColor = NSColor.black.cgColor
        cursorLayer.shadowOpacity = 0.42
        cursorLayer.shadowRadius = 4.5
        cursorLayer.shadowOffset = CGSize(width: 0, height: -2)
        cursorLayer.zPosition = 20
        root.addSublayer(cursorLayer)

        pillBgLayer.backgroundColor = NSColor(calibratedRed: 0.07, green: 0.10, blue: 0.16, alpha: 0.92).cgColor
        pillBgLayer.borderColor = NSColor(calibratedRed: 0.16, green: 0.84, blue: 0.62, alpha: 0.80).cgColor
        pillBgLayer.borderWidth = 1.0
        pillBgLayer.cornerRadius = 8.0
        pillBgLayer.shadowColor = NSColor.black.cgColor
        pillBgLayer.shadowOpacity = 0.30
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
        auraLayer.position = point

        if let label, !label.isEmpty {
            let trimmed = label.count > 36 ? String(label.prefix(35)) + "…" : label
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11.5, weight: .semibold)]
            let textSize = (trimmed as NSString).size(withAttributes: attrs)
            let pillW = ceil(textSize.width) + 16
            let pillH: CGFloat = 22
            let px = min(max(8, point.x + 20), bounds.width - pillW - 8)
            let py = min(max(8, point.y - 36), bounds.height - pillH - 8)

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
        scale.toValue = 4.4
        scale.duration = 0.38
        scale.timingFunction = CAMediaTimingFunction(name: .easeOut)

        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1.0
        fade.toValue = 0.0
        fade.duration = 0.38
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)

        let group = CAAnimationGroup()
        group.animations = [scale, fade]
        group.duration = 0.38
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
