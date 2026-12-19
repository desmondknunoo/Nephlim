# Nephlim handoff

The packaged Python worker passed a live OpenRouter text test. The native Swift components passed type checking. A dev SwiftUI app now exists (`swift run NephlimApp` — a SwiftPM executable, not yet a signed `.app` bundle): chat history, composer, dictation and spoken replies, floating window, menu-bar extra, capture preview with explicit send, proposed-action review with marker + local target validation, single bound approval, cancel/Esc Esc emergency stop, shortcuts and settings (free-model allowlist only). It launches the worker via `Process` over NDJSON pipes with timeouts, response-ID verification and late-reply discard. Root `Bridge.swift`/`Desktop.swift` stay canonical and are symlinked into `Sources/NephlimApp/` for SwiftPM. Live capture/voice/action flows through the UI still need on-device testing; packaging (step 6 in the older list) remains.

Project folder — `/Users/desmondknunoo/Desktop/SoftwareProjects/Nephlim`

## Product decisions

- Build one standalone Apple Silicon macOS app for this 16 GB Mac. Use SwiftUI, Speech and AVFoundation. The user explicitly excluded Voicebox. This supersedes the Voicebox proposal in README.md.
- Use free OpenRouter models only. Read the existing Super OpenCode credential from `~/.local/share/opencode/auth.json` at runtime. Never print, copy or bundle the key. The OpenCode process need not be running.
- Keep Ollama stopped. No local AI model downloads. Local Dive 0.1.0 is installed. Its doctor reported missing local server and models as expected. The launching environment had Screen Recording and Accessibility permission. The signed app will need its own permission checks.
- Review screenshots locally before uploading. Require explicit approval for each desktop action. Keep execution in the native app.

## Existing integrations

The four GitHub repositories are cloned under `upstream/`. The app uses selected components and adaptations. See [source revisions](Notices/sources.txt) and licenses in Notices/.

| Source | Current integration |
| --- | --- |
| [Freefall](https://github.com/walidboulanouar/freefall) | [worker.py](worker.py) uses its command parser for move, click and scroll proposals. |
| [DeskDive](https://github.com/lymvista/DeskDive) | [Bridge.swift](Bridge.swift) adapts inclusive coordinate mapping. Screen capture and input use native Mac APIs. |
| [OpenSkydive](https://github.com/sumitttt4/openskydive) | [rules.py](rules.py) extracts safety patterns. Current checks inspect prompt text. Target-level enforcement is unfinished. |
| [iCode Dive](https://github.com/icodehq/icode-dive) | Swift RPC types derive from its TypeScript definitions. The worker supports a single task.start request per process. |
| [Local Dive](https://localdive.org/install.txt) | [assistant.py](assistant.py) and the worker use its OpenAI-compatible provider with OpenRouter. |

[generate.py](generate.py) regenerates Bridge.swift, rules.py and notices. Edit the generator for durable changes. [bundle-worker.sh](bundle-worker.sh) runs it and builds the PyInstaller directory. [Desktop.swift](Desktop.swift) contains Frame, Action and Voice. See [PRODUCT.md](PRODUCT.md) and [DESIGN.md](DESIGN.md) for intent and appearance. The [README](README.md) describes an earlier design.

## Status / next steps

Done in the dev app: steps 1–5 from the original list (SwiftUI app + controller, `Process` worker bridge with timeout/ID/cancel, `Frame.capture()` preview → explicit “Ask about this screen” send with raw base64 JPEG in `params.frame` and text-only `params.history`, marker rendering from preview bounds at normalized 0–1000 + local Accessibility target validation (secure/sensitive controls blocked, risk flags need explicit review) bound to the exact frame/action, push-to-talk dictation and spoken replies with text always available, Esc cancel / Esc Esc emergency stop). Preferred model selection is wired through `params.model` but the worker only ever accepts the free allowlist (`select_model` in `assistant.py`).

Remaining:
1. On-device UI test: text round trip, capture → ask about screen → reject/approve a harmless action in a disposable window, stale-frame/focus-change/manual-interruption cases, dictation + playback, denied permissions.
2. Package Nephlim.app with the complete dist/worker directory including _internal, licenses, icon, Info.plist and microphone and speech usage descriptions. Sign nested executables and the app, install locally and test launching outside the project folder. Verify permissions under the final app identity.

## Resume and verify

Run from the project root. The existing .venv contains Python 3.12, Local Dive and PyInstaller.

```sh
.venv/bin/python -B -m unittest
swiftc -typecheck -module-cache-path build/modules Bridge.swift Desktop.swift
bash bundle-app.sh && open Nephlim.app   # required for mic/speech: the bare binary has no Info.plist usage keys, so TCC abort-kills it on the mic button (Voice.listen now guards and explains instead)
# Rebuild only when needed
bash bundle-worker.sh
# Live network test using the saved key and a generic prompt
echo '{"jsonrpc":"2.0","id":1,"method":"task.start","params":{"prompt":"Reply only OK"}}' | dist/worker/worker
```

The last packaged smoke test returned OK from nvidia/nemotron-3.5-super-vl:free. Gemma previously returned HTTP 429. Do not silently retry paid models or resend screenshots. Three text client unit tests passed (including preferred-model allowlist). The Swift compiler warned about the deprecated audio tap API on macOS 27. Worker text, history and synthetic-image vision paths were re-verified via CLI, and the dev app launched and stayed running; live screen capture, microphone, speech playback, input execution through the UI, and application packaging remain unverified on-device.
