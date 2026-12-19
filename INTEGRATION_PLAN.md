# Integration plan (upstream repos → Nephlim)

This plan maps the requested features to the current codebase (see `README.md`, `HANDOFF.md`, `PRODUCT.md`) and gives concrete next steps.

## Source table (requested)

| Repository | Features to integrate |
|---|---|
| [Freefall](https://github.com/walidboulanouar/freefall) | Command parsing, voice interaction, previews |
| [DeskDive](https://github.com/lymvista/DeskDive) | Screen capture, coordinate mapping, desktop control |
| [OpenSkydive](https://github.com/sumitttt4/openskydive) | Safety checks and action approvals |
| [iCode Dive](https://github.com/icodehq/icode-dive) | JSON-RPC communication and agent architecture |
| [Local Dive](https://localdive.org/) | AI runtime and model provider integration |

## Current state (from repo)

- Python worker (`worker.py`) is an NDJSON JSON-RPC style `task.start` handler: picks a free OpenRouter vision-capable model via `assistant.py` (Local Dive `OpenAICompatBrain` + Super OpenCode auth), accepts `prompt`, optional `frame` (base64 JPEG), optional `history` JSON string. Model can emit `ACTION:` line; `proposal()` validates via Freefall `parse_line` + `rules.py` deny/risk regexes.
- Native Swift: `Bridge.swift` (generated RPC structs + `axis()` mapping adapted from DeskDive geometry), `Desktop.swift` (`Frame.capture()` via ScreenCaptureKit, `Action.perform()` with strict revalidation + click/scroll, `Voice` with on-device SFSpeech + AVAudioEngine tap). A dev SwiftUI app now exists under `Sources/NephlimApp/` (`swift run NephlimApp`; root `Bridge.swift`/`Desktop.swift` are symlinked into the target). See `HANDOFF.md`.
- Safety: `rules.py` adapted from OpenSkydive `safety.rs` (text/prompt deny + risk/mild word flags). Target-level / control-aware enforcement is not implemented.
- Generation: `generate.py` regenerates `Bridge.swift`, `rules.py`, notices from `upstream/`.

## Feature mapping and concrete steps

### Freefall — Command parsing, voice interaction, previews
- **Command parsing (done, partial):** `worker.py` uses `freefall.commands.parse_line` to parse only `move/click/scroll` with constrained format; validation is stricter than generic parsing.  
  - Step: keep using Freefall parser as the single parse step for actions; extend grammar only via `generate.py`/upstream pin updates and document allowed forms in worker errors.
- **Voice interaction:** Swift has `Voice` (listen + speak via `AVSpeechSynthesizer`). No UI wiring yet.  
  - Step: implement push-to-talk in SwiftUI, feed recognized text into the same `task.start` flow, speak only final assistant text. Never run two mic listeners. Keep text input always available.
- **Previews:** `Desktop.swift` can capture a frame and generate a patch image (`Frame.patch`) for comparison; worker expects base64 JPEG in `params.frame`.  
  - Step: in UI, show captured preview before sending; show proposed target marker using normalized coords (`axis()` + preview bounds). Require explicit “Send screenshot to model?” approval per capture/upload.

### DeskDive — Screen capture, coordinate mapping, desktop control
- **Screen capture:** currently `Frame.capture()` uses ScreenCaptureKit (main display, excluding app).  
  - Step: align behavior with product goals (target window context). If keeping SC path, document permissions and fallback messaging. Consider DeskDive Rust backend later only if needed; do not add autonomous loops.
- **Coordinate mapping:** `Bridge.swift.axis()` matches DeskDive `NormPoint::to_pixel` inclusive mapping; `Action.perform()` converts normalized 0–1000 to screen points.  
  - Step: keep a single shared convention (0–1000). Add unit tests in Swift-land by extraction logic if feasible, or at least a small validation harness; ensure preview overlay uses same mapping.
- **Desktop control:** `Action.perform()` does focus/window sanity checks, mouse move/click/scroll via CGEvent.  
  - Step: add emergency stop (global hotkey / cancel) before expanding actions (typing/shortcuts). Test stale frame, focus change, manual interruption in disposable app.

### OpenSkydive — Safety checks and action approvals
- **Current:** `rules.py` regex deny list + risky/mild word tags on prompt text (`worker.py`).  
  - Step: treat prompt rules as coarse prefilter only. Enforce **target-level** checks in native app: validate target app/window identity, disallow actions on sensitive UI labels/roles where detectable (macOS Accessibility), and bind approval to exact `(frame_id/time, action, target descriptor)`. Reject unknown actions.
- **Action approvals:** not yet in UI.  
  - Step: implement approval dialog: show action type, normalized target, risk flags, and the exact frame context; require explicit approve/cancel. Invalidate approval if window/focus/frame changes (you already compare in `Action.perform()` — surface that in UI).

### iCode Dive — JSON-RPC communication and agent architecture
- **Current:** `Bridge.swift` has `RpcRequest/RpcError/RpcResponse` (generated style). Worker speaks NDJSON single-request/response (`task.start`).  
  - Step: define a clear NDJSON protocol version in code (request ids, error codes). In Swift, implement a persistent worker process manager: spawn `dist/worker/worker` (or dev `.venv` entry) with pipes, write one JSON line + `\n`, read response line, enforce timeouts, discard responses if generation/id mismatched. Support cancellation by terminating/restarting worker per `HANDOFF.md` guidance (“discard queued work…” pattern).
- **Agent architecture:** keep coordinator (Swift app) as the only owner of input/dispatch; planner/model never gets direct executor access.  
  - Step: document this boundary in `ARCHITECTURE.md` (suggested) and enforce in code review checklist.

### Local Dive — AI runtime and model provider integration
- **Current:** `assistant.py` + worker use Local Dive `OpenAICompatBrain` against OpenRouter (`https://openrouter.ai/api/v1`), free-model allowlist, vision flag behavior differs for text vs frame.
- **Steps:**
  - Keep auth read from `~/.local/share/opencode/auth.json` at runtime only; never log/bundle key.
  - Maintain free-only + vision/tools eligibility checks before sending any prompt/screenshot.
  - On 429/network errors, surface clear UI messages; do not auto-retry with paid models or resend screenshots implicitly.
  - Optional offline profiles from Local Dive: only after text+action loop is stable; document model-path caveats (per `README.md`).

## Milestone checklist (ties to `HANDOFF.md`)

1. SwiftUI app shell + state + worker process bridge (NDJSON, timeouts, cancel).
2. Capture → preview → upload approval → show model text (+ parsed action proposal).
3. Action approval UI bound to frame + action; run `Action.perform()` with existing guards; emergency stop.
4. Voice wiring (push-to-talk, playback) with permission handling.
5. Packaging: bundle `dist/worker`, Info.plist usage strings, sign/notarize steps documented and verified.

## Non-goals / guardrails (do not do)

- No autonomous multi-step agent loops that bypass approval.
- No silent retries to paid models or automatic screenshot resends.
- No second microphone listener if any other voice service is active.
- Do not copy upstream code without preserving licenses/attribution (see `Notices/` and `generate.py`).

## References

- `README.md`, `HANDOFF.md`, `PRODUCT.md`, `DESIGN.md`
- `assistant.py`, `worker.py`, `rules.py`, `generate.py`, `Desktop.swift`, `Bridge.swift`
