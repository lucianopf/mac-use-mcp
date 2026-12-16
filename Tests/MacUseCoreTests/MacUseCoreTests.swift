import Foundation
import Testing
@testable import MacUseCore

struct FakeRouter: MCPToolRouter {
    var tools: [MCPToolDefinition] {
        [
            MCPToolDefinition(
                name: "echo",
                description: "Echo input",
                inputSchema: .object(["type": .string("object")])
            ),
        ]
    }

    func callTool(name: String, arguments: [String: JSONValue]) async -> MCPToolResult {
        if name == "echo" {
            return .text(arguments["msg"]?.stringValue ?? "")
        }
        return .text("unknown", isError: true)
    }
}

@Test func keyMapParsesCombos() throws {
    let combo = try KeyMap.parse("cmd+shift+t")
    #expect(combo.keyCode == 0x11)
    #expect(combo.modifiers == [.command, .shift])

    let ret = try KeyMap.parse("enter")
    #expect(ret.keyCode == 0x24)
    #expect(ret.modifiers.isEmpty)

    #expect(throws: Error.self) {
        _ = try KeyMap.parse("cmd+notakey")
    }
}

@Test func captureMappingRoundTrips() {
    let m = CaptureMapping(originX: 100, originY: 50, widthPt: 1440, heightPt: 900, imageW: 1280, imageH: 800)
    let img = m.toImage(globalX: 820, globalY: 500)
    #expect(img.x == 640 && img.y == 400)
    let back = m.toGlobal(imageX: 640, imageY: 400)
    #expect(abs(back.x - 820) < 0.01 && abs(back.y - 500) < 0.01)
}

@Test func elementFormatPrioritizesAndCompactlyFormats() {
    let raw: [RawUIElement] = [
        RawUIElement(role: "AXStaticText", name: "Info", rect: RectInt(x: 10, y: 10, w: 40, h: 20), globalCenterX: 30, globalCenterY: 20),
        RawUIElement(role: "AXRadioButton", subrole: "AXTabButton", name: "WhatsApp", rect: RectInt(x: 100, y: 20, w: 90, h: 28), globalCenterX: 145, globalCenterY: 34),
        RawUIElement(role: "AXMenuItem", name: "Close Tab", layer: "menu", rect: RectInt(x: 120, y: 60, w: 100, h: 22), globalCenterX: 170, globalCenterY: 71),
        RawUIElement(role: "AXButton", name: "Offscreen", rect: RectInt(x: 2000, y: 20, w: 50, h: 20), globalCenterX: 2025, globalCenterY: 30),
    ]
    let selected = ElementFormat.select(raw, imageW: 1280, imageH: 800, limit: 10)
    #expect(selected.count == 3)
    #expect(selected[0].shortRole == "menu_item" && selected[0].name == "Close Tab")
    #expect(selected[1].shortRole == "tab" && selected[1].name == "WhatsApp")
    #expect(selected[2].shortRole == "text" && selected[2].name == "Info")

    let formatted = ElementFormat.formatLines(selected)
    #expect(formatted.contains(#"#2 tab "WhatsApp" @145,34"#))
}

@Test func actionSpecParsesCommonSteps() throws {
    let click = try ActionStep.parse(.object(["action": .string("click"), "element_id": .int(12)]))
    #expect(click == .click(elementID: 12, x: nil, y: nil, button: .left, count: 1, method: .auto))

    let pidClick = try ActionStep.parse(.object(["action": .string("click"), "element_id": .int(11), "method": .string("pid")]))
    #expect(pidClick == .click(elementID: 11, x: nil, y: nil, button: .left, count: 1, method: .pid))

    let type = try ActionStep.parse(.object(["action": .string("type"), "text": .string("olá"), "submit": .bool(true)]))
    #expect(type == .type(text: "olá", elementID: nil, submit: true))

    let focus = try ActionStep.parse(.object(["action": .string("focus_app"), "app": .string("Google Chrome")]))
    #expect(focus == .focusApp(name: "Google Chrome"))
}

@Test func mcpServerHandlesInitializeToolsListAndCall() async throws {
    let server = MCPServer(instructions: "test", router: FakeRouter())
    let dec = JSONDecoder()

    let initReq = #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05"}}"#.data(using: .utf8)!
    let initResp = try #require(await server.handleMessage(initReq))
    let initObj = try dec.decode(JSONValue.self, from: initResp)
    #expect(initObj["result"]?["serverInfo"]?["name"]?.stringValue == "mac-use-mcp")

    let notif = #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.data(using: .utf8)!
    #expect(await server.handleMessage(notif) == nil)

    let callReq = #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"echo","arguments":{"msg":"hello"}}}"#.data(using: .utf8)!
    let callResp = try #require(await server.handleMessage(callReq))
    let callObj = try dec.decode(JSONValue.self, from: callResp)
    #expect(callObj["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue == "hello")
}

@Test func textWasEnteredDetectsSuccessAndRejectsFalsePositives() {
    #expect(ElementFormat.textWasEntered(expected: "oi", before: "", after: "oi"))
    #expect(ElementFormat.textWasEntered(expected: "oi", before: nil, after: "oi\n"))
    #expect(!ElementFormat.textWasEntered(expected: "oi", before: "", after: ""))
    #expect(!ElementFormat.textWasEntered(expected: "oi", before: "", after: nil))
    #expect(!ElementFormat.textWasEntered(expected: "oi", before: "oi", after: "oi"))
    #expect(ElementFormat.textWasEntered(expected: "oi", before: "oi", after: "oioi"))
}
