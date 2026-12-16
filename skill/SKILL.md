---
name: mac-use
description: >-
  Fast native macOS Computer Use via the `mac-use` MCP (with persistent virtual
  cursor overlay and strict background execution). Use for native macOS desktop
  apps. For Chrome web pages, prefer `claude-in-chrome` first since it operates
  in true DOM background without touching the physical mouse.
---

# mac-use (Fast Background macOS Computer Use)

Use the `mac-use` MCP (`list_windows`, `read_ui`, `observe`, `act`) to control native macOS apps in **strict background mode** with a visible virtual cursor overlay — never disturbing the user's real mouse or window focus.

## 0. Browser Pages vs Native macOS Apps

- **If the target is a webpage inside Google Chrome** and `claude-in-chrome` is available: **prefer `claude-in-chrome`** — it clicks, reads, and types directly in the DOM 100% in background without stealing focus or moving the physical mouse.
- **Use `mac-use`** for native macOS apps (Telagram/Slack, Finder, Notes, Simulator, System Settings, etc.) or Chrome UI outside the webpage DOM.

## 1. MANDATORY: Delegate Desktop UI to a Fast Low-Effort Model

Heavy top-level models (`Opus`, `Neon`, `Carbon`, or `high`/`xhigh`/`max` reasoning) waste 6-12s per UI turn.

- **If you ARE already a subagent / delegated child, or already running on `haiku` / `low` effort:**
  - Do NOT spawn another subagent — execute the **Playbook** below directly.
- **If you are on Claude (`claude-opus`, `claude-sonnet`) and have native `Agent`:**
  - **DO NOT** call `mac-use` tools yourself. Use your native fast subagent `Agent` on `haiku` (`run_in_background: false`).
- **If you are on Antigravity (`gemini-4-neon`, `gemini-4-carbon`) or another provider:**
  - **DO NOT** read `mac-use` schemas or call `mac-use` tools yourself (and do NOT use Antigravity's native `flash` subagent, which lacks MCP tools and runs slower).
  - Call `orchestrator_capabilities` once and `delegate_task` to:
    1. **Default (text/AX-driven UI):** `providerInstanceId: "claudeAgent"`, `model: "claude-haiku-5-5"`, `options: {"effort": "low"}`.
    2. **Visual layout / screenshot-heavy UI:** `providerInstanceId: "claudeAgent"`, `model: "claude-sonnet-5-5"`, `options: {"effort": "low"}`.
  - Pass a short, self-contained brief with target app, exact goal, safety guardrails, and the key playbook rules below.

## 2. `mac-use` Background Execution Playbook

1. **Strict Background Only:** NEVER switch to `background: false` or call `focus_app` silently (the server enforces `MAC_USE_STRICT_BACKGROUND=1` so the user's real mouse and active window are never touched). If an app/control refuses background input, stop and report clearly to the user.
2. **Always preserve `window_id` on multi-window / multi-monitor apps** (e.g. Chrome): pass `window_id` from `list_windows` into `read_ui`, `observe`, and `act` so actions stay locked to the intended window.
3. **Batch actions in 1 `act` call using `target` + `role` + `wait_for`** whenever labels are known — no preliminary `read_ui` needed:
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
4. **Prefer `read_ui(app=..., filter=...)` over `observe`** (~100ms, zero image tokens, works in inactive full-screen Spaces via `AXMainWindow`).
5. **Coordinates:** When using `x, y`, ALWAYS use image pixel coordinates (`0..width`, `0..height`) from the latest `observe` — never global/negative screen coordinates. Prefer `element_id` or `target` over raw pixels.
6. **Always pass `target` or `element_id` directly on `type`** (no separate click needed; enables automatic readback verification).
7. **Electron / Chromium background rules (Slack, Telagram, VS Code):**
   - **Pre-existing history is NOT a duplicate:** older messages already in the chat before this task started do NOT fulfill the user's new request — still send the requested message once.
   - **How to know a send actually succeeded:** a send is ONLY confirmed when the composer `text_area` clears (and the Send button returns to `(disabled)`). Never mistake an older timestamped message for a new send!
   - **Fallback when Send button (`ax-press`) leaves text in composer:** do **one** fallback batch: `click` on the `text_area` + `wait 150` + `hotkey return`, then verify with `read_ui` that the field cleared.
   - If a navigation tab/button ignores `ax-press` in background, retry `click` with `"method": "pid"`.
   - Avoid global modal hotkeys like `cmd+k` in background (they can cause the app to self-activate and switch Spaces).
   - Keep message text clean (avoid adding unsolicited emojis unless asked).
   - In inactive full-screen Spaces, Chromium/Electron may freeze list rendering after sending — the composer clearing + Send button becoming `(disabled)` confirm delivery.
8. **Safety — zero duplicates:**
   - Never blindly retry an unverified `type` or a send whose composer already cleared. Always check with `read_ui` first.
   - Never read or type into password/credential fields (`AXSecureTextField` is blocked).
   - Prefer `read_ui_after: true` over `observe_after: true`.
