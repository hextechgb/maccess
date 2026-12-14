# Deskport protocol v2

The source of truth for every implementation: Swift (iPhone/iPad and Mac) and C# (Windows).
Change it here first, then bump `protocolVersion` and update every side in the same commit.

## Goals
- Only paired devices can connect, and each device has its own key, so one device can be revoked without re-pairing the rest.
- Forward secrecy: recording traffic today and stealing a key later doesn't decrypt it.
- No TLS-PSK, no certificates, no server. Built from primitives that both CryptoKit and .NET have:
  P-256 ECDSA, P-256 ECDH, HKDF-SHA256, AES-256-GCM.

## Keys
- **Host static key**: P-256 signing key, created once on the computer. Its public key goes in the pairing QR code.
- **Device static key**: P-256 signing key, created once on the phone (in the Secure Enclave when available).
- **Ephemeral keys**: a fresh P-256 key-agreement key per connection on each side.
- Public keys are always sent as 65-byte uncompressed X9.63 (`0x04 || X || Y`).
- Signatures are ECDSA P-256 over SHA-256, 64 bytes raw `r || s` (CryptoKit `rawRepresentation` / .NET `IeeeP1363FixedFieldConcatenation`).
- Device id = lowercase hex of the first 16 bytes of `SHA256(device static public key)`.

## Pairing code (QR)
`deskport://pair?d=<base64url(JSON)>`:
```json
{ "v": 2, "id": "<host id>", "name": "Office PC", "os": "windows",
  "port": 52700, "hostKey": "<base64 65-byte public key>",
  "token": "<base64 16 random bytes>", "hosts": ["192.168.1.20", "100.88.1.4"] }
```
The token is single-use and valid only while the host's **pairing window** is open (2 minutes after "Pair new device").
The QR code isn't shown at any other time.

## Transport
TCP, port 52700. Every frame is `[UInt32 big-endian length][body]`. Frames over 64 MiB are a protocol error.

### Handshake (plaintext frames)
1. **ClientHello**, from phone to host, 166 bytes:
   `"DKP2"(4) || deviceStaticPub(65) || deviceEphPub(65) || deviceNonce(32)`
2. **ServerHello**, from host to phone, 161 bytes:
   `hostEphPub(65) || hostNonce(32) || hostSig(64)`
   - `th1 = SHA256("deskport-v2/server" || ClientHello || hostStaticPub || hostEphPub || hostNonce)`
   - `hostSig = Sign(hostStatic, th1)`
3. The phone verifies `hostSig` with the host public key from the pairing code. If it fails, the phone disconnects.
4. **ClientFinish**, from phone to host, 64 bytes: `deviceSig = Sign(deviceStatic, th2)`
   - `th2 = SHA256("deskport-v2/client" || th1 || hostSig)`
5. The host verifies `deviceSig` with `deviceStaticPub`.
6. Both sides derive keys:
   - `ikm = ECDH(deviceEph, hostEph)`, the raw 32-byte X coordinate
   - `okm = HKDF-SHA256(ikm, salt: th2, info: "deskport-v2/keys", 64 bytes)`
   - `phoneToHostKey = okm[0..<32]`, `hostToPhoneKey = okm[32..<64]`

All string labels are UTF-8 with no terminator.

### Encrypted records
Every frame after the handshake: `AES-256-GCM(key, nonce, plaintext)` → `ciphertext || tag(16)`, with no AAD.
- `nonce = 0x00000000 || UInt64 big-endian counter`. The counter starts at 0 in each direction and increases by 1 per record.
- A record that fails to decrypt ends the connection.
- `plaintext = [UInt8 kind][payload]`.

### Authorization
The phone's first record is either `hello` (an already-paired device) or `pair`.
- **Known device** (its id is in the host's paired list): `hello` → session starts.
- **Unknown device**: only `pair` with the current, unexpired token is accepted. The host stores
  `{id, name, publicKey}`, closes the pairing window, replies `pairResult {ok: true}`, and the session starts.
- **Anything else**: the host sends `error` and closes.

## Message kinds
| Kind | Value | Direction | Payload |
|---|---|---|---|
| hello | 1 | phone→host | JSON `{"protocolVersion":2,"deviceName":"…"}` |
| serverInfo | 2 | host→phone | JSON ServerInfo |
| pair | 3 | phone→host | JSON `{"token":"<base64>","deviceName":"…"}` |
| pairResult | 4 | host→phone | JSON `{"ok":true,"message":null}` |
| error | 5 | host→phone | JSON `{"message":"…"}` |
| videoFormat | 10 | host→phone | H.264 parameter sets, each `[UInt16 BE len][bytes]` (SPS then PPS) |
| videoFrame | 11 | host→phone | `[UInt8 flags (bit0 = keyframe)][Int64 BE pts µs][AVCC: 4-byte BE length-prefixed NAL units]` |
| input | 20 | phone→host | JSON InputEvent |
| control | 30 | phone→host | JSON ControlCommand |
| ping | 40 | phone→host | 8 bytes, echoed back |
| pong | 41 | host→phone | the ping's payload |
| clipboard | 50 | both | JSON `{"text":"…","paste":false}`. Host→phone when the computer's clipboard text changes; phone→host when the user taps paste (`paste: true` = also press ⌘V / Ctrl+V). Text over 1,000,000 UTF-16 units is dropped. |
| cursor | 60 | host→phone | JSON `{"x":0.5,"y":0.5,"visible":true,"w":1512,"h":982}`, ~60 Hz while local cursor is on, only when it changes. x/y are 0…1 across the shared display; w/h are that display's size in pointerMove units (points), so the phone can predict relative moves. |
| cursorShape | 61 | host→phone | JSON `{"png":"<base64>","width":17,"height":23,"hotX":4,"hotY":4}` when the pointer image changes. Sizes in points. |
| fileOffer | 70 | both | JSON `{"id":7,"name":"photo.jpg","size":123456}` starts a file. The receiver keeps only the bare name (no paths, no leading dots) and refuses over 4 GB. |
| fileChunk | 71 | both | Binary `[UInt32 id, big-endian][bytes]`, up to 128 KiB each, in order. The sender waits while its send queue is backed up so video and input stay responsive. |
| fileEnd | 72 | both | JSON `{"id":7}`. The receiver checks the size and saves the file (Mac: ~/Downloads/Deskport, Windows: Downloads\Deskport, iPhone: Files › Deskport › From Computer; `name 2.ext` if taken). |
| fileResult | 73 | receiver→sender | JSON `{"id":7,"ok":true,"message":"photo.jpg"}` (saved name) or `ok:false` with the reason; on `ok:false` mid-transfer the sender stops. Half-received files are deleted when the connection drops. |
| audio | 80 | host→phone | Binary `[UInt8 1][UInt8 channels][UInt32 sample rate, big-endian][Int16 little-endian samples, interleaved]`, ~10–20 ms each, only after control `audio(enabled: true)`. Mac: ScreenCaptureKit audio; Windows: WASAPI loopback of the default output. Nothing is sent while the computer is silent (Windows) or only silence (Mac). |

Message kinds added after v2 shipped are optional: every side ignores kinds it doesn't know, so `protocolVersion` stays 2.

### ServerInfo
```json
{ "macName": "Office PC", "os": "windows",
  "displays": [{"id": 0, "name": "Display 1", "width": 2560, "height": 1440}],
  "activeDisplayID": 0, "inputAllowed": true, "quality": "balanced",
  "hosts": ["192.168.1.20", "100.101.102.103"] }
```
`macs` (optional) lists the MAC addresses (`"aa:bb:cc:dd:ee:ff"`) of the host's LAN adapters; the phone saves them and can send a Wake-on-LAN magic packet (UDP 9 and 7) when the computer is asleep.
`hosts` (optional) lists the host's current addresses. The phone merges them into the saved computer, so adding Tailscale later needs no re-pairing.
`os` is `"macos"` or `"windows"`. The phone shows ⌘/⌥ keys and Mac shortcuts for one, and Ctrl/Alt/Win keys and Windows shortcuts for the other.

### InputEvent (one key per object, like Swift's synthesized Codable)
```
{"pointerMove":{"dx":1.5,"dy":-2}}        relative, in points
{"pointerAbsolute":{"x":0.5,"y":0.25}}    normalized 0…1 on the shared display
{"mouseDown":{"button":"left"}}           left | right | middle
{"mouseUp":{"button":"left"}}
{"click":{"button":"left","count":2,"modifiers":1}}
{"scroll":{"dx":0,"dy":12}}               pixels; +dy reveals content above
{"key":{"hid":4,"down":true}}             USB HID usage id (page 7)
{"keyPress":{"hid":6,"modifiers":1}}      press + release with modifiers held
{"text":{"string":"hello"}}
{"releaseAll":{}}
{"zoom":{"delta":1}}                      pinch: +1 in, -1 out (⌘= / ⌘- on Mac, Ctrl+wheel notch on Windows)
```
Modifier bits: `1` = command (⌘ on Mac, ⊞ Win on Windows), `2` = option/Alt, `4` = control, `8` = shift, `16` = fn.

### ControlCommand
```
{"selectDisplay":{"id":0}}   {"setQuality":{"quality":"sharp"}}   {"requestKeyframe":{}}
{"sleepDisplay":{}}   {"wake":{}}   {"lock":{}}   {"unlock":{"password":"…"}}
{"localCursor":{"enabled":true}}   {"audio":{"enabled":true}}   {"fitDisplay":{"enabled":true,"longSide":932}}
```
Quality values: `saver`, `balanced`, `sharp`, `native`.

`localCursor`: the phone sends it right after `hello`. When enabled the host leaves the pointer out of the video and sends `cursor`/`cursorShape` instead; the setting resets to off for every new session.

`fitDisplay` (opt-in on the phone, sent after `hello` and when toggled): the host switches the streamed display to a lower mode of the same shape whose logical width is closest to clamp(1.4 × longSide, 1024, 1600) points, never higher than now, then restarts the stream. Temporary only (Mac: `.forSession`; Windows: `CDS_FULLSCREEN`), restored on `enabled:false` or disconnect.

## Host network options
- **All networks** (default): listen on every interface. Bonjour `_deskport._tcp` is advertised on Mac.
- **Tailscale only**: listen only on the host's 100.64.0.0/10 address, with no Bonjour.

## Test vectors
`windows/Deskport.Core.Tests/Vectors.cs` fixes every key and nonce and checks th1, th2, the derived keys and the first record's ciphertext.
The Swift side has to produce the same bytes.
