# Nephlim

A Rust desktop assistant with an interruptible OpenRouter planner. Build the Mac app with `./bundle-rust-app.sh`, then open `Nephlim.app`. This build includes a Swift adapter for on-device dictation and speech. The Mac build requires the Apple toolchain and Rust. The older SwiftUI and Python prototypes remain available separately.

Run the portable core with `cargo run --manifest-path rust-app/Cargo.toml`. It targets macOS, Windows and Linux. Windows and Linux builds and input behavior still need verification. The default Cargo build omits Apple dictation. Windows uses System.Speech and Linux uses espeak-ng for basic playback.

## Voice controls

The bundled Mac app opens with voice controls. In Settings enable **Listen for “Hey Nephlim”** and return to the main window. Grant Microphone and Speech Recognition when prompted. With wake disabled, tap the microphone or use Option + Space if available. Enable **Settings → Accessibility → Type commands** for keyboard input. The portable build offers a keyboard fallback.

- Say “Hey Nephlim, open Safari.” After the spoken prompt, say “Confirm” or “Cancel.” Local approvals expire after 30 seconds. The conversation itself has no idle timeout. After each reply, speak again without repeating the wake phrase or touching the microphone. The same applies to conversations started by tapping the microphone or using Option + Space.
- Try “New tab,” “Scroll down,” “Zoom in,” “Click the Search button,” or “Type hello.” Nephlim uses macOS Accessibility to target the previously active app and checks the focused window before dispatch. Commands are limited to supported actions. Controls with ambiguous labels may require a snapshot.
- “Capture screen” previews the primary display locally. Tell Nephlim what you want it to do, then explicitly approve sending the preview with “Share snapshot.” Review the marker before approving a mouse action. Risk flags require additional review. Screen-based actions check pixels and frame age, not all sensitive controls.
- Wake detection uses recurring on-device US English speech recognition sessions while running. While a reply plays or a task runs, the local listener checks only for an exit phrase. Listening pauses in Settings. Speech audio stays local. Recognized questions and optional history are submitted to OpenRouter automatically. Screenshots require a separate sharing action. Do not dictate secrets. Wake detection is not speaker authentication.
- Say “bye bye”, “goodbye”, “stop listening” or “end conversation”, or press the stop button to clear the conversation and return to wake-only mode if enabled. The window shows “Conversation ended” and spoken replies acknowledge it with “See you.” If wake mode is off, the microphone then stays off. Double Escape while focused disables wake listening too. During a conversation, other nearby speech may be treated as a new request. End the conversation before discussing anything private. The speaker icon toggles playback. Settings offers voice selection and preview.

OpenRouter credentials come from OpenCode's auth.json under XDG_DATA_HOME or ~/.local/share/opencode. Only allowlisted models with zero listed prices are eligible. No Ollama service is required.

Run `cargo test --manifest-path rust-app/Cargo.toml` for offline tests. The optional `Nephlim.app/Contents/MacOS/Nephlim --worker-smoke-test` sends “Reply only OK” and requires a matching response ID, allowlisted model and exact trimmed reply.

See [handoff](HANDOFF.md), [source revisions](Notices/sources.txt) and [legacy integration notes](README-legacy.md).
