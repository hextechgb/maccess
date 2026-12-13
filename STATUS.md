# STATUS: single source of truth

Every AI or person working on this repo reads this first and updates it before finishing.

## Current state (2026-12-13)
- v0.1 code written (Claude Code, cloud session). **Not yet compiled.** The cloud environment has no Xcode.
- The first build on a Mac is the next step. Expect a few compile fixes.

## Feature parity checklist (target: Nimvo's feature set, our own design)
- [x] Live screen streaming (ScreenCaptureKit → H.264 → hardware decode)
- [x] Pinch to zoom, pan, tap to click, hold to drag, scroll
- [x] Trackpad with acceleration, multi-click, right click, 2-finger scroll, hold-drag
- [x] On-screen modifier keys, shortcut row, soft keyboard
- [x] Hardware keyboard passthrough (raw key codes, held combinations)
- [x] Hold-to-click buttons for two-thumb drags
- [x] On-device dictation with review before sending
- [x] QR pairing, TLS-PSK encryption, Keychain storage
- [x] LAN, Bonjour and Tailscale/VPN with parallel connection racing; no relay
- [x] Wake, sleep display, lock, Face ID unlock
- [x] Display picker and quality presets
- [x] iPad and landscape layouts
- [ ] Physical mouse polish (pointer interaction on iPad, AssistiveTouch on iPhone)
- [ ] Configurable shortcuts and app launchers
- [ ] Home-screen widget (Mac status, battery)
- [ ] Audio streaming
- [ ] Cursor as a separate overlay layer for lower pointer latency
- [ ] Clipboard sync
- [ ] Multiple paired Macs

## Known risks
- Lock-screen password typing uses US-layout key codes. Other keyboard layouts may need a mapping.
- When frames are dropped and the screen then goes idle, the picture can stay stale until the screen changes. Fix: re-send the last frame on idle.
- With a free Apple ID, the iPhone build expires every 7 days.

## Handoff log
- 2026-12-13: Initial scaffold of both apps, protocol, docs. Next: first Xcode build on the user's Mac, fix compile errors, test LAN pairing, then Tailscale.
- 2026-12-13: User dropped the Apple Watch app. Added UI mockups in docs/preview (HTML, not a real build).
- 2026-12-13: Repo moved to github.com/hextechgb/maccess (private). Planned next: protocol v2 (per-device TLS 1.3 keys, platform-neutral HID key codes, multiple paired computers) to enable a Windows host app; then first Mac build.
