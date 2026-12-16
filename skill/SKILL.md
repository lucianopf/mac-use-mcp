---
name: mac-use
description: >-
  Fast native macOS Computer Use via the `mac-use` MCP. Use whenever interacting
  with macOS desktop apps, reading UI elements, clicking, typing, or observing
  windows. Always delegates desktop UI execution from heavy models to a fast
  native Flash/Haiku subagent so actions finish in seconds in background without
  stealing focus.
---

# mac-use (Fast macOS Computer Use)

Use the `mac-use` MCP (`list_windows`, `read_ui`, `observe`, `act`) to control native macOS apps quickly and safely in background mode.

*(For browser-only tasks where `claude-in-chrome` or `preview_*` is available, prefer those over desktop UI automation unless the user explicitly asks to control the desktop app.)*

## 1. MANDATORY: Delegate Desktop UI to a Fast Native Subagent

Heavy top-level models (`Opus`, `Neon`, `Carbon`, or `high`/`xhigh`/`max` reasoning) waste 6-12s per UI turn, and cross-provider `delegate_task` adds extra startup overhead. Use your **native fast subagent** directly:

- **If you ARE already a subagent / child, or already running on `flash` / `hydrogen` / `haiku` / `low` effort:**
  - Do NOT spawn another subagent — execute the **Playbook** below directly.
- **If you are on Antigravity (e.g. `gemini-4-neon`, `gemini-4-carbon`) and have `invoke_subagent`:**
  - **DO NOT** read `mac-use` tool schemas, `delegate_task.json`, or call `orchestrator_capabilities`.
  - **IMMEDIATELY** call `invoke_subagent(TypeName: "self", Role: "Mac UI Operator", Model: "flash", Prompt: ...)` with a short, self-contained brief (target app, exact goal, safety rules, and the key playbook steps below).
- **If you are on Claude (`claude-opus`, `claude-sonnet`) and have native `Agent`:**
  - **DO NOT** call `mac-use` tools yourself.
  - Prefer your native fast subagent `Agent` on `haiku` (`run_in_background: false`) for AX/text-driven tasks (zero cross-provider overhead), OR `delegate_task` to `antigravity` / `gemini-4-hydrogen` (`options: {"thought_level": "low"}`) for vision-heavy screens.
- **Fallback (other hosts without native fast subagent):**
  - Call `orchestrator_capabilities` once and `delegate_task` to `antigravity` / `gemini-4-hydrogen` (`options: {"thought_level": "low"}`) or `claudeAgent` / `claude-haiku-5-5` (`options: {"effort": "low"}`).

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
