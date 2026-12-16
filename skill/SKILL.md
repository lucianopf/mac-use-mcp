---
name: mac-use
description: >-
  Fast native macOS Computer Use via the `mac-use` MCP. Use whenever interacting
  with macOS desktop apps, reading UI elements, clicking, typing, or observing
  windows. Delegates multi-step UI loops to a fast low-effort model so actions
  stay quick, accurate, and in background without stealing user focus.
---

# mac-use (Fast macOS Computer Use)

Use the `mac-use` MCP (`list_windows`, `read_ui`, `observe`, `act`) to control native macOS apps quickly and safely in background mode.

*(For browser-only tasks where `claude-in-chrome` or `preview_*` is available, prefer those over desktop UI automation.)*

## 1. Fast-Model Delegation Rule

Heavy coding models (Opus, high-thinking Neon) with large conversation histories add 6-12s per UI turn. Keep desktop automation snappy:

- **If you are already a subagent / delegated child:** Do NOT spawn another subagent — execute the `mac-use` playbook directly below.
- **If the task is a single deterministic call** (you already know the `app` and `target` labels, e.g. one `act` batch or one `read_ui`): run it directly — delegation would add more overhead than 1 call.
- **If the task needs 2+ UI turns or visual exploration** and you are running on a heavy/high-effort model:
  1. Call `orchestrator_capabilities` (once per thread) to confirm available fast models.
  2. Delegate the UI task via `delegate_task` to a **fast, low-effort model**:
     - **Default (AX / text-driven UI):** `claudeAgent` / `claude-haiku-5-5` with `options: {"effort": "low"}`.
     - **Visual layout / screenshot heavy:** `claudeAgent` / `claude-sonnet-5-5` with `options: {"effort": "low"}` (or `antigravity` / `gemini-4-hydrogen` with `options: {"thought_level": "low"}`).
  3. Give the child a **short, self-contained brief**:
     - Exact target app, goal, and safety guardrails (e.g. exact recipient, never retry blindly, stay in `background: true`).
     - Instruct the child to follow the **Playbook** below and return a concise confirmation of what changed.

## 2. `mac-use` Execution Playbook

1. **Prefer 1-call `act` batches using `target` + `role` + `wait_for`** — no preliminary `read_ui` needed when labels are known:
   ```json
   {
     "app": "Telagram",
     "background": true,
     "actions": [
       {"action": "type", "target": "Enviar mensagem", "role": "text_area", "text": "Oi!"},
       {"action": "wait_for", "target": "Enviar agora?", "role": "button", "timeout_ms": 1500},
       {"action": "click", "target": "Enviar agora?", "role": "button"}
     ]
   }
   ```
2. **Prefer `read_ui(app=..., filter=...)` over `observe`** whenever labels suffice — ~100ms, zero image tokens, works even in inactive full-screen Spaces (`[OTHER_SPACE]`).
3. **Only call `observe`** when visual layout or coordinates are truly needed. Note that macOS suspends pixel capture for inactive full-screen Spaces (`observe` automatically falls back to live AX elements there).
4. **Stay in `background: true` (default)** so the user's active window and real mouse cursor are never stolen (the virtual cursor overlay shows actions smoothly). Only use `background: false` or `focus_app` if the target app explicitly ignores background input.
5. **Always pass `target` or `element_id` directly on `type`** — never do a separate click + blind `type`. Passing the target enables automatic readback verification before any submit.
6. **Electron / Chromium background quirks (Slack, Telagram, VS Code, Chrome):**
   - Prefer clicking the Send button via `target`/`element_id` (`ax-press`) instead of relying on `submit: true` (Return).
   - If a navigation tab or button ignores `ax-press` in background, retry `click` with `"method": "pid"` before falling back to `background: false`.
   - Avoid global modal hotkeys like `cmd+k` in background if you don't want the app to self-activate and switch Spaces.
   - In inactive full-screen Spaces, Chromium/Electron may freeze message-list rendering after sending — the input field clearing and Send button becoming `(disabled)` confirm delivery.
7. **Safety — zero duplicates:**
   - Never blindly retry an unverified `type` or `submit` (delayed events can duplicate text/messages). Inspect the field with `read_ui` first.
   - Never attempt to read or type into password/credential fields (`AXSecureTextField` is blocked).
   - Prefer `read_ui_after: true` over `observe_after: true` when confirming actions.
