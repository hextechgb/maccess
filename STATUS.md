# STATUS: single source of truth

Every AI or person working on this repo reads this first and updates it before finishing.

## Current state (2026-12-13)
- Protocol v2 (docs/PROTOCOL.md): per-device P-256 keys, signed ECDH handshake, AES-GCM, one-time pairing token, HID key codes.
- Windows host (windows/): **builds and passes 34 tests** (cloud, .NET 8). Not yet run on a real PC.
- Mac + iPhone apps: ported to v2. **Never compiled** (no Xcode in the cloud). Next: first build on the Mac, fix compile errors, run ⌘U (TetherTests must pass the shared vectors).

## Feature parity checklist (target: Nimvo's feature set, our own design)
- [x] Live screen streaming (ScreenCaptureKit → H.264 → hardware decode)
- [x] Pinch to zoom, pan, tap to click, hold to drag, scroll
- [x] Trackpad with acceleration, multi-click, right click, 2-finger scroll, hold-drag
- [x] On-screen modifier keys, shortcut row, soft keyboard
- [x] Hardware keyboard passthrough (raw key codes, held combinations)
- [x] Hold-to-click buttons for two-thumb drags
- [x] On-device dictation with review before sending
- [x] QR pairing (one-time, 2 min), per-device keys (Secure Enclave on iPhone), forward-secret encryption, revoke devices
- [x] LAN, Bonjour and Tailscale/VPN with parallel connection racing; no relay
- [x] Wake, sleep display, lock, Face ID unlock
- [x] Display picker and quality presets
- [x] iPad and landscape layouts
- [x] Restyled UI: dark remote, segmented modifiers, floating status pill, camera-first pairing, Control Center-style Mac panel
- [x] iPhone Duo: laptop (tabletop) layout with full keyboard + trackpad, book layout; Laptop Layout setting (When Folded / Always on Large Screens / Off)
- [ ] Physical mouse polish (pointer interaction on iPad, AssistiveTouch on iPhone)
- [ ] Configurable shortcuts and app launchers
- [ ] Home-screen widget (Mac status, battery)
- [ ] Audio streaming
- [ ] Cursor as a separate overlay layer for lower pointer latency
- [ ] Clipboard sync
- [x] Multiple saved computers (Mac and PC) with a picker
- [x] Windows host: tray app, FFmpeg capture (ddagrab, NVENC/QSV/AMF/x264), SendInput, lock, keep awake
- [x] Tailscale-only listening option (Mac)
- [ ] Windows: lock-screen unlock and UAC (needs a Windows service)
- [ ] Windows: Tailscale-only option

## Known risks
- Lock-screen password typing uses US-layout key codes. Other keyboard layouts may need a mapping.
- When frames are dropped and the screen then goes idle, the picture can stay stale until the screen changes. Fix: re-send the last frame on idle.
- iPhone Duo fold layouts use iOS 27.1 SDK APIs (GeometryProxy.reservedRegions(kind: .division)), learned from third-party sample code, not Apple docs. Gated by TETHER_FOLD_APIS in project.yml; remove it if Xcode < 27.1. Untested on Duo hardware/simulator.
- Swift side is unverified until it compiles; Windows host unverified until run on a PC (FFmpeg must be installed).
- With a free Apple ID, the iPhone build expires every 7 days.

## Handoff log
- 2026-12-13: Initial scaffold of both apps, protocol, docs. Next: first Xcode build on the user's Mac, fix compile errors, test LAN pairing, then Tailscale.
- 2026-12-13: User dropped the Apple Watch app. Added UI mockups in docs/preview (HTML, not a real build).
- 2026-12-13: Repo moved to github.com/hextechgb/maccess (private). Planned next: protocol v2 (per-device TLS 1.3 keys, platform-neutral HID key codes, multiple paired computers) to enable a Windows host app; then first Mac build.
- 2026-12-13: Protocol v2 + Windows host (branch claude/protocol-v2-windows). C# core and tests pass, vectors independently verified with Python. Swift Mac/iOS ported to v2 (multi-computer, Secure Enclave device key, pairing window, device list, Tailscale-only, connect notification, OS-aware shortcuts). Next: build in Xcode on the Mac and fix errors; run Tether.exe on the PC; pair phone with both.
- 2026-12-13: UI restyle to match docs/preview/tether-preview-v2.png; iPhone Duo laptop/book layouts and on-screen laptop keyboard (iOS/LaptopKeyboard.swift, FoldSupport.swift, RemoteChrome.swift). Remote and pairing force dark mode. Still uncompiled. Next: Xcode build, run on iPhone Duo simulator (fold it) to check the tabletop layout.
