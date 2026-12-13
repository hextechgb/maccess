# Deskport

Control your Mac or Windows PC from your iPhone or iPad: live screen, trackpad, full keyboard, dictation,
wake/lock/unlock. Direct encrypted connection on your Wi-Fi, or anywhere through your own
Tailscale or VPN. No server, no account, no subscription.

| App | Platform | What it does |
|---|---|---|
| `DeskportMac` | macOS 14+ (menu bar) | Captures the screen, encodes H.264, injects mouse/keyboard, power control |
| `DeskportPhone` | iOS / iPadOS 17+ | Shows the screen, trackpad, keyboard, shortcuts, dictation, unlock. Saves several computers. |
| `windows/Deskport.Windows` | Windows 10/11 (tray) | Same host role on a PC: bundled FFmpeg capture + GPU H.264, SendInput, lock, keep awake |

The Mac and iPhone apps are one Xcode project. The Windows host is a .NET 8 solution in `windows/`. The website is in `site/` (see `site/README.md` for Vercel).

## Windows host

Works out of the box: nothing else to install (no .NET, no FFmpeg).

1. Unzip `Deskport-Windows-x64.zip` and double-click `Deskport.exe`. Choose **Install**: it copies itself to `%LocalAppData%\Programs\Deskport`, adds a Start menu entry, starts with Windows and appears in Settings → Apps (uninstall there or from the tray menu). No admin rights. Choose **No** to run it from the folder instead.
2. Allow it through the Windows Firewall on **Private** networks when asked. It sits in the tray.
3. Tray menu → **Pair new device…**, scan the code with the iPhone app.
4. Away from home: tray menu → **Set up away-from-home access…** installs Tailscale (via winget) and opens it to sign in.

Build the zip yourself (Linux, macOS or Windows with the .NET 8 SDK): `./windows/package.sh` → `windows/dist/Deskport-Windows-x64.zip`. It downloads the LGPL FFmpeg build from github.com/BtbN/FFmpeg-Builds, checks its SHA-256 against that release's list and bundles it with its license. Video uses the GPU encoder (NVIDIA, Intel, AMD), else Windows' built-in Media Foundation encoder.

To test without the phone: `dotnet run --project Deskport.TestClient -- pair "<pairing link>"`, then `... -- test`. It saves 5 s of video to `deskport-test.h264` and moves the mouse in a circle.

Not yet on Windows: unlocking the lock screen and controlling UAC prompts (both need a Windows service; planned).

## Build it (free, no paid developer account)

You need a Mac with Xcode installed and a free Apple ID.

1. Run the setup script. It installs XcodeGen with Homebrew and opens the project.
   ```bash
   ./setup.sh
   ```
2. In `project.yml`, change `BUNDLE_PREFIX` from `com.example.deskport` to something unique, e.g. `com.yourname.deskport`, then run `xcodegen generate` again.
3. In Xcode: Settings → Accounts → add your Apple ID. For **both** targets, open Signing & Capabilities and pick your **Personal Team**.
4. Run **DeskportMac** on your Mac. A display icon appears in the menu bar. Allow **Screen Recording** and **Accessibility** when asked. After granting Screen Recording, quit and relaunch it.
5. Plug in your iPhone, choose it as the run destination, and run **DeskportPhone**. On the phone, trust your developer certificate (Settings → General → VPN & Device Management), and turn on Developer Mode if asked.
6. In the phone app, tap **Scan pairing code** and scan the QR code in the Mac menu. You can also scan it with the iPhone Camera app.

**Package the Mac app:** `./scripts/package-mac.sh` builds `dist/Deskport-Mac.dmg` (drag to Applications). Add `TEAM=<your team ID>` to sign with your Personal Team. The app itself offers **Move to Applications** and an **Open at login** switch. Without a paid Developer ID it isn't notarized: on another Mac, open it the first time with right-click → Open (macOS 15+: System Settings → Privacy & Security → Open Anyway).

**Free-account limits:** the iPhone app stops launching after 7 days. Re-run it from Xcode to renew it. The Mac app keeps working.

**macOS permissions after rebuilds:** if control stops working after a rebuild, remove Deskport from System Settings → Privacy & Security → Accessibility, then add it again. Signing with the same Personal Team every time keeps this from happening often.

## Use it away from home

Deskport has no server of its own; away-from-home access uses Tailscale (free for personal use, peer-to-peer, end-to-end encrypted, no ports to open).

1. On the computer: **Away From Home → Set Up** (Mac panel) or **Set up away-from-home access…** (PC tray). It installs or opens Tailscale; sign in.
2. On the iPhone: Settings → **Away From Home → Get Tailscale for iPhone**, sign in to the same account, leave it on.
3. Connect once at home. The computer sends its Tailscale address to the phone automatically (no re-pairing). From then on the phone tries Bonjour, your LAN address and your Tailscale address at the same time, and uses whichever connects first.

## How it works

```
Mac (DeskportMac)                                   iPhone/iPad (DeskportPhone)
ScreenCaptureKit ─▶ VideoToolbox H.264 ─┐        ┌─▶ AVSampleBufferDisplayLayer (HW decode)
                                        │ v2     │
CGEvent injection ◀─ InputEvent JSON ◀──┤ over   ├─◀ trackpad / keys / hardware keyboard
IOKit power, ⌃⌘Q lock, password typing ◀┘ TCP    └─◀ dictation (on-device), Face ID unlock
```

- **Transport (protocol v2, `docs/PROTOCOL.md`):** each computer and each phone has its own P-256 identity key (on iPhone, in the Secure Enclave). The QR code carries the computer's public key and a one-time token valid for 2 minutes. Every connection runs a signed ephemeral ECDH handshake (forward secrecy), then AES-256-GCM records. The computer accepts only devices it has paired, and you can remove any device from the computer. Swift and C# are checked against the same test vectors (`docs/protocol-v2-vectors.json`).
- **Tailscale only:** an option on the Mac listens only on the Tailscale address and stops advertising on the local network.
- **Video:** the stream is captured at up to 60 fps, scaled to the chosen quality and encoded with low-latency rate control. Frames are dropped *before* encoding when the network falls behind, so the stream never breaks.
- **Input:** `pointerMove` events are relative and accelerated like a Mac trackpad. `pointerAbsolute` is used when you tap the picture. Hardware keys travel as USB HID usage codes, which each computer maps to its own keys, so every shortcut works on Mac and PC. All held keys and buttons are released when the connection drops.
- **Unlock:** your Mac password is stored in the iPhone Keychain and only released with Face ID. The Mac wakes and types it at the lock screen. This only works while you're logged in, not after a restart.

## Controls

| Where | Gesture | Result |
|---|---|---|
| Trackpad | 1 finger | Move pointer |
| | Tap / tap-tap | Click / double click |
| | 2-finger tap | Right click |
| | 2 fingers | Scroll |
| | Touch and hold, then move | Drag |
| Screen picture | Tap | Click at that spot |
| | Hold, then move | Drag or select at that spot |
| | 1 finger | Scroll the Mac (or pan the picture when zoomed) |
| | Pinch | Zoom the picture |
| Toolbar | ⌃ ⌥ ⇧ ⌘ | Hold the modifier for the next key or click |

To use the whole screen as a trackpad, go to Settings → Controls.

## Project layout

```
Shared/   Wire messages, v2 secure channel, key codes, Keychain   (compiled into both Apple apps)
Mac/      Menu bar app: server, identity + paired devices, capture+encode, input, power
iOS/      Remote app: client, device identity, decoder, screen, trackpad, keyboard, pairing, dictation, unlock
Tests/    Swift protocol tests (DeskportTests, run with ⌘U)
windows/  .NET 8: Deskport.Core (protocol, tested), Deskport.Windows (tray host), Deskport.TestClient
docs/     PROTOCOL.md, test vectors, UI mockups
```

See `STATUS.md` for what's done and what's next.
