# Nephlim

A macOS-first desktop assistant for answering questions about the current window, pointing out controls and carrying out approved actions. This workspace contains an integration design and a working text client and diagnostic launcher. The unified app is still a proposal.

## Ask Nephlim

Run `./nephlim ask` and type a question. This client uses Local Dive's OpenAI-compatible Python provider inside its uv environment. It reads the existing Super OpenCode credential from `~/.local/share/opencode/auth.json` at request time. It sends the typed prompt to OpenRouter and the chosen provider. No screen, microphone, prior conversation or desktop tools are attached.

Before each question it checks the live catalog for a supported free model with zero listed prices, vision and tool support. It prefers Nemotron 3.5 Super VL, then Gemma 4 31B, then Gemma 4 26B. A failed request is never automatically resent. Free quotas apply.

## Local diagnostics

Run `./nephlim doctor` to check standalone Local Dive. Its Ollama checks are independent of OpenRouter. The optional `./nephlim doctor --voice` briefly samples the microphone. Neither command tests the cloud connection. Use `./nephlim setup` only to preview optional offline models. No local models are required for text chat.

## What to combine

| Upstream | Reuse in Nephlim | Boundary |
| --- | --- | --- |
| [Local Dive](https://localdive.org/install.txt) (Apache-2.0 per wheel metadata) | OpenRouter through OpenAICompatBrain, optional offline profiles and routing between answer, show, ask and act | Keep authentication in the coordinator. Extract a planning-only adapter before enabling another executor. |
| [Freefall](https://github.com/walidboulanouar/freefall) (MIT) | Menu bar, push-to-talk, dry-run preview, double-Escape stop and interruption on manual input | Implement the interactions in SwiftUI. Omit its separate brain and MCP server. |
| [DeskDive](https://github.com/lymvista/DeskDive) (MIT or Apache-2.0) | Rust capture and input backend, overlay exclusion and stdio MCP integration | Prototype with its MCP server. Check advertised tools on startup. If a tool runs an autonomous loop, isolate the lower-level Rust operations before allowing input. |
| [OpenSkydive](https://github.com/sumitttt4/openskydive) (Apache-2.0) | Classify risky actions using the target app, control label and requested operation | Translate Windows UI Automation rules to macOS Accessibility roles. Keep Win32 code for a future Windows adapter. |
| [iCode Dive](https://github.com/icodehq/icode-dive) (Apache-2.0) | JSON-RPC over newline-delimited stdio, session events and coding-agent access | Adopt the protocol pattern. Its realtime provider requirements make it unsuitable as the default offline runtime. |

Before copying code, pin upstream commits, preserve licenses, attribution and NOTICE files, and check model and third-party redistribution terms separately.

## One app, one owner of input

A SwiftUI menu-bar app owns the shortcut, microphone indicator, approval window and stop command. It starts a local coordinator over private pipes. Only the coordinator can dispatch a desktop action. Neither the planner nor an external agent receives direct access to the executor.

1. Capture the selected window on demand. Tag the frame with its window ID, display scale and generation. Treat screen content as untrusted data. Keep audio and screenshots in memory by default.
2. Convert speech or text into a typed intent. Answer returns text. Show draws a marker. Ask requests clarification. Act proposes one operation with a target and expected result.
3. Default to preview. Block credential entry and arbitrary shell commands. Require explicit approval for sending, deleting, purchasing and other external changes. Bind approval to the exact target, arguments and frame. Reject unknown operations.
4. Recheck focus and the target immediately before execution. Dispatch one operation, then observe the result. If uncertain, pause. Never retry a potentially completed send or payment.
5. On stop, discard queued work and approvals, cancel inference and release held inputs. Ignore late replies using a session generation counter. Expose the same policy to MCP clients. Only the local UI may approve.

For example, “show me the Send button” draws a marker without clicking. “Send this draft” shows the recipient and subject for review. Switching drafts invalidates that approval.

## Delivery milestones

| Stage | Acceptance test |
| --- | --- |
| Runtime | Both doctor commands report their actual status. Test an OpenRouter answer and a local speech round trip separately. |
| Read-only Mac app | Use a mock planner to point at a Retina display control offline. Require explicit review before sending a cropped frame to OpenRouter. Denying capture permission produces a useful recovery message. Preview emits zero input events. |
| Controlled actions | In a disposable editor, type once and verify the result. Test stale focus, double Escape, manual interruption and a crashed worker. |
| Agent bridge | A test MCP client can request a preview, cannot approve it, and cannot replay a prior approval. |
| Distribution | Sign and notarize the app and helpers. Verify macOS permission prompts on a clean account. Benchmark on this Mac before claiming latency. |

## Reusing Voicebox on this Mac

The installed Voicebox app includes voicebox-server and voicebox-mcp. The shared Hugging Face cache contains Whisper, Pocket TTS and MLX Qwen3-TTS data. Cache entries alone do not prove a working inference path. Local Dive 0.1.0 uses sherpa-onnx for its bundled speech profiles. Changing a model path will not convert those weights.

Start with typed input. For speech, inspect Voicebox's available tools at runtime and test transcription and synthesis separately with a short fixture. Route recognized text to the coordinator and speak only the final response. If a capability is unavailable, keep text mode available and explain the missing capability. Never load two microphone listeners. Leave Voicebox profiles and recordings untouched. A speech adapter still needs a separate visual planner and target locator.
