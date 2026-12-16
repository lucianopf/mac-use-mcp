import CoreGraphics
import Foundation
import ImageIO
import MacUseCore
import ScreenCaptureKit
import UniformTypeIdentifiers

public enum ScreenCaptureError: LocalizedError {
    case inactiveSpaceWindow(appName: String, windowID: CGWindowID, pid: pid_t?, bounds: CGRect)

    public var errorDescription: String? {
        switch self {
        case .inactiveSpaceWindow(let app, let wid, _, _):
            return "Window \(wid) of '\(app)' is in an inactive full-screen Space where macOS suspends window pixel capture. Use read_ui(app=\"\(app)\") for live Accessibility elements, or focus_app if you need pixels."
        }
    }
}

public struct CapturedScreen: Sendable {
    public let image: CGImage
    public let mapping: CaptureMapping
    public let appName: String?
    public let windowID: CGWindowID?
    public let windowTitle: String?
    public let pid: pid_t?
}

public enum ScreenCapture {
    /// Captures either a specific window (even if occluded by another app!) or the main display.
    public static func capture(
        appName: String? = nil,
        windowID: CGWindowID? = nil,
        displayIndex: Int = 0,
        maxEdge: Int = 1280
    ) async throws -> CapturedScreen {
        guard CGPreflightScreenCaptureAccess() else {
            throw NSError(
                domain: "ScreenCapture",
                code: 1,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "Screen Recording permission is required. Enable it in System Settings -> Privacy & Security -> Screen & System Audio Recording.",
                ]
            )
        }

        // Use onScreenWindowsOnly: false so windows on other Spaces or behind full-screen apps
        // can still be captured cleanly in background mode.
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        let cappedMaxEdge = max(320, min(maxEdge, 2560))

        if windowID != nil || (appName != nil && !appName!.trimmingCharacters(in: .whitespaces).isEmpty) {
            let targetWin = try pickWindow(from: content.windows, appName: appName, windowID: windowID)
            let frame = targetWin.frame
            let (outW, outH) = scaledSize(width: frame.width, height: frame.height, maxEdge: cappedMaxEdge)

            let filter = SCContentFilter(desktopIndependentWindow: targetWin)
            let cfg = SCStreamConfiguration()
            cfg.width = outW
            cfg.height = outH
            cfg.showsCursor = false
            cfg.scalesToFit = true

            let cgImage: CGImage
            do {
                cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
            } catch {
                if !targetWin.isOnScreen {
                    throw ScreenCaptureError.inactiveSpaceWindow(
                        appName: targetWin.owningApplication?.applicationName ?? appName ?? "unknown",
                        windowID: targetWin.windowID,
                        pid: targetWin.owningApplication?.processID,
                        bounds: frame
                    )
                }
                throw error
            }
            let mapping = CaptureMapping(
                originX: Double(frame.origin.x),
                originY: Double(frame.origin.y),
                widthPt: Double(frame.width),
                heightPt: Double(frame.height),
                imageW: cgImage.width,
                imageH: cgImage.height
            )
            return CapturedScreen(
                image: cgImage,
                mapping: mapping,
                appName: targetWin.owningApplication?.applicationName ?? appName,
                windowID: targetWin.windowID,
                windowTitle: targetWin.title,
                pid: targetWin.owningApplication?.processID
            )
        }

        // Full display capture.
        guard !content.displays.isEmpty else {
            throw NSError(domain: "ScreenCapture", code: 2, userInfo: [NSLocalizedDescriptionKey: "No active displays found"])
        }
        let idx = max(0, min(displayIndex, content.displays.count - 1))
        let display = content.displays[idx]
        let frame = display.frame
        let (outW, outH) = scaledSize(width: frame.width, height: frame.height, maxEdge: cappedMaxEdge)

        let filter = SCContentFilter(display: display, excludingWindows: [])
        let cfg = SCStreamConfiguration()
        cfg.width = outW
        cfg.height = outH
        cfg.showsCursor = true
        cfg.scalesToFit = true

        let cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
        let mapping = CaptureMapping(
            originX: Double(frame.origin.x),
            originY: Double(frame.origin.y),
            widthPt: Double(frame.width),
            heightPt: Double(frame.height),
            imageW: cgImage.width,
            imageH: cgImage.height
        )
        return CapturedScreen(
            image: cgImage,
            mapping: mapping,
            appName: Windows.frontmostApp?.localizedName,
            windowID: nil,
            windowTitle: nil,
            pid: Windows.frontmostApp?.processIdentifier
        )
    }

    private static func pickWindow(
        from windows: [SCWindow],
        appName: String?,
        windowID: CGWindowID?
    ) throws -> SCWindow {
        if let wid = windowID {
            if let exact = windows.first(where: { $0.windowID == wid }) {
                return exact
            }
            throw NSError(domain: "ScreenCapture", code: 3, userInfo: [NSLocalizedDescriptionKey: "Window ID \(wid) not found on screen"])
        }
        let needle = appName!.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let matches = windows.filter { w in
            guard w.windowLayer == 0, w.frame.width >= 50, w.frame.height >= 50 else { return false }
            let owner = w.owningApplication?.applicationName.lowercased() ?? ""
            let bundle = w.owningApplication?.bundleIdentifier.lowercased() ?? ""
            if owner == needle || owner.contains(needle) || bundle.contains(needle) {
                return true
            }
            return !owner.isEmpty && Windows.editDistance(owner, needle) <= max(1, min(2, needle.count / 3))
        }
        // Prefer exact app name match, on-screen windows, and largest area.
        let sorted = matches.sorted { a, b in
            let aExact = a.owningApplication?.applicationName.lowercased() == needle
            let bExact = b.owningApplication?.applicationName.lowercased() == needle
            if aExact != bExact { return aExact }
            if a.isOnScreen != b.isOnScreen { return a.isOnScreen }
            return (a.frame.width * a.frame.height) > (b.frame.width * b.frame.height)
        }
        guard let best = sorted.first else {
            throw NSError(
                domain: "ScreenCapture",
                code: 4,
                userInfo: [NSLocalizedDescriptionKey: "No visible window found for app '\(appName!)'"]
            )
        }
        return best
    }

    private static func scaledSize(width: CGFloat, height: CGFloat, maxEdge: Int) -> (Int, Int) {
        let w = max(1.0, Double(width))
        let h = max(1.0, Double(height))
        let longest = max(w, h)
        let scale = longest > Double(maxEdge) ? Double(maxEdge) / longest : 1.0
        return (max(2, Int((w * scale).rounded())), max(2, Int((h * scale).rounded())))
    }

    public static func encodeJPEG(_ image: CGImage, quality: Double = 0.80) throws -> Data {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw NSError(domain: "ScreenCapture", code: 5, userInfo: [NSLocalizedDescriptionKey: "Failed to create JPEG encoder"])
        }
        let options = [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        CGImageDestinationAddImage(dest, image, options)
        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain: "ScreenCapture", code: 6, userInfo: [NSLocalizedDescriptionKey: "Failed to encode JPEG"])
        }
        return data as Data
    }
}
