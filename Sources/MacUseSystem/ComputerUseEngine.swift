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
    Fast native macOS Computer Use MCP (ScreenCaptureKit + Accessibility + CGEvent + virtual cursor overlay).
    Speed & Background Workflow:
    1. FASTEST: pass `"app"` + `"target"` (and optional `"role"`) directly inside `act` to resolve UI elements by label in one call without calling `read_ui` first! Example:
       `act(app="Telagram", actions=[{"action":"type","target":"Enviar mensagem","role":"text_area","text":"Oi!"}, {"action":"wait_for","target":"Enviar agora?","role":"button"}, {"action":"click","target":"Enviar agora?","role":"button"}])`
    2. Use `read_ui(app=...)` when you need to discover labels/ids (fast, zero image tokens, works across Spaces/background via AXMainWindow).
    3. Use `observe(app=...)` only when visual layout matters. macOS suspends pixel capture for inactive full-screen Spaces (observe falls back to live AX elements there).
    4. `act` defaults to `background: true` (direct AX press / verified PID input without stealing focus or moving the real mouse, while animating the virtual cursor).
    5. Always pass `element_id` or `target` directly on `type` actions — no separate click needed, and it verifies readback before any submit.
    6. Electron/Chromium notes in background:
       - Prefer clicking the Send button via `target`/`element_id` (`ax-press`) if `submit: true` reports Return unconfirmed.
       - If a navigation tab/button ignores `ax-press` in background, retry `click` with `"method": "pid"` or fall back to `background: false`.
       - Avoid global modal hotkeys like `cmd+k` in background if you don't want the app to self-activate and switch Spaces.
       - In inactive full-screen Spaces, Chromium/Electron may freeze list rendering after sending; the input clearing and Send button disabling confirm delivery.
    7. Batch actions in one `act` call and prefer `read_ui_after: true` over `observe_after: true` for fast confirmation.
    """

    private let lock = NSLock()
    private let strictBackground: Bool = ProcessInfo.processInfo.environment["MAC_USE_STRICT_BACKGROUND"] == "1"
    private let peekFallback: Bool = ProcessInfo.processInfo.environment["MAC_USE_PEEK_FALLBACK"] != "0"
    private var lastMapping: CaptureMapping?
    private var lastAppName: String?
    private var lastPID: pid_t?
    private var lastWindowID: CGWindowID?
    private var elementCache: [Int: CachedElement] = [:]

    public init() {}

    public var tools: [MCPToolDefinition] {
        [
            MCPToolDefinition(
                name: "list_windows",
                description: "List macOS apps and windows across Spaces with window_id, title, bounds, and frontmost/on-screen status (<20ms, no screenshot).",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "app": .object([
                            "type": .string("string"),
                            "description": .string("Optional app name/title filter (supports fuzzy match)."),
                        ]),
                    ]),
                ])
            ),
            MCPToolDefinition(
                name: "read_ui",
                description: "Fast: read Accessibility UI elements of an app (works in background / other Spaces, no screenshot, <150ms). Populates #N element_ids for `act`.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "app": .object([
                            "type": .string("string"),
                            "description": .string("Target app name (e.g. 'Google Chrome', 'Slack'). Supports fuzzy match; defaults to frontmost app."),
                        ]),
                        "window_id": .object([
                            "type": .string("integer"),
                            "description": .string("Optional specific window_id from list_windows (important for multi-window / multi-monitor apps like Chrome)."),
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
                description: "Capture a JPEG screenshot of a specific app/window (works in background and across Spaces) or the full display, with compact #N Accessibility elements and optional Set-of-Mark badges, pixel grid, or zoom crop.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "app": .object([
                            "type": .string("string"),
                            "description": .string("Capture this app's main window independently (works behind T3 Code / other Spaces). Omit for full display."),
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
                description: "Run one or more macOS UI actions in order: click, double_click, right_click, move, drag, scroll, type, hotkey, focus_app, open_url, wait, wait_for. Defaults to background=true (AX / PID events without stealing focus, showing the virtual cursor). Supports `target` text (+ optional `role`) directly on click/type/wait_for to resolve elements in one turn without calling read_ui first!",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "actions": .object([
                            "type": .string("array"),
                            "description": .string("Ordered list of action objects, e.g. [{\"action\":\"type\",\"target\":\"Enviar mensagem\",\"role\":\"text_area\",\"text\":\"oi\"}, {\"action\":\"wait_for\",\"target\":\"Enviar agora?\"}, {\"action\":\"click\",\"target\":\"Enviar agora?\"}]"),
                            "items": .object([
                                "type": .string("object"),
                                "properties": .object([
                                    "action": .object([
                                        "type": .string("string"),
                                        "enum": .array([
                                            .string("click"), .string("double_click"), .string("right_click"),
                                            .string("move"), .string("drag"), .string("scroll"),
                                            .string("type"), .string("hotkey"), .string("focus_app"),
                                            .string("open_url"), .string("wait"), .string("wait_for"),
                                        ]),
                                    ]),
                                    "element_id": .object([
                                        "type": .string("integer"),
                                        "description": .string("Element #N from read_ui/observe. Supported on click, double_click, right_click, move, scroll, AND type."),
                                    ]),
                                    "target": .object([
                                        "type": .string("string"),
                                        "description": .string("Resolve UI element directly by label/title/placeholder text (case-insensitive) without calling read_ui first. Supported on click, type, move, scroll, wait_for."),
                                    ]),
                                    "role": .object([
                                        "type": .string("string"),
                                        "description": .string("Optional role filter when using `target` (e.g. 'button', 'text_area', 'text_field', 'tab', 'link')."),
                                    ]),
                                    "timeout_ms": .object([
                                        "type": .string("integer"),
                                        "description": .string("Timeout in ms for `wait_for` (default 2500, max 15000)."),
                                    ]),
                                    "enabled_only": .object([
                                        "type": .string("boolean"),
                                        "description": .string("For `wait_for`, require the matched element to be enabled (default true)."),
                                    ]),
                                    "method": .object([
                                        "type": .string("string"),
                                        "enum": .array([.string("auto"), .string("ax"), .string("pid"), .string("peek")]),
                                        "description": .string("Optional click method: auto (AX press -> peek-click with instant mouse/focus restore when on-screen -> pid), ax, pid, or peek."),
                                    ]),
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
                        "background": .object([
                            "type": .string("boolean"),
                            "description": .string("Keep target app in background without stealing focus or real cursor (default true). Set false for foreground CGEvent input."),
                        ]),
                        "app": .object([
                            "type": .string("string"),
                            "description": .string("Optional target app for background PID events / post-action reads (defaults to last observed/read app)."),
                        ]),
                        "window_id": .object([
                            "type": .string("integer"),
                            "description": .string("Optional window_id to keep locked across read_ui_after / observe_after on multi-window apps."),
                        ]),
                        "read_ui_after": .object([
                            "type": .string("boolean"),
                            "description": .string("Fast: return updated Accessibility elements after actions finish without taking a screenshot (default false)."),
                        ]),
                        "observe_after": .object([
                            "type": .string("boolean"),
                            "description": .string("Return an updated observe screenshot + elements after actions finish (default false)."),
                        ]),
                        "wait_ms": .object([
                            "type": .string("integer"),
                            "description": .string("Wait time in ms before read_ui_after/observe_after (default 200)."),
                        ]),
                        "observe_app": .object([
                            "type": .string("string"),
                            "description": .string("App to inspect in read_ui_after/observe_after (defaults to target/focused app)."),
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
        VirtualCursorOverlay.shared.pulse(label: filter.map { "Finding \($0)" } ?? "Listing windows")
        let wins = Windows.listVisible(appFilter: filter, includeOtherSpaces: true)
        let perms = Permissions.check()
        var lines: [String] = []
        lines.append("permissions: screen=\(perms.screenRecording ? "ok" : "missing") ax=\(perms.accessibility ? "ok" : "missing") | windows: \(wins.count)")
        for w in wins {
            let flags = [w.isFrontmost ? "FRONT" : nil, w.isOnScreen ? nil : "OTHER_SPACE"].compactMap { $0 }
            let flagStr = flags.isEmpty ? "" : " [\(flags.joined(separator: ","))]"
            let title = ElementFormat.cleanText(w.title, maxLen: 60) ?? "(untitled)"
            let r = "[\(Int(w.bounds.origin.x)),\(Int(w.bounds.origin.y)),\(Int(w.bounds.width)),\(Int(w.bounds.height))]"
            lines.append("wid=\(w.windowID) \(w.appName)\(flagStr) \(ElementFormat.quote(title)) \(r)")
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
        let requestedWID = args["window_id"]?.intValue.map { CGWindowID($0) }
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

        let effectiveWID: CGWindowID? = requestedWID ?? ((currentPID() == app.processIdentifier) ? currentWindowID() : nil)
        let (winBounds, resolvedWID) = resolveWindowBounds(pid: app.processIdentifier, appName: app.localizedName, windowID: effectiveWID)
        VirtualCursorOverlay.shared.pulse(
            label: "Reading \(app.localizedName ?? "UI")",
            at: CGPoint(x: winBounds.midX, y: winBounds.minY + min(90, winBounds.height * 0.25))
        )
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
            pid: app.processIdentifier,
            windowID: resolvedWID,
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
        VirtualCursorOverlay.shared.pulse(label: "Observing \(appName ?? "screen")")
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

        let captured: CapturedScreen
        do {
            captured = try await ScreenCapture.capture(
                appName: appName,
                windowID: windowID,
                maxEdge: maxEdge
            )
        } catch ScreenCaptureError.inactiveSpaceWindow(let winApp, let wid, let pid, let bounds) {
            // macOS suspends window pixel buffers for inactive full-screen Spaces,
            // but Accessibility (AXMainWindow/AXFocusedWindow) remains live.
            if includeElements, let pid, AXIsProcessTrusted() {
                let mapping = CaptureMapping(
                    originX: Double(bounds.origin.x),
                    originY: Double(bounds.origin.y),
                    widthPt: Double(bounds.width),
                    heightPt: Double(bounds.height),
                    imageW: max(1, Int(bounds.width.rounded())),
                    imageH: max(1, Int(bounds.height.rounded()))
                )
                let rawEntries = Accessibility.collect(pid: pid, mapping: mapping)
                let indexed = ElementFormat.select(
                    rawEntries.map(\.raw),
                    imageW: mapping.imageW,
                    imageH: mapping.imageH,
                    limit: maxElements,
                    filterText: filter
                )
                storeCache(
                    mapping: mapping,
                    appName: winApp,
                    pid: pid,
                    windowID: wid,
                    indexed: indexed,
                    rawEntries: rawEntries
                )
                let front = Windows.frontmostApp?.localizedName ?? "unknown"
                let note = "screenshot: unavailable (wid=\(wid) '\(winApp)' is in an inactive full-screen Space; macOS suspends pixel capture there) | frontmost: \(front) | elements: \(indexed.count)"
                let elLines = ElementFormat.formatLines(indexed)
                return .text(elLines.isEmpty ? "\(note)\n(no matching elements)" : "\(note)\n\(elLines)")
            }
            throw ScreenCaptureError.inactiveSpaceWindow(appName: winApp, windowID: wid, pid: pid, bounds: bounds)
        }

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
                pid: pid,
                windowID: captured.windowID,
                indexed: indexed,
                rawEntries: rawEntries
            )
        } else {
            storeCache(
                mapping: captured.mapping,
                appName: captured.appName,
                pid: captured.pid,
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
        let requestedBackground = args["background"]?.boolValue ?? true
        if strictBackground && !requestedBackground {
            throw NSError(
                domain: "MacUse",
                code: 30,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "Strict background mode is enabled (MAC_USE_STRICT_BACKGROUND=1): background=false is blocked so the user's real cursor and window focus are never disturbed. Report this limitation to the user instead of taking over foreground input.",
                ]
            )
        }
        let background = strictBackground ? true : requestedBackground
        var activeAppName: String? = args["app"]?.stringValue ?? currentAppName()
        var activePID: pid_t? = (args["app"]?.stringValue.flatMap { Windows.findRunningApp(named: $0)?.processIdentifier }) ?? currentPID()
        var activeWID: CGWindowID? = args["window_id"]?.intValue.map { CGWindowID($0) } ?? currentWindowID()

        var logLines: [String] = []

        for step in steps {
            switch step {
            case .focusApp(let name):
                if strictBackground {
                    throw NSError(
                        domain: "MacUse",
                        code: 31,
                        userInfo: [
                            NSLocalizedDescriptionKey:
                                "Strict background mode is enabled (MAC_USE_STRICT_BACKGROUND=1): focus_app is blocked so your active window is never stolen.",
                        ]
                    )
                }
                VirtualCursorOverlay.shared.pulse(label: "Focus \(name)")
                let resolved = try await Windows.focusOrLaunch(appName: name)
                activeAppName = resolved
                activePID = Windows.findRunningApp(named: resolved)?.processIdentifier
                activeWID = nil
                logLines.append("focus_app \(ElementFormat.quote(resolved)) -> ok")

            case .openURL(let url):
                VirtualCursorOverlay.shared.pulse(label: "Open URL")
                try Windows.openURL(url)
                logLines.append("open_url \(ElementFormat.quote(url)) -> ok")

            case .wait(let ms):
                if ms > 0 {
                    try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000)
                }
                logLines.append("wait \(ms)ms -> ok")

            case .waitFor(let target, let role, let timeoutMS, let enabledOnly):
                let matched = try await waitForElement(
                    appName: activeAppName,
                    pid: activePID,
                    target: target,
                    role: role,
                    timeoutMS: timeoutMS,
                    enabledOnly: enabledOnly
                )
                activePID = matched.pid
                if let app = matched.appName { activeAppName = app }
                logLines.append("wait_for \(ElementFormat.quote(target)) -> found #\(matched.indexed.id) \(matched.indexed.shortRole)")

            case .hotkey(let combo, let raw):
                VirtualCursorOverlay.shared.pulse(label: "Key \(raw)")
                let beforeFrontPID = Windows.frontmostApp?.processIdentifier
                if background, let pid = activePID, beforeFrontPID != pid {
                    try InputExecutor.postHotkeyToPID(pid, combo: combo)
                    try? await Task.sleep(nanoseconds: 60_000_000)
                    let afterFrontPID = Windows.frontmostApp?.processIdentifier
                    let focusNote = (afterFrontPID == pid && beforeFrontPID != pid)
                        ? " (warning: target app self-activated)"
                        : ""
                    logLines.append("hotkey \(raw) -> ok via pid-event\(focusNote)")
                } else {
                    try InputExecutor.postHotkey(combo)
                    logLines.append("hotkey \(raw) -> ok via cgevent")
                }

            case .type(let text, let elementID, let target, let role, let submit):
                let label = "Typing \(text.prefix(18))"
                if elementID != nil || target != nil {
                    let cached = try resolveTargetElement(
                        elementID: elementID,
                        target: target,
                        role: role,
                        appName: activeAppName,
                        pid: activePID,
                        enabledOnly: false
                    )
                    let eid = cached.indexed.id
                    activePID = cached.pid
                    if let app = cached.appName { activeAppName = app }
                    let pt = CGPoint(x: cached.indexed.globalCenterX, y: cached.indexed.globalCenterY)
                    VirtualCursorOverlay.shared.move(to: pt, label: label, clickRipple: true)

                    let before = Accessibility.readTextValue(cached.handle)

                    let useBackgroundInput = strictBackground || (background && Windows.frontmostApp?.processIdentifier != cached.pid)
                    if useBackgroundInput {
                        var enteredVia: String? = nil
                        var fieldChangedAtAll = false

                        // 1) Try direct AX value write first (zero focus stealing) and verify readback.
                        if !text.contains("\n"), Accessibility.trySetTextValue(cached.handle, text: text) {
                            let check = await waitForTextEntry(cached.handle, expected: text, before: before, timeoutMS: 220)
                            if check.verified {
                                enteredVia = "ax-value"
                            } else if check.changed {
                                fieldChangedAtAll = true
                            }
                        }

                        // 2) Only try PID keyboard events if AX write did NOT mutate the field at all
                        //    (prevents double-typing when an app applies events with a delay).
                        if enteredVia == nil && !fieldChangedAtAll {
                            _ = Accessibility.focus(cached.handle)
                            try InputExecutor.postUnicodeTextToPID(cached.pid, text: text)
                            let check = await waitForTextEntry(cached.handle, expected: text, before: before, timeoutMS: 450)
                            if check.verified {
                                enteredVia = "pid-event"
                            } else if check.changed {
                                fieldChangedAtAll = true
                            }
                        }

                        // 3) If both AX and PID left the field untouched (common for Chrome web inputs)
                        //    and the window is visible on screen, do a fast peek-type that immediately
                        //    restores the physical mouse cursor and previous frontmost app.
                        if enteredVia == nil && !fieldChangedAtAll && !strictBackground && peekFallback,
                           isWindowOnScreen(pid: cached.pid, windowID: activeWID) {
                            let targetApp = NSRunningApplication(processIdentifier: cached.pid)
                            try await InputExecutor.peekType(at: pt, targetApp: targetApp, text: text, submit: false)
                            let check = await waitForTextEntry(cached.handle, expected: text, before: before, timeoutMS: 450)
                            if check.verified {
                                enteredVia = "peek-type"
                            } else if check.changed {
                                fieldChangedAtAll = true
                            }
                        }

                        guard let via = enteredVia else {
                            let detail = fieldChangedAtAll
                                ? "field changed partially/unexpectedly"
                                : "field value remained unchanged"
                            throw NSError(
                                domain: "MacUse",
                                code: 20,
                                userInfo: [
                                    NSLocalizedDescriptionKey:
                                        "Background type into #\(eid) could not be verified (\(detail)). Submit was NOT sent. Do NOT blindly retry (events may arrive late or the app may ignore background keyboard input while in another Space); check the field with read_ui or use background=false.",
                                ]
                            )
                        }

                        if submit {
                            try? await Task.sleep(nanoseconds: 60_000_000)
                            if via == "peek-type" {
                                let targetApp = NSRunningApplication(processIdentifier: cached.pid)
                                try await InputExecutor.peekType(at: nil, targetApp: targetApp, text: "", submit: true)
                            } else {
                                try InputExecutor.postHotkeyToPID(cached.pid, combo: KeyCombo(keyCode: 0x24))
                            }
                            let cleared = await waitForFieldCleared(cached.handle, sentText: text, timeoutMS: 300)
                            if cleared {
                                logLines.append("type #\(eid) (\(text.count) chars + return) -> ok via \(via) (verified, submitted)")
                            } else {
                                logLines.append("type #\(eid) (\(text.count) chars) -> ok via \(via) (verified), submit via return NOT confirmed (text still in field; click the Send button via element_id instead)")
                            }
                        } else {
                            logLines.append("type #\(eid) (\(text.count) chars) -> ok via \(via) (verified)")
                        }
                        continue
                    }

                    // Foreground path
                    if let app = cached.appName, Windows.frontmostApp?.processIdentifier != cached.pid {
                        _ = try? await Windows.focusOrLaunch(appName: app)
                    }
                    _ = Accessibility.focus(cached.handle)
                    try InputExecutor.postMouseClick(at: pt, button: .left, count: 1)
                    try? await Task.sleep(nanoseconds: 70_000_000)
                    try InputExecutor.postUnicodeText(text)
                    let check = await waitForTextEntry(cached.handle, expected: text, before: before, timeoutMS: 450)
                    guard check.verified else {
                        throw NSError(
                            domain: "MacUse",
                            code: 21,
                            userInfo: [
                                NSLocalizedDescriptionKey:
                                    "Type into #\(eid) could not be verified in the field; submit was NOT sent. Inspect with read_ui before retrying.",
                            ]
                        )
                    }
                    if submit {
                        try? await Task.sleep(nanoseconds: 50_000_000)
                        try InputExecutor.postHotkey(KeyCombo(keyCode: 0x24))
                        let cleared = await waitForFieldCleared(cached.handle, sentText: text, timeoutMS: 300)
                        if cleared {
                            logLines.append("type #\(eid) (\(text.count) chars + return) -> ok via cgevent (verified, submitted)")
                        } else {
                            logLines.append("type #\(eid) (\(text.count) chars) -> ok via cgevent (verified), submit via return NOT confirmed (text still in field; click the Send button via element_id instead)")
                        }
                    } else {
                        logLines.append("type #\(eid) (\(text.count) chars) -> ok via cgevent (verified)")
                    }
                } else {
                    VirtualCursorOverlay.shared.pulse(label: label)
                    if background, let pid = activePID, Windows.frontmostApp?.processIdentifier != pid {
                        let focused = Accessibility.focusedElement(pid: pid)
                        let before = focused.flatMap { Accessibility.readTextValue($0) }
                        try InputExecutor.postUnicodeTextToPID(pid, text: text)
                        if let focused {
                            let check = await waitForTextEntry(focused, expected: text, before: before, timeoutMS: 450)
                            guard check.verified else {
                                throw NSError(
                                    domain: "MacUse",
                                    code: 22,
                                    userInfo: [
                                        NSLocalizedDescriptionKey:
                                            "Background type without element_id could not be verified (focused field did not receive text). Submit was NOT sent. Pass element_id or use background=false.",
                                    ]
                                )
                            }
                            if submit {
                                try? await Task.sleep(nanoseconds: 60_000_000)
                                try InputExecutor.postHotkeyToPID(pid, combo: KeyCombo(keyCode: 0x24))
                            }
                            logLines.append("type \(text.count) chars\(submit ? " + return" : "") -> ok via pid-event (verified)")
                        } else {
                            throw NSError(
                                domain: "MacUse",
                                code: 23,
                                userInfo: [
                                    NSLocalizedDescriptionKey:
                                        "Background type without element_id could not be verified because no focused AX field was readable in the target app; submit was NOT sent. Pass element_id or use background=false.",
                                ]
                            )
                        }
                    } else {
                        let focused = Accessibility.focusedElement(pid: Windows.frontmostApp?.processIdentifier)
                        let before = focused.flatMap { Accessibility.readTextValue($0) }
                        try InputExecutor.postUnicodeText(text)
                        var verifiedNote = ""
                        if let focused {
                            let check = await waitForTextEntry(focused, expected: text, before: before, timeoutMS: 400)
                            if check.verified {
                                verifiedNote = " (verified)"
                            } else if submit {
                                throw NSError(
                                    domain: "MacUse",
                                    code: 24,
                                    userInfo: [
                                        NSLocalizedDescriptionKey:
                                            "Typed text could not be verified in the focused field; submit was NOT sent. Inspect with read_ui before retrying.",
                                    ]
                                )
                            } else {
                                verifiedNote = " (unverified)"
                            }
                        }
                        if submit {
                            try? await Task.sleep(nanoseconds: 50_000_000)
                            try InputExecutor.postHotkey(KeyCombo(keyCode: 0x24))
                        }
                        logLines.append("type \(text.count) chars\(submit ? " + return" : "") -> ok via cgevent\(verifiedNote)")
                    }
                }

            case .click(let elementID, let target, let role, let x, let y, let button, let count, let method):
                if elementID != nil || target != nil {
                    let cached = try resolveTargetElement(
                        elementID: elementID,
                        target: target,
                        role: role,
                        appName: activeAppName,
                        pid: activePID,
                        enabledOnly: false
                    )
                    let eid = cached.indexed.id
                    activePID = cached.pid
                    if let app = cached.appName { activeAppName = app }
                    let pt = CGPoint(x: cached.indexed.globalCenterX, y: cached.indexed.globalCenterY)
                    let targetName = cached.indexed.name ?? cached.indexed.shortRole
                    VirtualCursorOverlay.shared.move(to: pt, label: "Click \(targetName)", clickRipple: true)

                    let isBackgroundTarget = strictBackground || (background && Windows.frontmostApp?.processIdentifier != cached.pid)

                    // Explicit PID click requested in background (useful for Electron/web tabs that ignore AXPress).
                    if method == .pid && isBackgroundTarget {
                        try InputExecutor.postMouseClickToPID(cached.pid, at: pt, button: button, count: count)
                        logLines.append("click #\(eid) (\(targetName)) -> ok via pid-event")
                        continue
                    }

                    // Explicit peek-click requested: fast click + immediate mouse/focus restore.
                    if method == .peek && !strictBackground {
                        let targetApp = NSRunningApplication(processIdentifier: cached.pid)
                        let exposed = isPointExposedForPID(cached.pid, point: pt)
                        try await InputExecutor.peekClick(at: pt, targetApp: targetApp, needsFocus: !exposed, button: button, count: count)
                        logLines.append("click #\(eid) (\(targetName)) -> ok via peek-click (restored)")
                        continue
                    }

                    // Fast path: direct AX press/select works instantaneously in background without moving real mouse.
                    if method != .pid && method != .peek && button == .left && count == 1 {
                        let wasSelected = Accessibility.isSelected(cached.handle)
                        if let via = Accessibility.press(cached.handle, subrole: cached.indexed.subrole) {
                            // If a tab/radio/checkbox was unselected before AXPress and stayed unselected in background,
                            // follow up once with a PID mouse click for Electron/Chromium React click handlers.
                            if method == .auto && isBackgroundTarget && wasSelected == false {
                                try? await Task.sleep(nanoseconds: 90_000_000)
                                if Accessibility.isSelected(cached.handle) == false {
                                    try InputExecutor.postMouseClickToPID(cached.pid, at: pt, button: .left, count: 1)
                                    logLines.append("click #\(eid) (\(targetName)) -> ok via \(via)+pid-click (selection unchanged after ax)")
                                    continue
                                }
                            }
                            logLines.append("click #\(eid) (\(targetName)) -> ok via \(via)")
                            continue
                        }
                    }

                    // Smart fallback when AXPress is unavailable (e.g. Chrome web DOM buttons):
                    // if the window is visible on screen and peekFallback is enabled, perform a ~60ms
                    // peek-click and immediately restore the physical mouse cursor and previous app.
                    if isBackgroundTarget && !strictBackground && peekFallback && method != .ax,
                       isWindowOnScreen(pid: cached.pid, windowID: activeWID) {
                        let targetApp = NSRunningApplication(processIdentifier: cached.pid)
                        let exposed = isPointExposedForPID(cached.pid, point: pt)
                        try await InputExecutor.peekClick(at: pt, targetApp: targetApp, needsFocus: !exposed, button: button, count: count)
                        logLines.append("click #\(eid) (\(targetName)) -> ok via peek-click (restored)")
                        continue
                    }

                    if isBackgroundTarget {
                        try InputExecutor.postMouseClickToPID(cached.pid, at: pt, button: button, count: count)
                        logLines.append("click #\(eid) (\(targetName)) -> ok via pid-event")
                        continue
                    }

                    if let app = cached.appName, Windows.frontmostApp?.processIdentifier != cached.pid {
                        _ = try? await Windows.focusOrLaunch(appName: app)
                    }
                    try InputExecutor.postMouseClick(at: pt, button: button, count: count)
                    logLines.append("click #\(eid) @\(Int(pt.x)),\(Int(pt.y)) -> ok via cgevent")
                } else if let x, let y {
                    let pt = try toGlobalPoint(imageX: x, imageY: y)
                    VirtualCursorOverlay.shared.move(to: pt, label: "Click \(Int(x)),\(Int(y))", clickRipple: true)

                    if (strictBackground || (background && Windows.frontmostApp?.processIdentifier != activePID)),
                       let pid = activePID ?? Windows.frontmostApp?.processIdentifier {
                        if method != .pid && method != .peek && button == .left && count == 1,
                           let via = Accessibility.pressAtPosition(pid: pid, globalX: Double(pt.x), globalY: Double(pt.y)) {
                            logLines.append("click \(Int(x)),\(Int(y)) -> ok via \(via):hit")
                            continue
                        }
                        if !strictBackground && (method == .peek || (peekFallback && method != .pid && method != .ax)),
                           isWindowOnScreen(pid: pid, windowID: activeWID) {
                            let targetApp = NSRunningApplication(processIdentifier: pid)
                            let exposed = isPointExposedForPID(pid, point: pt)
                            try await InputExecutor.peekClick(at: pt, targetApp: targetApp, needsFocus: !exposed, button: button, count: count)
                            logLines.append("click \(Int(x)),\(Int(y)) -> ok via peek-click (restored)")
                            continue
                        }
                        try InputExecutor.postMouseClickToPID(pid, at: pt, button: button, count: count)
                        logLines.append("click \(Int(x)),\(Int(y)) -> ok via pid-event")
                        continue
                    }

                    try InputExecutor.postMouseClick(at: pt, button: button, count: count)
                    logLines.append("click \(Int(x)),\(Int(y)) -> ok via cgevent")
                }

            case .move(let elementID, let target, let role, let x, let y):
                let pt: CGPoint
                if elementID != nil || target != nil {
                    let cached = try resolveTargetElement(
                        elementID: elementID,
                        target: target,
                        role: role,
                        appName: activeAppName,
                        pid: activePID,
                        enabledOnly: false
                    )
                    pt = CGPoint(x: cached.indexed.globalCenterX, y: cached.indexed.globalCenterY)
                } else if let x, let y {
                    pt = try toGlobalPoint(imageX: x, imageY: y)
                } else {
                    continue
                }
                VirtualCursorOverlay.shared.move(to: pt, label: "Move", clickRipple: false)
                if !background {
                    try InputExecutor.postMouseMove(to: pt)
                }
                logLines.append("move -> ok")

            case .drag(let x1, let y1, let x2, let y2):
                if strictBackground {
                    throw NSError(
                        domain: "MacUse",
                        code: 32,
                        userInfo: [NSLocalizedDescriptionKey: "Strict background mode blocks drag because it requires moving the physical mouse."]
                    )
                }
                let p1 = try toGlobalPoint(imageX: x1, imageY: y1)
                let p2 = try toGlobalPoint(imageX: x2, imageY: y2)
                VirtualCursorOverlay.shared.move(to: p1, label: "Drag", clickRipple: true)
                try InputExecutor.postDrag(from: p1, to: p2)
                VirtualCursorOverlay.shared.move(to: p2, label: "Drop", clickRipple: false)
                logLines.append("drag -> ok")

            case .scroll(let elementID, let target, let role, let x, let y, let dx, let dy):
                var pt: CGPoint? = nil
                if elementID != nil || target != nil {
                    let cached = try resolveTargetElement(
                        elementID: elementID,
                        target: target,
                        role: role,
                        appName: activeAppName,
                        pid: activePID,
                        enabledOnly: false
                    )
                    activePID = cached.pid
                    pt = CGPoint(x: cached.indexed.globalCenterX, y: cached.indexed.globalCenterY)
                } else if let x, let y {
                    pt = try toGlobalPoint(imageX: x, imageY: y)
                }
                if let pt {
                    VirtualCursorOverlay.shared.move(to: pt, label: "Scroll", clickRipple: false)
                } else {
                    VirtualCursorOverlay.shared.pulse(label: "Scroll")
                }
                if (strictBackground || (background && Windows.frontmostApp?.processIdentifier != activePID)),
                   let pid = activePID ?? Windows.frontmostApp?.processIdentifier {
                    try InputExecutor.postScrollToPID(pid, at: pt, dx: dx, dy: dy)
                    logLines.append("scroll (\(dx),\(dy)) -> ok via pid-event")
                } else {
                    try InputExecutor.postScroll(at: pt, dx: dx, dy: dy)
                    logLines.append("scroll (\(dx),\(dy)) -> ok via cgevent")
                }
            }
        }

        let summary = logLines.joined(separator: "\n")
        let waitMS = max(50, min(args["wait_ms"]?.intValue ?? 200, 3000))
        let snapshotApp: String? = args["observe_app"]?.stringValue ?? activeAppName

        if args["observe_after"]?.boolValue == true {
            try? await Task.sleep(nanoseconds: UInt64(waitMS) * 1_000_000)
            var obsArgs: [String: JSONValue] = [
                "include_elements": .bool(true),
                "annotate": .bool(args["annotate"]?.boolValue ?? true),
            ]
            if let snapshotApp {
                obsArgs["app"] = .string(snapshotApp)
            }
            if let activeWID {
                obsArgs["window_id"] = .int(Int(activeWID))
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

        if args["read_ui_after"]?.boolValue == true {
            try? await Task.sleep(nanoseconds: UInt64(waitMS) * 1_000_000)
            var uiArgs: [String: JSONValue] = [:]
            if let snapshotApp {
                uiArgs["app"] = .string(snapshotApp)
            }
            if let activeWID {
                uiArgs["window_id"] = .int(Int(activeWID))
            }
            let ui = try handleReadUI(uiArgs)
            if case .text(let uiText) = ui.content.first {
                return .text("actions:\n\(summary)\n---\n\(uiText)", isError: ui.isError)
            }
        }

        return .text(summary)
    }

    private func storeCache(
        mapping: CaptureMapping,
        appName: String?,
        pid: pid_t?,
        windowID: CGWindowID?,
        indexed: [IndexedUIElement],
        rawEntries: [AXHandleEntry]
    ) {
        lock.lock()
        defer { lock.unlock() }
        self.lastMapping = mapping
        self.lastAppName = appName
        self.lastPID = pid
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

    private func currentPID() -> pid_t? {
        lock.lock()
        defer { lock.unlock() }
        return lastPID
    }

    private func currentWindowID() -> CGWindowID? {
        lock.lock()
        defer { lock.unlock() }
        return lastWindowID
    }

    private func resolveWindowBounds(pid: pid_t, appName: String?, windowID: CGWindowID?) -> (CGRect, CGWindowID?) {
        let visible = Windows.listVisible(appFilter: appName, includeOtherSpaces: true)
            .filter { $0.pid == pid }
        if let wid = windowID, let exact = visible.first(where: { $0.windowID == wid }) {
            return (exact.bounds, exact.windowID)
        }
        if let first = visible.first {
            return (first.bounds, first.windowID)
        }
        if let axBounds = Accessibility.primaryWindowBounds(pid: pid) {
            return (axBounds, windowID)
        }
        return (CGDisplayBounds(CGMainDisplayID()), windowID)
    }

    private func isWindowOnScreen(pid: pid_t, windowID: CGWindowID?) -> Bool {
        let onScreen = Windows.listVisible(appFilter: nil, includeOtherSpaces: false)
            .filter { $0.pid == pid }
        if let wid = windowID {
            return onScreen.contains(where: { $0.windowID == wid })
        }
        return !onScreen.isEmpty
    }

    /// True when the topmost visible normal window covering `point` already belongs to `pid`,
    /// meaning a peek-click can land without even changing app focus/window ordering.
    private func isPointExposedForPID(_ pid: pid_t, point: CGPoint) -> Bool {
        let onScreen = Windows.listVisible(appFilter: nil, includeOtherSpaces: false)
        for w in onScreen {
            if w.bounds.contains(point) {
                return w.pid == pid
            }
        }
        return false
    }

    private func waitForTextEntry(
        _ element: AXUIElement,
        expected: String,
        before: String?,
        timeoutMS: Int
    ) async -> (verified: Bool, changed: Bool) {
        let deadline = Date().addingTimeInterval(Double(timeoutMS) / 1000.0)
        var changed = false
        while true {
            try? await Task.sleep(nanoseconds: 60_000_000)
            let after = Accessibility.readTextValue(element)
            if after != before { changed = true }
            if ElementFormat.textWasEntered(expected: expected, before: before, after: after) {
                return (true, true)
            }
            if Date() >= deadline {
                return (false, changed)
            }
        }
    }

    private func waitForFieldCleared(
        _ element: AXUIElement,
        sentText: String,
        timeoutMS: Int
    ) async -> Bool {
        let needle = sentText.trimmingCharacters(in: .whitespacesAndNewlines)
        if needle.isEmpty { return true }
        let deadline = Date().addingTimeInterval(Double(timeoutMS) / 1000.0)
        while true {
            try? await Task.sleep(nanoseconds: 60_000_000)
            let after = (Accessibility.readTextValue(element) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if after.isEmpty || !after.contains(needle) {
                return true
            }
            if Date() >= deadline {
                return false
            }
        }
    }

    private func refreshAXCache(appName: String?, pid: pid_t?) throws -> [CachedElement] {
        guard AXIsProcessTrusted() else {
            throw NSError(domain: "MacUse", code: 1, userInfo: [NSLocalizedDescriptionKey: "Accessibility permission is required."])
        }
        let running: NSRunningApplication?
        if let appName, !appName.trimmingCharacters(in: .whitespaces).isEmpty {
            running = Windows.findRunningApp(named: appName)
        } else if let pid {
            running = NSRunningApplication(processIdentifier: pid)
        } else {
            running = Windows.frontmostApp
        }
        guard let app = running else {
            throw NSError(domain: "MacUse", code: 2, userInfo: [NSLocalizedDescriptionKey: "Target app not running: \(appName ?? "frontmost")"])
        }
        let effectiveWID = (currentPID() == app.processIdentifier) ? currentWindowID() : nil
        let (winBounds, resolvedWID) = resolveWindowBounds(pid: app.processIdentifier, appName: app.localizedName, windowID: effectiveWID)
        let mapping = CaptureMapping(
            originX: Double(winBounds.origin.x),
            originY: Double(winBounds.origin.y),
            widthPt: Double(winBounds.width),
            heightPt: Double(winBounds.height),
            imageW: max(1, Int(winBounds.width.rounded())),
            imageH: max(1, Int(winBounds.height.rounded()))
        )
        let rawEntries = Accessibility.collect(pid: app.processIdentifier, mapping: mapping)
        let indexed = ElementFormat.select(rawEntries.map(\.raw), imageW: mapping.imageW, imageH: mapping.imageH, limit: 250)
        storeCache(mapping: mapping, appName: app.localizedName, pid: app.processIdentifier, windowID: resolvedWID, indexed: indexed, rawEntries: rawEntries)
        lock.lock()
        let values = Array(elementCache.values).sorted { $0.indexed.id < $1.indexed.id }
        lock.unlock()
        return values
    }

    private func resolveTargetElement(
        elementID: Int?,
        target: String?,
        role: String?,
        appName: String?,
        pid: pid_t?,
        enabledOnly: Bool
    ) throws -> CachedElement {
        if let eid = elementID {
            return try lookupElement(eid)
        }
        guard let target else {
            throw NSError(domain: "MacUse", code: 11, userInfo: [NSLocalizedDescriptionKey: "Missing element_id or target"])
        }
        // Check current cache first if it already belongs to the requested app/PID.
        lock.lock()
        let cachedValues = Array(elementCache.values).sorted { $0.indexed.id < $1.indexed.id }
        let cachePID = lastPID
        lock.unlock()

        let requestedPID = pid ?? appName.flatMap { Windows.findRunningApp(named: $0)?.processIdentifier }
        if !cachedValues.isEmpty && (requestedPID == nil || requestedPID == cachePID) {
            if let hit = ElementFormat.findMatch(in: cachedValues.map(\.indexed), target: target, role: role, enabledOnly: enabledOnly),
               let cached = cachedValues.first(where: { $0.indexed.id == hit.id }) {
                return cached
            }
        }
        // Refresh live AX tree and resolve.
        let fresh = try refreshAXCache(appName: appName, pid: requestedPID)
        if let hit = ElementFormat.findMatch(in: fresh.map(\.indexed), target: target, role: role, enabledOnly: enabledOnly),
           let cached = fresh.first(where: { $0.indexed.id == hit.id }) {
            return cached
        }
        let roleHint = role.map { " (role: \($0))" } ?? ""
        throw NSError(
            domain: "MacUse",
            code: 13,
            userInfo: [
                NSLocalizedDescriptionKey:
                    "No UI element matching target \(ElementFormat.quote(target))\(roleHint) found in \(appName ?? "frontmost app"). Call read_ui(app=...) to inspect available labels.",
            ]
        )
    }

    private func waitForElement(
        appName: String?,
        pid: pid_t?,
        target: String,
        role: String?,
        timeoutMS: Int,
        enabledOnly: Bool
    ) async throws -> CachedElement {
        let deadline = Date().addingTimeInterval(Double(timeoutMS) / 1000.0)
        while true {
            let fresh = try refreshAXCache(appName: appName, pid: pid)
            if let hit = ElementFormat.findMatch(in: fresh.map(\.indexed), target: target, role: role, enabledOnly: enabledOnly),
               let cached = fresh.first(where: { $0.indexed.id == hit.id }) {
                return cached
            }
            if Date() >= deadline {
                let roleHint = role.map { " (role: \($0))" } ?? ""
                throw NSError(
                    domain: "MacUse",
                    code: 14,
                    userInfo: [
                        NSLocalizedDescriptionKey:
                            "Timed out after \(timeoutMS)ms waiting for \(ElementFormat.quote(target))\(roleHint)\(enabledOnly ? " (enabled)" : "").",
                    ]
                )
            }
            try? await Task.sleep(nanoseconds: 120_000_000)
        }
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
        guard imageX >= 0, imageX <= Double(mapping.imageW), imageY >= 0, imageY <= Double(mapping.imageH) else {
            throw NSError(
                domain: "MacUse",
                code: 15,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "Coordinates (\(Int(imageX)), \(Int(imageY))) are outside the captured image bounds 0..\(mapping.imageW) x 0..\(mapping.imageH). Pass image pixel coordinates (or element_id / target), not global screen coordinates.",
                ]
            )
        }
        let g = mapping.toGlobal(imageX: imageX, imageY: imageY)
        return CGPoint(x: g.x, y: g.y)
    }
}
