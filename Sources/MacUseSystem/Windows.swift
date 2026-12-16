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
    public let isOnScreen: Bool
}

public enum Windows {
    public static var frontmostApp: NSRunningApplication? {
        NSWorkspace.shared.frontmostApplication
    }

    /// Lists normal app windows. With `includeOtherSpaces: true` (default), includes windows
    /// on other Spaces or occluded by full-screen apps so background automation can target them.
    public static func listVisible(appFilter: String? = nil, includeOtherSpaces: Bool = true) -> [WindowInfo] {
        let frontPID = frontmostApp?.processIdentifier ?? -1
        let appsByPID: [pid_t: NSRunningApplication] = Dictionary(
            uniqueKeysWithValues: NSWorkspace.shared.runningApplications.map { ($0.processIdentifier, $0) }
        )
        let onScreenSet: Set<CGWindowID> = {
            guard let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
                return []
            }
            return Set(raw.compactMap { $0[kCGWindowNumber as String] as? CGWindowID })
        }()

        let options: CGWindowListOption = includeOtherSpaces
            ? [.excludeDesktopElements]
            : [.optionOnScreenOnly, .excludeDesktopElements]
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
                  bounds.width >= 50, bounds.height >= 50
            else { continue }

            let app = appsByPID[pid]
            // Skip headless agents/helpers without a regular UI unless explicitly filtered.
            if let app, app.activationPolicy != .regular, (needle == nil || needle!.isEmpty) {
                continue
            }

            let ownerName = (item[kCGWindowOwnerName as String] as? String)
                ?? app?.localizedName
                ?? "PID \(pid)"
            let title = (item[kCGWindowName as String] as? String) ?? ""
            let bundleID = app?.bundleIdentifier

            if let needle, !needle.isEmpty {
                let hay = "\(ownerName) \(bundleID ?? "") \(title)".lowercased()
                if !hay.contains(needle) && editDistance(ownerName.lowercased(), needle) > 2 {
                    continue
                }
            }

            result.append(WindowInfo(
                windowID: wid,
                pid: pid,
                appName: ownerName,
                bundleID: bundleID,
                title: title,
                bounds: bounds,
                isFrontmost: pid == frontPID,
                isOnScreen: onScreenSet.contains(wid)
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
        if let sub = apps.first(where: {
            ($0.localizedName?.lowercased().contains(q) ?? false) ||
            ($0.bundleIdentifier?.lowercased().contains(q) ?? false)
        }) {
            return sub
        }
        // Fuzzy fallback (handles small typos like "Telegram" vs "Telagram").
        let scored = apps.compactMap { app -> (NSRunningApplication, Int)? in
            guard let name = app.localizedName?.lowercased(), !name.isEmpty else { return nil }
            let d = editDistance(name, q)
            return d <= max(1, min(2, q.count / 3)) ? (app, d) : nil
        }.sorted { $0.1 < $1.1 }
        return scored.first?.0
    }

    /// Searches /Applications, ~/Applications, and Chrome Apps for an installed `.app` matching `query` (exact or fuzzy).
    public static func findInstalledAppURL(named query: String) -> URL? {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return nil }
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let dirs = [
            "/Applications",
            "/System/Applications",
            "\(home)/Applications",
            "\(home)/Applications/Chrome Apps.localized",
        ]
        var candidates: [(url: URL, name: String)] = []
        for dir in dirs {
            guard let items = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for item in items where item.hasSuffix(".app") {
                let base = String(item.dropLast(4))
                candidates.append((URL(fileURLWithPath: dir).appendingPathComponent(item), base.lowercased()))
            }
        }
        if let exact = candidates.first(where: { $0.name == q }) { return exact.url }
        if let sub = candidates.first(where: { $0.name.contains(q) || q.contains($0.name) }) { return sub.url }
        let fuzzy = candidates.compactMap { c -> (URL, Int)? in
            let d = editDistance(c.name, q)
            return d <= max(1, min(2, q.count / 3)) ? (c.url, d) : nil
        }.sorted { $0.1 < $1.1 }
        return fuzzy.first?.0
    }

    /// Focuses an already-running app or launches it by name, bringing its window to the front.
    public static func focusOrLaunch(appName: String) async throws -> String {
        if let running = findRunningApp(named: appName) {
            await MainActor.run {
                running.unhide()
                running.activate(options: [.activateAllWindows])
            }
            if NSWorkspace.shared.frontmostApplication?.processIdentifier != running.processIdentifier,
               let url = running.bundleURL {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                proc.arguments = [url.path]
                try? proc.run()
                proc.waitUntilExit()
            }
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

        // Launch via resolved app URL (supports fuzzy name match) or fallback to `/usr/bin/open -a`.
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        if let url = findInstalledAppURL(named: appName) {
            proc.arguments = [url.path]
        } else {
            proc.arguments = ["-a", appName]
        }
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

    public static func editDistance(_ a: String, _ b: String) -> Int {
        let s = Array(a)
        let t = Array(b)
        if s.isEmpty { return t.count }
        if t.isEmpty { return s.count }
        var prev = Array(0...t.count)
        var curr = Array(repeating: 0, count: t.count + 1)
        for i in 1...s.count {
            curr[0] = i
            for j in 1...t.count {
                let cost = s[i - 1] == t[j - 1] ? 0 : 1
                curr[j] = min(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost)
            }
            swap(&prev, &curr)
        }
        return prev[t.count]
    }
}
