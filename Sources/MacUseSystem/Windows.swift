import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import MacUseCore

public struct PermissionStatus: Sendable {
    public let screenRecording: Bool
    public let accessibility: Bool

    public var allGranted: Bool { screenRecording && accessibility }

    public var missingMessage: String? {
        var missing: [String] = []
        if !screenRecording { missing.append("Screen Recording") }
        if !accessibility { missing.append("Accessibility") }
        guard !missing.isEmpty else { return nil }
        return "Missing macOS permission(s): \(missing.joined(separator: ", ")). Grant access in System Settings -> Privacy & Security."
    }
}

public enum Permissions {
    public static func check() -> PermissionStatus {
        let screen = CGPreflightScreenCaptureAccess()
        let ax = AXIsProcessTrusted()
        return PermissionStatus(screenRecording: screen, accessibility: ax)
    }

    public static func requestInteractive() -> PermissionStatus {
        _ = CGRequestScreenCaptureAccess()
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
        return check()
    }
}

public struct WindowInfo: Sendable {
    public let windowID: CGWindowID
    public let pid: pid_t
    public let appName: String
    public let bundleID: String?
    public let title: String
    public let bounds: CGRect
    public let isFrontmost: Bool
}

public enum Windows {
    public static var frontmostApp: NSRunningApplication? {
        NSWorkspace.shared.frontmostApplication
    }

    public static func listVisible(appFilter: String? = nil) -> [WindowInfo] {
        let frontPID = frontmostApp?.processIdentifier ?? -1
        let appsByPID: [pid_t: NSRunningApplication] = Dictionary(
            uniqueKeysWithValues: NSWorkspace.shared.runningApplications.map { ($0.processIdentifier, $0) }
        )
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let rawList = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }

        let needle = appFilter?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var result: [WindowInfo] = []

        for item in rawList {
            let layer = item[kCGWindowLayer as String] as? Int ?? 0
            guard layer == 0 else { continue }
            let alpha = item[kCGWindowAlpha as String] as? Double ?? 1.0
            guard alpha > 0.01 else { continue }
            guard let pid = item[kCGWindowOwnerPID as String] as? pid_t,
                  let wid = item[kCGWindowNumber as String] as? CGWindowID,
                  let boundsDict = item[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  bounds.width >= 40, bounds.height >= 40
            else { continue }

            let app = appsByPID[pid]
            let ownerName = (item[kCGWindowOwnerName as String] as? String)
                ?? app?.localizedName
                ?? "PID \(pid)"
            let title = (item[kCGWindowName as String] as? String) ?? ""
            let bundleID = app?.bundleIdentifier

            if let needle, !needle.isEmpty {
                let hay = "\(ownerName) \(bundleID ?? "") \(title)".lowercased()
                if !hay.contains(needle) { continue }
            }

            result.append(WindowInfo(
                windowID: wid,
                pid: pid,
                appName: ownerName,
                bundleID: bundleID,
                title: title,
                bounds: bounds,
                isFrontmost: pid == frontPID
            ))
        }
        return result
    }

    public static func findRunningApp(named query: String) -> NSRunningApplication? {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return nil }
        let apps = NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }
        if let exact = apps.first(where: {
            $0.localizedName?.lowercased() == q || $0.bundleIdentifier?.lowercased() == q
        }) {
            return exact
        }
        if let prefix = apps.first(where: {
            ($0.localizedName?.lowercased().hasPrefix(q) ?? false) ||
            ($0.bundleIdentifier?.lowercased().hasSuffix(".\(q)") ?? false)
        }) {
            return prefix
        }
        return apps.first(where: {
            ($0.localizedName?.lowercased().contains(q) ?? false) ||
            ($0.bundleIdentifier?.lowercased().contains(q) ?? false)
        })
    }

    /// Focuses an already-running app or launches it by name, bringing its window to the front.
    public static func focusOrLaunch(appName: String) async throws -> String {
        if let running = findRunningApp(named: appName) {
            await MainActor.run {
                running.unhide()
                running.activate(options: [.activateAllWindows])
            }
            // On macOS 14+, cooperative activation may be ignored when called from a background
            // process; `open -a` reliably raises the target app to the foreground.
            if NSWorkspace.shared.frontmostApplication?.processIdentifier != running.processIdentifier,
               let url = running.bundleURL {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                proc.arguments = [url.path]
                try? proc.run()
                proc.waitUntilExit()
            }
            // Raise first AX window in case it was minimized or behind another window.
            let axApp = AXUIElementCreateApplication(running.processIdentifier)
            AXUIElementSetMessagingTimeout(axApp, 0.25)
            var winRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &winRef) == .success,
               let win = winRef {
                AXUIElementSetAttributeValue(win as! AXUIElement, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                AXUIElementPerformAction(win as! AXUIElement, kAXRaiseAction as CFString)
            } else if AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &winRef) == .success,
                      let wins = winRef as? [AXUIElement], let first = wins.first {
                AXUIElementSetAttributeValue(first, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                AXUIElementPerformAction(first, kAXRaiseAction as CFString)
            }
            try? await Task.sleep(nanoseconds: 120_000_000)
            return running.localizedName ?? appName
        }

        // Launch via /usr/bin/open -a
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        proc.arguments = ["-a", appName]
        let errPipe = Pipe()
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()
        if proc.terminationStatus != 0 {
            let msg = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "failed to open app"
            throw NSError(domain: "Windows", code: Int(proc.terminationStatus), userInfo: [NSLocalizedDescriptionKey: msg])
        }
        try? await Task.sleep(nanoseconds: 350_000_000)
        return findRunningApp(named: appName)?.localizedName ?? appName
    }

    public static func openURL(_ urlString: String) throws {
        guard let url = URL(string: urlString), let scheme = url.scheme?.lowercased(),
              ["http", "https", "mailto", "file"].contains(scheme) else {
            throw NSError(domain: "Windows", code: 2, userInfo: [NSLocalizedDescriptionKey: "Invalid or unsupported URL: \(urlString)"])
        }
        if !NSWorkspace.shared.open(url) {
            throw NSError(domain: "Windows", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to open URL: \(urlString)"])
        }
    }
}
