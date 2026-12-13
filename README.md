# Tether

Control your Mac from your iPhone or iPad: live screen, trackpad, full keyboard, dictation,
wake/lock/unlock. Direct encrypted connection on your Wi-Fi, or anywhere through your own
Tailscale or VPN. No server, no account, no subscription.

Two native apps in one Xcode project:

| Target | Platform | What it does |
|---|---|---|
| `TetherMac` | macOS 14+ (menu bar) | Captures the screen, encodes H.264, injects mouse/keyboard, power control |
| `TetherPhone` | iOS / iPadOS 17+ | Shows the screen, trackpad, keyboard, shortcuts, dictation, unlock |

## Build it (free, no paid developer account)

You need a Mac with Xcode installed and a free Apple ID.

1. Run the setup script. It installs XcodeGen with Homebrew and opens the project.
   ```bash
   ./setup.sh
   ```
2. In `project.yml`, change `BUNDLE_PREFIX` from `com.example.tether` to something unique, e.g. `com.yourname.tether`, then run `xcodegen generate` again.
3. In Xcode: Settings → Accounts → add your Apple ID. For **both** targets, open Signing & Capabilities and pick your **Personal Team**.
4. Run **TetherMac** on your Mac. A display icon appears in the menu bar. Allow **Screen Recording** and **Accessibility** when asked. After granting Screen Recording, quit and relaunch it.
5. Plug in your iPhone, choose it as the run destination, and run **TetherPhone**. On the phone, trust your developer certificate (Settings → General → VPN & Device Management), and turn on Developer Mode if asked.
6. In the phone app, tap **Scan pairing code** and scan the QR code in the Mac menu. You can also scan it with the iPhone Camera app.

**Free-account limits:** the iPhone app stops launching after 7 days. Re-run it from Xcode to renew it. The Mac app keeps working.

**macOS permissions after rebuilds:** if control stops working after a rebuild, remove Tether from System Settings → Privacy & Security → Accessibility, then add it again. Signing with the same Personal Team every time keeps this from happening often.

## Use it away from home

1. Install Tailscale (free for personal use) on the Mac and the phone, and sign in to the same account on both.
2. Re-open the Tether menu on the Mac. Its Tailscale address (100.x.x.x) is now in the QR code.
3. Scan the code again once. From then on the phone tries Bonjour, your LAN address and your Tailscale address at the same time, and uses whichever connects first.

## How it works

```
Mac (TetherMac)                                   iPhone/iPad (TetherPhone)
ScreenCaptureKit ─▶ VideoToolbox H.264 ─┐        ┌─▶ AVSampleBufferDisplayLayer (HW decode)
                                        │ TLS-PSK│
CGEvent injection ◀─ InputEvent JSON ◀──┤ over   ├─◀ trackpad / keys / hardware keyboard
IOKit power, ⌃⌘Q lock, password typing ◀┘ TCP    └─◀ dictation (on-device), Face ID unlock
```

- **Transport:** `Network.framework`, with TLS that uses a pre-shared key. A 32-byte secret is created on the Mac and shared once through the QR code. A device without it can't complete the handshake. Every message is length-prefixed (`Shared/Wire.swift`).
- **Video:** the stream is captured at up to 60 fps, scaled to the chosen quality and encoded with low-latency rate control. Frames are dropped *before* encoding when the network falls behind, so the stream never breaks.
- **Input:** `pointerMove` events are relative and accelerated like a Mac trackpad. `pointerAbsolute` is used when you tap the picture. Hardware keys arrive as raw key codes, so every shortcut works. All held keys and buttons are released when the connection drops.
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
Shared/   Wire protocol, TLS-PSK, framing, key codes, Keychain   (compiled into both apps)
Mac/      Menu bar app: server, capture+encode, input, power, permissions
iOS/      Remote app: client, decoder, screen, trackpad, keyboard, pairing, dictation, unlock
```

See `STATUS.md` for what's done and what's next.
