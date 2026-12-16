# STATUS: single source of truth

Every AI or person working on this repo reads this first and updates it before finishing.

## Current state (2026-12-14)
- Protocol v2 (docs/PROTOCOL.md): per-device P-256 keys, signed ECDH handshake, AES-GCM, one-time pairing token, HID key codes.
- Windows host (windows/): **builds and passes 34 tests** (cloud, .NET 8). Not yet run on a real PC. Ships as one zip with FFmpeg bundled (`windows/package.sh`); in-app install/uninstall.
- Pricing: Mac/Windows hosts free; iPhone app $0.99/month with a 7-day free trial (`deskport.pro.monthly`) or $5.99/year with no trial (`deskport.pro.yearly`), same subscription group and level (StoreKit 2, iOS/Store.swift). Pairing is free; the remote screen is behind the paywall.
- CI (.github/workflows/build.yml) on every push: Windows tests + zip, Mac/iPhone compile on GitHub's Xcode, Mac protocol tests, Mac dmg. Download builds from Actions > Build > Artifacts.
- Mac + iPhone apps: ported to v2. **Compile cleanly in CI (Xcode 26.6) and Mac vector tests pass** (fold APIs compiled out there: SDK < 27.1). Not yet run on a device. Next: first build on the Mac, fix compile errors, run ⌘U (DeskportTests must pass the shared vectors).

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
- [x] iPad mouse/trackpad: hover moves the computer pointer, click-drag, right-click, scroll (iPad pointer hidden over the screen)
- [ ] Configurable shortcuts and app launchers
- [ ] Home-screen widget / Live Activity: skipped for now (needs a widget extension target + App Group; Siri Shortcuts already reach Home Screen, Control Center and the Action button)
- [x] Computer sound on iPhone (Settings toggle, off by default): Mac ScreenCaptureKit audio, Windows WASAPI loopback, 16-bit PCM, ~150 ms latency cap
- [x] Local cursor overlay ("Smooth pointer", on by default): host streams pointer position/shape, phone draws and predicts it; follow-the-pointer when zoomed in
- [x] Clipboard sync both ways (auto from computer, PasteButton to computer)
- [x] Multiple saved computers (Mac and PC) with a picker
- [x] Windows host: tray app, FFmpeg capture (ddagrab, NVENC/QSV/AMF, else Media Foundation/OpenH264), SendInput, lock, keep awake
- [x] Tailscale-only listening option (Mac and PC)
- [x] Out of the box: Windows zip bundles LGPL FFmpeg + self-contained .NET; self-installs to %LocalAppData% (Start menu, run at login, Settings → Apps uninstall)
- [x] Mac: Move to Applications, Open at login (SMAppService), DMG script (scripts/package-mac.sh)
- [x] Away from home: guided Tailscale setup on Mac, PC and iPhone; hosts report current addresses in ServerInfo.hosts so no re-pairing
- [x] Subscription: StoreKit 2 paywall (7-day trial, $0.99/mo), restore, manage-subscription sheet, local Deskport.storekit for simulator testing; site has /terms and /privacy (App Review requirement)
- [ ] App Store Connect: Paid Apps agreement, tax/bank, create subscription group "Deskport Pro" + products deskport.pro.monthly ($0.99, 1-week free intro offer) and deskport.pro.yearly ($5.99, no offer), both at level 1
- [x] Windows lock screen + UAC prompts: opt-in tray toggle installs the DeskportSecure SYSTEM service (Program Files copy) that runs a helper on the secure desktop; tray hands video/input to it over an ACL-restricted pipe. UNTESTED on a real PC.
- [x] Wake-on-LAN (hosts report adapter MACs), 3-finger gestures (Spaces/Task View/desktop), F-keys row, scroll momentum + natural scrolling, Siri/Shortcuts actions (lock, sleep, wake, paste), Picture in Picture
- [x] Adaptive quality: AIMD bitrate on congestion (Mac live via VideoToolbox; Windows restarts FFmpeg on big moves)
- [x] File transfer both ways (≤4 GB): iPhone Photos/Files → Mac/PC Downloads/Deskport; Mac panel / PC tray → iPhone Files › Deskport › From Computer
- [x] Website (site/): static, Vercel root directory `site`; downloads redirect to a public releases repo (not created yet)

## Known risks
- Lock-screen password typing uses US-layout key codes. Other keyboard layouts may need a mapping.
- When frames are dropped and the screen then goes idle, the picture can stay stale until the screen changes. Fix: re-send the last frame on idle.
- iPhone Duo fold layouts use iOS 27.1 SDK APIs (GeometryProxy.reservedRegions(kind: .division)), learned from third-party sample code, not Apple docs. Gated by DESKPORT_FOLD_APIS in project.yml; remove it if Xcode < 27.1. Untested on Duo hardware/simulator.
- Swift compiles (CI) but hasn't run on a device; Windows host unverified until run on a PC.
- Bundled FFmpeg is BtbN's rolling "latest" LGPL build (checksum-verified, not pinned); h264_mf/openh264 fallbacks untested on real hardware.
- Mac app isn't notarized without the paid program: other people's Macs need right-click → Open once.
- Name: Deskport (renamed from Tether 2026-12-13; Tether clashed with the USDT brand, Remotable is a RealVNC trademark). Quick web check found no app or software named Deskport; user still to confirm on USPTO and buy the domain.
- Website images are rendered mockups, not real screenshots.
- Off-network needs Tailscale installed on both ends (by design: no Deskport relay server).
- With a free Apple ID, the iPhone build expires every 7 days.
- Subscription App Review: guideline 3.1.2 wants ongoing value; ship updates regularly. Terms/Privacy links point at https://deskport.app/... and support@deskport.app: domain not bought yet; change the URLs in iOS/Store.swift and the site if the domain differs.
- Bundle A/B/C features (clipboard → secure desktop) compile in CI but none has run on a device yet. Highest risk: Windows secure-desktop service (CreateProcessAsUser/ddagrab as SYSTEM on Winlogon), WASAPI loopback interop, Wake-on-LAN broadcast (may need Apple's multicast entitlement on iPhone).
- File transfer has no resume; a dropped connection deletes the partial file.
- StoreKit code is uncompiled; test the purchase flow in the simulator with the Deskport.storekit scheme config before TestFlight.

## Parked ideas
- Play while you work (2026-12-14): stream a game to the phone from a separate VM/session on the same PC while someone works at the desk. Blocked by GPU sharing (Hyper-V GPU-P / Easy-GPU-PV), input focus, anti-cheat refusing VMs, upkeep. Revisit after launch; first step is a manual Easy-GPU-PV + Sunshine test.

## Handoff log
- 2026-12-13: Initial scaffold of both apps, protocol, docs. Next: first Xcode build on the user's Mac, fix compile errors, test LAN pairing, then Tailscale.
- 2026-12-13: User dropped the Apple Watch app. Added UI mockups in docs/preview (HTML, not a real build).
- 2026-12-13: Repo moved to github.com/hextechgb/maccess (private). Planned next: protocol v2 (per-device TLS 1.3 keys, platform-neutral HID key codes, multiple paired computers) to enable a Windows host app; then first Mac build.
- 2026-12-13: Protocol v2 + Windows host (branch claude/protocol-v2-windows). C# core and tests pass, vectors independently verified with Python. Swift Mac/iOS ported to v2 (multi-computer, Secure Enclave device key, pairing window, device list, Tailscale-only, connect notification, OS-aware shortcuts). Next: build in Xcode on the Mac and fix errors; run Deskport.exe on the PC; pair phone with both.
- 2026-12-13: UI restyle to match docs/preview/deskport-preview-v2.png; iPhone Duo laptop/book layouts and on-screen laptop keyboard (iOS/LaptopKeyboard.swift, FoldSupport.swift, RemoteChrome.swift). Remote and pairing force dark mode. Still uncompiled. Next: Xcode build, run on iPhone Duo simulator (fold it) to check the tabletop layout.
- 2026-12-13: Out-of-the-box install. Windows: package.sh bundles checksum-verified LGPL FFmpeg + self-contained exe (119 MB zip); first run offers Install (per-user, no admin), tray Uninstall + Settings → Apps entry; encoder fallback h264_mf/openh264; address changes re-sent to phone. Mac: AppSetup.swift (move to Applications, open at login, Tailscale setup tile); scripts/package-mac.sh → DMG. iOS: Away From Home settings section; saves hosts from ServerInfo.hosts (optional new field, PROTOCOL.md updated). Windows builds, 34 tests pass; Swift still uncompiled.
- 2026-12-13: Website in site/ (static HTML/CSS, CSP with no scripts, OG image, vercel.json redirects /download/mac and /download/windows to github.com/mickeycap/deskport-releases latest release). Next: user creates the Vercel project (root dir site) and the public releases repo; upload zip/dmg as a release.
- 2026-12-13: Repo transferred hextechgb/maccess -> mickeycap/maccess (Vercel login is mickeycap). Website (site/ only) copied to main so Vercel can deploy it; apps stay on claude/protocol-v2-windows. Update remotes: git remote set-url origin https://github.com/mickeycap/maccess.git
- 2026-12-13: Renamed the product Tether -> Deskport everywhere (apps, targets DeskportMac/DeskportPhone/DeskportTests, Windows projects, Bonjour _deskport._tcp, URL scheme deskport://, Keychain/registry names, site, docs). Protocol labels now deskport-v2/* and handshake magic DKP2; vectors regenerated independently in Python and matched by C# (34 tests pass). Repo still named maccess (user can rename it to deskport on GitHub).
- 2026-12-13: GitHub repo renamed mickeycap/maccess -> mickeycap/deskport. Remote: git remote set-url origin https://github.com/mickeycap/deskport.git . PC copy cloned at C:\Users\nurse\deskport.
- 2026-12-14: Pricing: 7-day free trial then $0.99/month, iPhone only (hosts stay free). Added iOS/Store.swift (StoreKit 2 + PaywallView), gating in RootView (AppModel.locked keeps the connection closed after pairing until subscribed), Settings › Subscription, iOS/Deskport.storekit wired in project.yml. Site: pricing copy, FAQ "What does it cost?", OG image, /terms and /privacy. Next: App Store Connect setup (see checklist), buy deskport.app, test purchase flow in simulator.
- 2026-12-14: Added GitHub Actions build. Run 2 green: iPhone BUILD SUCCEEDED, Mac TEST SUCCEEDED, Windows zip + Mac dmg as artifacts. Cloud sessions can't create releases (403) or download artifacts (blob host blocked); the user downloads from the Actions page. Next: user runs the Windows zip, Vercel deploy, device test on Mac/iPhone.
- 2026-12-14: FIRST END-TO-END TEST PASSED: iPhone (Xcode build, team JCapupusHoldings LLC) paired with the Windows host over Wi-Fi, live screen + control at ~7 ms. Fixed paywall staying up after the trial purchase (trust verified purchase immediately; DEBUG-only Skip). Screen size: landscape is now full screen with a floating toolbar; portrait has Fill (taller, pan) and Full screen buttons.
- 2026-12-14: Added all competitor features in order, one commit each, CI green on every one (iOS build, Mac tests incl. new RateController/FileTransfer tests, Windows 49 tests + zip): A1 clipboard sync, A2 Wake-on-LAN, A3 gestures, A4 F-keys, A5 scroll momentum, A6 Siri Shortcuts, B1 Picture in Picture, B2 local cursor overlay, B3 adaptive quality, B4 follow-the-pointer zoom, B5 file transfer, C1 computer sound, C2 iPad pointer, C3 Windows lock screen/UAC service. Protocol stays v2 (new optional kinds 50/60/61/70-73/80 and control commands localCursor/audio, documented in docs/PROTOCOL.md). New Swift files: iOS needs `./setup.sh` again and the team re-picked. Next: device-test each feature on iPhone + PC + Mac; widget/Live Activity deferred.
- 2026-12-14: User confirmed the new build works on device ("works well, a few minor things", details pending). Website redesigned (dark, tech look: spec strip, 3-step how-it-works, bento feature grid with all new features, single pricing card, repeated CTAs; still static, no JS, CSP intact). Synced site/ to main for Vercel. iPhone CTA still "Coming soon": swap in the App Store link at launch.
- 2026-12-14: Washed-out picture fix + VoidLink-style menu (commit a53ca5d, CI green). Colors: iPhone VideoSink re-tags the format as BT.709 primaries/matrix, video range, sRGB transfer; Mac SCStream colorMatrix + VideoToolbox color keys = BT.709; Windows FFmpeg scale out_color_matrix=bt709:out_range=tv, -colorspace flags, and h264_metadata VUI (verified with ffprobe). Full screen now shows a floating command orb (iOS/CommandOrb.swift): drag, snaps to an edge, fades after 3 s, ring = latency; tap opens a glass panel with every control (keyboard, trackpad, dictate, paste, shortcuts, files, power, sound, PiP, stats, settings, pointer/exit) plus the quality picker. Optional stats HUD (fps, ms, Mb/s, resolution) from RemoteClient.stats. Settings: "Floating menu button in full screen" (off = old bar), "Show stream stats". Couldn't open VoidLink's App Store page from the cloud (host blocked), so the design is our own take on a Moonlight-fork style orb + panel. Next: user checks colors on Mac and PC hosts, feedback on the orb; possible extras: custom on-screen button layouts, gesture to open the panel.
- 2026-12-14: Added the yearly plan: $5.99/year (deskport.pro.yearly, no trial) next to $0.99/month with the 7-day trial (default on the paywall). Paywall has two plan cards with a live "SAVE x%" badge; entitlement, Shortcuts check and Settings accept either product; Deskport.storekit has both. Site pricing card, hero, specs, FAQ, terms and meta updated. Next: create deskport.pro.yearly in App Store Connect.
- 2026-12-14: Keyboard fix (7b0442c, CI green). Cause: the on-screen keyboard shrank the layout space, so the open iPhone Duo (wide portrait) flipped into landscape full screen under the keyboard. Now the layout ignores the keyboard safe area and a new `.typing` layout (portrait, keyboard > 120 pt) puts the screen above the keys with modifiers + shortcut chips and a hide-keyboard button. Status bar hidden on the remote so the picture gets that strip. Open question to the user: auto-fit the computer's resolution to the phone (Mac virtual display vs switching the real monitor mode; Windows needs a virtual display driver or a mode switch).
- 2026-12-14: Fit-to-phone resolution + Fit/Fill (d75fbce, CI green, 53 Windows tests). Opt-in iPhone setting "Fit the computer's screen to this phone" (confirmation alert, default off) sends control fitDisplay(enabled, longSide) after hello; host picks a same-aspect lower mode near 1.4x the phone's long side (1024-1600 pt), temporary (Mac .forSession / Windows CDS_FULLSCREEN), restored on disconnect or toggle off, notification on the host. Logic: Mac/DisplayFitter.swift, windows Deskport.Core/DisplayFit.cs (tested) + Deskport.Windows/DisplayFitter.cs. Fit/Fill one-tap toggle in the floating bar and command panel (landscape fill new). Untested on devices: Windows per-resolution DPI may change with the mode; multi-monitor arrangement after a mode change.
- 2026-12-16: Cloud work moves to a new session started from mickeycap/deskport (the old session was grouped under the pre-rename repo hextechgb/maccess). All work is pushed: apps on claude/protocol-v2-windows, site on main (Vercel). Push straight to https://github.com/mickeycap/deskport. Open items for the user: turn off Vercel Deployment Protection; App Store Connect products deskport.pro.monthly + deskport.pro.yearly; device-test the color fix, command orb, typing layout, fit-to-phone resolution and Fit/Fill on Mac and PC; send the "few minor things".
