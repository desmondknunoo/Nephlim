# Nephlim handoff

The active app is rust-app/src/main.rs. The bundled app launches itself with --planner for one cancellable JSON request. planner.rs implements OpenRouter catalog checks, prompt filtering adapted from OpenSkydive and strict single-action parsing. The local Phosphor font is distributed under Notices/Phosphor-LICENSE. See README for build and controls. HANDOFF-legacy.md describes the superseded SwiftUI prototype.

## Verification and remaining work

Eighteen Rust tests cover pricing, prompt blocking, action parsing, target changes, wake parsing, continuous sessions, farewell handling, follow-up confirmations and late responses. Verified a macOS release build, ad-hoc signature, UI launch and exact live text response. Verified the spoken Safari request, confirmation and return to standby with the user. The Mac build uses Dictation.swift and DesktopControl.swift. Rust session.rs routes local speech and commands.rs parses wake phrases and tasks. Verify approved input against a disposable window. Test separate Windows and Linux builds, display scaling, permission prompts, audio and input. Linux Wayland restrictions may require portal integration.

The reference is OpenAI Skydive. Nephlim currently uses manually shared snapshots and one supervised action at a time. Remaining features include global interruption, manual takeover, live annotation overlays, broader keyboard and accessibility support, multi-step planning with outcome verification and continuous speech steering. Continuous audio or screen transfer would change the current privacy model. Keep it opt-in. Action speed affects the local delay only. No claim of matching model latency or accuracy.
