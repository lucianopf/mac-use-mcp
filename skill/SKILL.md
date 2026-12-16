---
name: mac-use
description: >-
  Fast native macOS Computer Use via the `mac-use` MCP. Use whenever interacting
  with macOS desktop apps, reading UI elements, clicking, typing, or observing
  windows. Always delegates desktop UI execution from heavy models to a fast
  low-effort model so actions finish in seconds in background without stealing focus.
---

# mac-use (Fast macOS Computer Use)

Use the `mac-use` MCP (`list_windows`, `read_ui`, `observe`, `act`) to control native macOS apps quickly and safely in background mode.

*(For browser-only tasks where `claude-in-chrome` or `preview_*` is available, prefer those over desktop UI automation.)*

## 1. MANDATORY: Delegate Desktop UI to a Fast Low-Effort Model

Heavy models (`Opus`, `Neon`, `Carbon`, or any model with `high`/`xhigh`/`max` reasoning) waste 6-12s per UI turn.

- **If you are a top-level agent on a heavy/high-effort model:**
  - **DO NOT** read `mac-use` tool schemas or call `list_windows` / `read_ui` / `observe` / `act` yourself!
  - **IMMEDIATELY** call `orchestrator_capabilities` (once per thread) and delegate the entire desktop UI task via `delegate_task` to a fast, low-effort model:
    1. **Default (text/AX-driven UI):** `providerInstanceId: "claudeAgent"`, `model: "claude-haiku-5-5"`, `options: {"effort": "low"}`.
    2. **Visual layout / screenshot-heavy UI:** `providerInstanceId: "claudeAgent"`, `model: "claude-sonnet-5-5"`, `options: {"effort": "low"}`.
    3. **Fallback if `claudeAgent` is unavailable:** `providerInstanceId: "antigravity"`, `model: "gemini-4-hydrogen"`, `options: {"thought_level": "low"}`.
  - Pass a **short, self-contained brief**:
    - Exact target app, exact goal, exact recipient/safety rules, and note that pre-existing messages in the chat are NOT duplicates of the new request.
    - Tell the child to complete the whole flow (including verifying the composer cleared) using the **Playbook** below so only 1 delegation is needed.
- **If you ARE the delegated child (or already running on `haiku` / `low` effort):**
  - Do NOT spawn another subagent — execute the **Playbook** below directly.

## 2. `mac-use` Fast Execution Playbook

1. **Batch actions in 1 `act` call using `target` + `role` + `wait_for`** whenever labels are known — no preliminary `read_ui` needed:
   ```json
   {
     "app": "Telagram",
     "background": true,
     "actions": [
       {"action": "type", "target": "Enviar mensagem", "role": "text_area", "text": "Alô!"},
       {"action": "wait_for", "target": "Enviar agora?", "role": "button", "timeout_ms": 1500},
       {"action": "click", "target": "Enviar agora?", "role": "button"}
     ]
   }
   ```
2. **Prefer `read_ui(app=..., filter=...)` over `observe`** (~100ms, zero image tokens, works in inactive full-screen Spaces via `AXMainWindow`).
3. **Only call `observe`** when visual layout or pixel coordinates are truly needed (macOS suspends pixel capture for inactive full-screen Spaces; `observe` falls back to live AX elements there).
4. **Stay in `background: true` (default)** so the user's active window and real mouse cursor are never disturbed (the virtual cursor overlay shows actions smoothly). Only use `background: false` or `focus_app` if an app explicitly ignores background input.
5. **Always pass `target` or `element_id` directly on `type`** (no separate click needed; enables automatic readback verification).
6. **Electron / Chromium background rules (Slack, Telagram, VS Code, Chrome):**
   - **Pre-existing history is NOT a duplicate:** older messages already in the chat before this task started do NOT fulfill the user's new request — still send the requested message once.
   - **How to know a send actually succeeded:** a send is ONLY confirmed when the composer `text_area` clears (and the Send button returns to `(disabled)`). Never mistake an older timestamped message in history for the new send!
   - **Fallback when Send button (`ax-press`) leaves text in composer:** if `read_ui` after clicking Send shows the text is still in the `text_area` (and Send is still enabled), do **one** fallback batch: `click` on the `text_area` + `wait 150` + `hotkey return`, then check with `read_ui` that the field cleared. If it still does not clear, report honestly instead of looping.
   - If a navigation tab/button ignores `ax-press` in background, retry `click` with `"method": "pid"` before falling back to `background: false`.
   - Avoid global modal hotkeys like `cmd+k` in background (they can cause the app to self-activate and switch Spaces).
   - Keep message text clean (avoid adding unsolicited emojis unless asked).
   - In inactive full-screen Spaces, Chromium/Electron may freeze message-list rendering after sending — the composer clearing + Send button becoming `(disabled)` confirm delivery.
7. **Safety — zero duplicates:**
   - Never blindly retry an unverified `type` or a send whose composer already cleared. Always check the composer state with `read_ui` first.
   - Never read or type into password/credential fields (`AXSecureTextField` is blocked).
   - Prefer `read_ui_after: true` over `observe_after: true`.
