import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import MacUseCore

public struct CachedElement: @unchecked Sendable {
    public let indexed: IndexedUIElement
    public let handle: AXUIElement
    public let pid: pid_t
    public let appName: String?
}

public final class ComputerUseEngine: MCPToolRouter, @unchecked Sendable {
    public static let instructions = """
    Fast native macOS Computer Use MCP (ScreenCaptureKit + Accessibility + CGEvent).
    Workflow:
    1. Use `list_windows` or `read_ui(app=...)` first when you only need to inspect apps/tabs/buttons (fast, no screenshot).
    2. Use `observe(app=...)` to capture a specific app window (works even when covered by another window!) or omit `app` for the full screen. Elements are listed compactly as `#N role "name" @x,y`.
    3. Use `act` with `element_id` (preferred: presses via AX directly when possible, or focuses + clicks via CGEvent) or `x, y` in the last `observe` image pixels. Pass `observe_after: true` to confirm in one round-trip.
    """

    private let lock = NSLock()
    private var lastMapping: CaptureMapping?
    private var lastAppName: String?
    private var lastWindowID: CGWindowID?
    private var elementCache: [Int: CachedElement] = [:]

    public init() {}

    public var tools: [MCPToolDefinition] {
        [
            MCPToolDefinition(
                name: "list_windows",
                description: "List visible macOS apps and windows with window_id, title, bounds, and frontmost status (<20ms, no screenshot).",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "app": .object([
                            "type": .string("string"),
                            "description": .string("Optional app name/title substring filter."),
                        ]),
                    ]),
                ])
            ),
            MCPToolDefinition(
                name: "read_ui",
                description: "Read the Accessibility UI elements of an app (or frontmost app) without taking a screenshot (<30ms). Populates #N element_ids for `act`.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "app": .object([
                            "type": .string("string"),
                            "description": .string("Target app name (e.g. 'Google Chrome', 'Slack'). Defaults to frontmost app."),
                        ]),
                        "filter": .object([
                            "type": .string("string"),
                            "description": .string("Optional case-insensitive text filter on role/name/value."),
                        ]),
                        "max_elements": .object([
                            "type": .string("integer"),
                            "description": .string("Maximum elements to return (default 80, max 250)."),
                        ]),
                    ]),
                ])
            ),
            MCPToolDefinition(
                name: "observe",
                description: "Capture a JPEG screenshot of a specific app/window (even if behind other windows) or the full display, with compact #N Accessibility elements and optional Set-of-Mark badges, pixel grid, or zoom crop.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "app": .object([
                            "type": .string("string"),
                            "description": .string("Capture this app's main window independently (works even behind T3 Code). Omit for full display."),
                        ]),
                        "window_id": .object([
                            "type": .string("integer"),
                            "description": .string("Specific window_id from list_windows."),
                        ]),
                        "include_elements": .object([
                            "type": .string("boolean"),
                            "description": .string("Include numbered Accessibility elements (default true)."),
                        ]),
                        "annotate": .object([
                            "type": .string("boolean"),
                            "description": .string("Draw #N Set-of-Mark badges on the screenshot (default true)."),
                        ]),
                        "grid": .object([
                            "type": .string("boolean"),
                            "description": .string("Draw pixel coordinate grid (default false)."),
                        ]),
                        "crop": .object([
                            "type": .string("array"),
                            "items": .object(["type": .string("integer")]),
                            "description": .string("Optional [x, y, w, h] crop in full-image pixels to zoom in."),
                        ]),
                        "filter": .object([
                            "type": .string("string"),
                            "description": .string("Optional text filter for listed elements."),
                        ]),
                        "max_elements": .object([
                            "type": .string("integer"),
                            "description": .string("Max elements to list (default 80)."),
                        ]),
                        "max_edge": .object([
                            "type": .string("integer"),
                            "description": .string("Longest JPEG edge in pixels (default 1280)."),
                        ]),
                    ]),
                ])
            ),
            MCPToolDefinition(
                name: "act",
                description: "Run one or more macOS UI actions in order: click, double_click, right_click, move, drag, scroll, type, hotkey, focus_app, open_url, wait. Supports element_id (#N from observe/read_ui; uses instant direct AX press when possible) or x, y in the last observe image pixels.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "actions": .object([
                            "type": .string("array"),
                            "description": .string("Ordered list of action objects, e.g. [{\"action\":\"focus_app\",\"app\":\"Google Chrome\"}, {\"action\":\"click\",\"element_id\":12}]"),
                            "items": .object([
                                "type": .string("object"),
                                "properties": .object([
                                    "action": .object([
                                        "type": .string("string"),
                                        "enum": .array([
                                            .string("click"), .string("double_click"), .string("right_click"),
                                            .string("move"), .string("drag"), .string("scroll"),
                                            .string("type"), .string("hotkey"), .string("focus_app"),
                                            .string("open_url"), .string("wait"),
                                        ]),
                                    ]),
                                    "element_id": .object(["type": .string("integer")]),
                                    "x": .object(["type": .string("number")]),
                                    "y": .object(["type": .string("number")]),
                                    "x1": .object(["type": .string("number")]),
                                    "y1": .object(["type": .string("number")]),
                                    "x2": .object(["type": .string("number")]),
                                    "y2": .object(["type": .string("number")]),
                                    "dx": .object(["type": .string("integer")]),
                                    "dy": .object(["type": .string("integer")]),
                                    "text": .object(["type": .string("string")]),
                                    "submit": .object(["type": .string("boolean")]),
                                    "keys": .object(["type": .string("string")]),
                                    "app": .object(["type": .string("string")]),
                                    "url": .object(["type": .string("string")]),
                                    "ms": .object(["type": .string("integer")]),
                                    "button": .object(["type": .string("string")]),
                                    "count": .object(["type": .string("integer")]),
                                ]),
                                "required": .array([.string("action")]),
                            ]),
                        ]),
                        "observe_after": .object([
                            "type": .string("boolean"),
                            "description": .string("Return an updated observe screenshot + elements after the actions finish (default false)."),
                        ]),
                        "wait_ms": .object([
                            "type": .string("integer"),
                            "description": .string("Wait time in ms before observe_after (default 250)."),
                        ]),
                        "observe_app": .object([
                            "type": .string("string"),
                            "description": .string("App to capture in observe_after (defaults to the last observed/focused app)."),
                        ]),
                        "annotate": .object([
                            "type": .string("boolean"),
                            "description": .string("Annotate observe_after screenshot (default true)."),
                        ]),
                    ]),
                    "required": .array([.string("actions")]),
                ])
            ),
        ]
    }

    public func callTool(name: String, arguments: [String: JSONValue]) async -> MCPToolResult {
        do {
            switch name {
            case "list_windows":
                return handleListWindows(arguments)
            case "read_ui":
                return try handleReadUI(arguments)
            case "observe":
                return try await handleObserve(arguments)
            case "act":
                return try await handleAct(arguments)
            default:
                return .text("Unknown tool: \(name)", isError: true)
            }
        } catch {
            return .text("Error: \(error.localizedDescription)", isError: true)
        }
    }

    private func handleListWindows(_ args: [String: JSONValue]) -> MCPToolResult {
        let filter = args["app"]?.stringValue
        let wins = Windows.listVisible(appFilter: filter)
        let perms = Permissions.check()
        var lines: [String] = []
        lines.append("permissions: screen=\(perms.screenRecording ? "ok" : "missing") ax=\(perms.accessibility ? "ok" : "missing") | windows: \(wins.count)")
        for w in wins {
            let front = w.isFrontmost ? " [FRONT]" : ""
            let title = ElementFormat.cleanText(w.title, maxLen: 60) ?? "(untitled)"
            let r = "[\(Int(w.bounds.origin.x)),\(Int(w.bounds.origin.y)),\(Int(w.bounds.width)),\(Int(w.bounds.height))]"
            lines.append("wid=\(w.windowID) \(w.appName)\(front) \(ElementFormat.quote(title)) \(r)")
        }
        return .text(lines.joined(separator: "\n"))
    }

    private func handleReadUI(_ args: [String: JSONValue]) throws -> MCPToolResult {
        guard AXIsProcessTrusted() else {
            throw NSError(
                domain: "MacUse",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Accessibility permission is required. Grant access in System Settings -> Privacy & Security -> Accessibility."]
            )
        }
        let appQuery = args["app"]?.stringValue
        let filter = args["filter"]?.stringValue
        let limit = args["max_elements"]?.intValue ?? 80

        let targetApp: NSRunningApplication?
        if let appQuery, !appQuery.trimmingCharacters(in: .whitespaces).isEmpty {
            targetApp = Windows.findRunningApp(named: appQuery)
            if targetApp == nil {
                throw NSError(domain: "MacUse", code: 2, userInfo: [NSLocalizedDescriptionKey: "Running app not found: \(appQuery)"])
            }
        } else {
            targetApp = Windows.frontmostApp
        }
        guard let app = targetApp else {
            throw NSError(domain: "MacUse", code: 3, userInfo: [NSLocalizedDescriptionKey: "No target or frontmost app found"])
        }

        // Use the app's primary visible window bounds or main screen bounds as coordinate reference.
        let winBounds = Windows.listVisible(appFilter: app.localizedName).first(where: { $0.pid == app.processIdentifier })?.bounds
            ?? CGDisplayBounds(CGMainDisplayID())
        let mapping = CaptureMapping(
            originX: Double(winBounds.origin.x),
            originY: Double(winBounds.origin.y),
            widthPt: Double(winBounds.width),
            heightPt: Double(winBounds.height),
            imageW: max(1, Int(winBounds.width.rounded())),
            imageH: max(1, Int(winBounds.height.rounded()))
        )

        let rawEntries = Accessibility.collect(pid: app.processIdentifier, mapping: mapping)
        let indexed = ElementFormat.select(
            rawEntries.map(\.raw),
            imageW: mapping.imageW,
            imageH: mapping.imageH,
            limit: limit,
            filterText: filter
        )

        storeCache(
            mapping: mapping,
            appName: app.localizedName,
            windowID: nil,
            indexed: indexed,
            rawEntries: rawEntries
        )

        let front = Windows.frontmostApp?.localizedName ?? "unknown"
        var header = "ui_app: \(app.localizedName ?? "unknown") | frontmost: \(front) | elements: \(indexed.count)"
        if let filter, !filter.isEmpty { header += " (filter: \(filter))" }
        let body = ElementFormat.formatLines(indexed)
        return .text(body.isEmpty ? "\(header)\n(no matching elements)" : "\(header)\n\(body)")
    }

    private func handleObserve(_ args: [String: JSONValue]) async throws -> MCPToolResult {
        let appName = args["app"]?.stringValue
        let windowID = args["window_id"]?.intValue.map { CGWindowID($0) }
        let includeElements = args["include_elements"]?.boolValue ?? true
        let annotate = args["annotate"]?.boolValue ?? true
        let grid = args["grid"]?.boolValue ?? false
        let filter = args["filter"]?.stringValue
        let maxElements = args["max_elements"]?.intValue ?? 80
        let maxEdge = args["max_edge"]?.intValue ?? 1280

        var cropRect: RectInt? = nil
        if let cropArr = args["crop"]?.arrayValue, cropArr.count == 4,
           let cx = cropArr[0].intValue, let cy = cropArr[1].intValue,
           let cw = cropArr[2].intValue, let ch = cropArr[3].intValue {
            cropRect = RectInt(x: cx, y: cy, w: cw, h: ch)
        }

        let captured = try await ScreenCapture.capture(
            appName: appName,
            windowID: windowID,
            maxEdge: maxEdge
        )

        var rawEntries: [AXHandleEntry] = []
        var indexed: [IndexedUIElement] = []
        if includeElements, let pid = captured.pid, AXIsProcessTrusted() {
            rawEntries = Accessibility.collect(pid: pid, mapping: captured.mapping)
            indexed = ElementFormat.select(
                rawEntries.map(\.raw),
                imageW: captured.mapping.imageW,
                imageH: captured.mapping.imageH,
                limit: maxElements,
                filterText: filter
            )
            storeCache(
                mapping: captured.mapping,
                appName: captured.appName,
                windowID: captured.windowID,
                indexed: indexed,
                rawEntries: rawEntries
            )
        } else {
            storeCache(
                mapping: captured.mapping,
                appName: captured.appName,
                windowID: captured.windowID,
                indexed: [],
                rawEntries: []
            )
        }

        let (renderedImage, appliedCrop) = try Annotator.render(
            image: captured.image,
            elements: indexed,
            annotate: annotate && !indexed.isEmpty,
            grid: grid,
            crop: cropRect
        )
        let jpegData = try ScreenCapture.encodeJPEG(renderedImage, quality: 0.80)
        let b64 = jpegData.base64EncodedString()

        let front = Windows.frontmostApp?.localizedName ?? "unknown"
        var meta = "image: \(captured.mapping.imageW)x\(captured.mapping.imageH) | frontmost: \(front)"
        if let app = captured.appName {
            meta += " | captured_app: \(app)"
        }
        if let wid = captured.windowID {
            meta += " | wid: \(wid)"
        }
        if let c = appliedCrop {
            meta += " | crop: [\(c.x),\(c.y),\(c.w),\(c.h)]"
        }
        if includeElements {
            meta += " | elements: \(indexed.count)"
            if !AXIsProcessTrusted() {
                meta += " (Accessibility permission missing)"
            }
        }

        let elLines = ElementFormat.formatLines(indexed)
        let text = elLines.isEmpty ? meta : "\(meta)\n\(elLines)"
        return MCPToolResult(content: [
            .text(text),
            .image(base64: b64, mimeType: "image/jpeg"),
        ])
    }

    private func handleAct(_ args: [String: JSONValue]) async throws -> MCPToolResult {
        guard let rawActions = args["actions"]?.arrayValue, !rawActions.isEmpty else {
            throw NSError(domain: "MacUse", code: 10, userInfo: [NSLocalizedDescriptionKey: "'actions' must be a non-empty array"])
        }
        let steps = try rawActions.map { try ActionStep.parse($0) }
        var logLines: [String] = []
        var focusedAppName: String? = nil

        for step in steps {
            switch step {
            case .focusApp(let name):
                let resolved = try await Windows.focusOrLaunch(appName: name)
                focusedAppName = resolved
                logLines.append("focus_app \(ElementFormat.quote(resolved)) -> ok")

            case .openURL(let url):
                try Windows.openURL(url)
                logLines.append("open_url \(ElementFormat.quote(url)) -> ok")

            case .wait(let ms):
                if ms > 0 {
                    try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000)
                }
                logLines.append("wait \(ms)ms -> ok")

            case .hotkey(let combo, let raw):
                try InputExecutor.postHotkey(combo)
                logLines.append("hotkey \(raw) -> ok")

            case .type(let text, let elementID, let submit):
                if let eid = elementID {
                    let cached = try lookupElement(eid)
                    if let app = cached.appName, Windows.frontmostApp?.processIdentifier != cached.pid {
                        _ = try? await Windows.focusOrLaunch(appName: app)
                    }
                    _ = Accessibility.focus(cached.handle)
                    let pt = CGPoint(x: cached.indexed.globalCenterX, y: cached.indexed.globalCenterY)
                    try InputExecutor.postMouseClick(at: pt, button: .left, count: 1)
                    try? await Task.sleep(nanoseconds: 60_000_000)
                }
                try InputExecutor.postUnicodeText(text)
                if submit {
                    try? await Task.sleep(nanoseconds: 40_000_000)
                    try InputExecutor.postHotkey(KeyCombo(keyCode: 0x24))
                }
                logLines.append("type \(text.count) chars\(submit ? " + return" : "") -> ok")

            case .click(let elementID, let x, let y, let button, let count):
                if let eid = elementID {
                    let cached = try lookupElement(eid)
                    // Fast path: direct AX press/select on the cached AXUIElement!
                    // Works instantaneously even if the target window is behind another app.
                    if button == .left && count == 1,
                       let via = Accessibility.press(cached.handle, subrole: cached.indexed.subrole) {
                        logLines.append("click #\(eid) (\(cached.indexed.name ?? cached.indexed.shortRole)) -> ok via \(via)")
                        continue
                    }
                    // Fallback: bring target app forward so CGEvent hits the intended window, then click.
                    if let app = cached.appName, Windows.frontmostApp?.processIdentifier != cached.pid {
                        _ = try? await Windows.focusOrLaunch(appName: app)
                    }
                    let pt = CGPoint(x: cached.indexed.globalCenterX, y: cached.indexed.globalCenterY)
                    try InputExecutor.postMouseClick(at: pt, button: button, count: count)
                    logLines.append("click #\(eid) @\(Int(pt.x)),\(Int(pt.y)) -> ok via cgevent")
                } else if let x, let y {
                    let pt = try toGlobalPoint(imageX: x, imageY: y)
                    try InputExecutor.postMouseClick(at: pt, button: button, count: count)
                    logLines.append("click \(Int(x)),\(Int(y)) -> ok via cgevent")
                }

            case .move(let elementID, let x, let y):
                let pt: CGPoint
                if let eid = elementID {
                    let cached = try lookupElement(eid)
                    pt = CGPoint(x: cached.indexed.globalCenterX, y: cached.indexed.globalCenterY)
                } else if let x, let y {
                    pt = try toGlobalPoint(imageX: x, imageY: y)
                } else {
                    continue
                }
                try InputExecutor.postMouseMove(to: pt)
                logLines.append("move -> ok")

            case .drag(let x1, let y1, let x2, let y2):
                let p1 = try toGlobalPoint(imageX: x1, imageY: y1)
                let p2 = try toGlobalPoint(imageX: x2, imageY: y2)
                try InputExecutor.postDrag(from: p1, to: p2)
                logLines.append("drag -> ok")

            case .scroll(let elementID, let x, let y, let dx, let dy):
                var pt: CGPoint? = nil
                if let eid = elementID {
                    let cached = try lookupElement(eid)
                    pt = CGPoint(x: cached.indexed.globalCenterX, y: cached.indexed.globalCenterY)
                } else if let x, let y {
                    pt = try toGlobalPoint(imageX: x, imageY: y)
                }
                try InputExecutor.postScroll(at: pt, dx: dx, dy: dy)
                logLines.append("scroll (\(dx),\(dy)) -> ok")
            }
        }

        let summary = logLines.joined(separator: "\n")
        if args["observe_after"]?.boolValue == true {
            let waitMS = max(50, min(args["wait_ms"]?.intValue ?? 250, 3000))
            try? await Task.sleep(nanoseconds: UInt64(waitMS) * 1_000_000)

            let snapshotApp: String? = args["observe_app"]?.stringValue ?? focusedAppName ?? currentAppName()
            var obsArgs: [String: JSONValue] = [
                "include_elements": .bool(true),
                "annotate": .bool(args["annotate"]?.boolValue ?? true),
            ]
            if let snapshotApp {
                obsArgs["app"] = .string(snapshotApp)
            }
            let obs = try await handleObserve(obsArgs)
            var merged: [MCPContent] = []
            if case .text(let obsText) = obs.content.first {
                merged.append(.text("actions:\n\(summary)\n---\n\(obsText)"))
                merged.append(contentsOf: obs.content.dropFirst())
            } else {
                merged.append(.text("actions:\n\(summary)"))
                merged.append(contentsOf: obs.content)
            }
            return MCPToolResult(content: merged, isError: obs.isError)
        }

        return .text(summary)
    }

    private func storeCache(
        mapping: CaptureMapping,
        appName: String?,
        windowID: CGWindowID?,
        indexed: [IndexedUIElement],
        rawEntries: [AXHandleEntry]
    ) {
        lock.lock()
        defer { lock.unlock() }
        self.lastMapping = mapping
        self.lastAppName = appName
        self.lastWindowID = windowID
        var map: [Int: CachedElement] = [:]
        for item in indexed {
            if item.sourceIndex >= 0 && item.sourceIndex < rawEntries.count {
                let entry = rawEntries[item.sourceIndex]
                map[item.id] = CachedElement(indexed: item, handle: entry.element, pid: entry.pid, appName: appName)
            }
        }
        self.elementCache = map
    }

    private func currentAppName() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return lastAppName
    }

    private func lookupElement(_ id: Int) throws -> CachedElement {
        lock.lock()
        defer { lock.unlock() }
        guard let el = elementCache[id] else {
            throw NSError(
                domain: "MacUse",
                code: 11,
                userInfo: [NSLocalizedDescriptionKey: "Unknown element_id #\(id). Call observe or read_ui first."]
            )
        }
        return el
    }

    private func toGlobalPoint(imageX: Double, imageY: Double) throws -> CGPoint {
        lock.lock()
        let mapping = lastMapping
        lock.unlock()
        guard let mapping else {
            throw NSError(
                domain: "MacUse",
                code: 12,
                userInfo: [NSLocalizedDescriptionKey: "No coordinate mapping yet. Call observe first before using pixel x, y."]
            )
        }
        let g = mapping.toGlobal(imageX: imageX, imageY: imageY)
        return CGPoint(x: g.x, y: g.y)
    }
}
