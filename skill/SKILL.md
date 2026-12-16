---
name: mac-use
description: >-
  Fast native macOS Computer Use via the `mac-use` MCP (with persistent virtual
  cursor overlay, background AX execution, and automatic peek-click/type with
  instant mouse and focus restore for web/canvas elements). Use for macOS apps
  and open Chrome windows/tabs outside `claude-in-chrome` tab groups.
---

# mac-use (Fast Background macOS Computer Use)

Use the `mac-use` MCP (`list_windows`, `read_ui`, `observe`, `act`) to control macOS apps smoothly with a persistent virtual cursor overlay.

- **How background + peek works automatically (`background: true`):**
  1. Always tries zero-interference **AX (`AXPress` / `AXSetValue`)** first — never touches your real mouse or focus in native/Electron apps (like Telagram/Slack).
  2. For elements without `AXPress` on a visible window (like HTML buttons inside Google Chrome), automatically does a **~60ms peek-click / peek-type** (waits if the user is clicking/dragging, clicks/types, and immediately restores the physical mouse cursor and previous frontmost app!).

## 0. Browser Pages vs Native macOS Apps

- If the target tab is already inside a `claude-in-chrome` tab group, `claude-in-chrome` is fastest.
- Otherwise (e.g. an existing Chrome window/tab outside MCP groups, or any native macOS app), use `mac-use` directly with `window_id` locked.

## 1. MANDATORY: Delegate Desktop UI to a Fast Low-Effort Model

Heavy top-level models (`Opus`, `Neon`, `Carbon`, or `high`/`xhigh`/`max` reasoning) waste 6-12s per UI turn.

- **If you ARE already a subagent / delegated child, or already running on `low` effort (`sonnet`/`haiku`):**
  - Do NOT spawn another subagent — execute the **Playbook** below directly.
- **If you are on Claude (`claude-opus`, `claude-sonnet`) and have native `Agent`:**
  - **DO NOT** call `mac-use` tools yourself. Delegate to `claude-sonnet-5-5` with `effort: "low"` via `delegate_task` (or native `Agent` on `sonnet` when settings match) — `sonnet` at `low` effort is as fast as `haiku` (~20–25s) and far more reliable on multi-step/visual UI.
- **If you are on Antigravity (`gemini-4-neon`, `gemini-4-carbon`) or another provider:**
  - **DO NOT** read `mac-use` schemas or call `mac-use` tools yourself (and do NOT use Antigravity's native `flash` subagent, which lacks MCP tools and runs slower).
  - Call `orchestrator_capabilities` once and `delegate_task` to:
    - **Default:** `providerInstanceId: "claudeAgent"`, `model: "claude-sonnet-5-5"`, `options: {"effort": "low"}`.
    - **Fallback (if Sonnet unavailable):** `providerInstanceId: "claudeAgent"`, `model: "claude-haiku-5-5"`, `options: {"effort": "low"}`.
  - Pass a short, self-contained brief with target app, exact goal, safety guardrails, and the key playbook rules below.

## 2. `mac-use` Execution Playbook

1. **Keep `background: true` (default) — do NOT manually call `focus_app` or `background: false`:** `background: true` automatically uses `AXPress` first and falls back to `peek-click` / `peek-type` (with instant mouse + focus restore) on visible windows. You can also pass `"method": "peek"` on a click when you know an HTML/canvas button needs a real click.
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
4. **Prefer `read_ui(app=..., filter=...)` over `observe`** (~100ms, zero image tokens, works in inactive full-screen Spaces via `AXMainWindow`). Use `observe` when you need to locate unlabeled icon buttons (like a speech bubble).
5. **Coordinates:** When using `x, y`, ALWAYS use image pixel coordinates (`0..width`, `0..height`) from the latest `observe` — never global/negative screen coordinates. Prefer `element_id` or `target` over raw pixels.
6. **Always pass `target` or `element_id` directly on `type`** (no separate click needed; enables automatic readback verification).
7. **Electron / Chromium background rules (Slack, Telagram, VS Code, Chrome):**
   - **Pre-existing history is NOT a duplicate:** older messages already in the chat before this task started do NOT fulfill the user's new request — still send the requested message once.
   - **How to know a send actually succeeded:** a send is ONLY confirmed when the composer `text_area` clears (and the Send button returns to `(disabled)`). Never mistake an older timestamped message for a new send!
   - **Fallback when Send button (`ax-press`) leaves text in composer:** do **one** fallback batch: `click` on the `text_area` + `wait 150` + `hotkey return`, then verify with `read_ui` that the field cleared.
   - Avoid global modal hotkeys like `cmd+k` in background (they can cause the app to self-activate and switch Spaces).
   - Keep message text clean (avoid adding unsolicited emojis unless asked).
   - In inactive full-screen Spaces, Chromium/Electron may freeze list rendering after sending — the composer clearing + Send button becoming `(disabled)` confirm delivery.
8. **Safety — zero duplicates:**
   - Never blindly retry an unverified `type` or a send whose composer already cleared. Always check with `read_ui` first.
   - Never read or type into password/credential fields (`AXSecureTextField` is blocked).
   - Prefer `read_ui_after: true` over `observe_after: true`.
