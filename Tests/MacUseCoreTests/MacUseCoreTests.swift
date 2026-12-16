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
    #expect(click == .click(elementID: 12, target: nil, role: nil, x: nil, y: nil, button: .left, count: 1, method: .auto))

    let targetClick = try ActionStep.parse(.object(["action": .string("click"), "target": .string("Enviar agora?"), "role": .string("button"), "method": .string("pid")]))
    #expect(targetClick == .click(elementID: nil, target: "Enviar agora?", role: "button", x: nil, y: nil, button: .left, count: 1, method: .pid))

    let peekClick = try ActionStep.parse(.object(["action": .string("click"), "element_id": .int(5), "method": .string("peek")]))
    #expect(peekClick == .click(elementID: 5, target: nil, role: nil, x: nil, y: nil, button: .left, count: 1, method: .peek))

    let type = try ActionStep.parse(.object(["action": .string("type"), "target": .string("Enviar mensagem"), "role": .string("text_area"), "text": .string("olá"), "submit": .bool(true)]))
    #expect(type == .type(text: "olá", elementID: nil, target: "Enviar mensagem", role: "text_area", submit: true))

    let wf = try ActionStep.parse(.object(["action": .string("wait_for"), "target": .string("Enviar agora?"), "timeout_ms": .int(1500)]))
    #expect(wf == .waitFor(target: "Enviar agora?", role: nil, timeoutMS: 1500, enabledOnly: true))

    let focus = try ActionStep.parse(.object(["action": .string("focus_app"), "app": .string("Google Chrome")]))
    #expect(focus == .focusApp(name: "Google Chrome"))
}

@Test func findMatchRanksExactPrefixSubstringAndRole() {
    let raw: [RawUIElement] = [
        RawUIElement(role: "AXStaticText", name: "Enviar agora?", rect: RectInt(x: 10, y: 10, w: 60, h: 20), globalCenterX: 40, globalCenterY: 20),
        RawUIElement(role: "AXButton", name: "Enviar agora?", enabled: false, rect: RectInt(x: 80, y: 10, w: 60, h: 20), globalCenterX: 110, globalCenterY: 20),
        RawUIElement(role: "AXButton", name: "Enviar agora?", enabled: true, rect: RectInt(x: 150, y: 10, w: 60, h: 20), globalCenterX: 180, globalCenterY: 20),
        RawUIElement(role: "AXTextArea", name: "Enviar mensagem para Luciano", rect: RectInt(x: 10, y: 50, w: 200, h: 40), globalCenterX: 110, globalCenterY: 70),
    ]
    let indexed = ElementFormat.select(raw, imageW: 1280, imageH: 800, limit: 10)
    let btn = ElementFormat.findMatch(in: indexed, target: "Enviar agora?", role: "button", enabledOnly: true)
    #expect(btn?.shortRole == "button" && btn?.enabled == true)
    let field = ElementFormat.findMatch(in: indexed, target: "enviar mensagem", role: "text_area")
    #expect(field?.shortRole == "text_area")
    let missing = ElementFormat.findMatch(in: indexed, target: "inexistente")
    #expect(missing == nil)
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
    #expect(ElementFormat.textWasEntered(expected: "Alô! 👋", before: "", after: "Alô!"))
    #expect(!ElementFormat.textWasEntered(expected: "Alô! 👋", before: "", after: ""))
    #expect(!ElementFormat.textWasEntered(expected: "👋", before: "", after: ""))
    #expect(!ElementFormat.textWasEntered(expected: "oi", before: "", after: ""))
    #expect(!ElementFormat.textWasEntered(expected: "oi", before: "", after: nil))
    #expect(!ElementFormat.textWasEntered(expected: "oi", before: "oi", after: "oi"))
    #expect(ElementFormat.textWasEntered(expected: "oi", before: "oi", after: "oioi"))
}
