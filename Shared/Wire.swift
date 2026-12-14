import Foundation

// Protocol v2. The spec is docs/PROTOCOL.md; the C# implementation in windows/Deskport.Core is tested
// against fixed vectors (docs/protocol-v2-vectors.json) that SecureChannel.swift must also match.

enum Deskport {
    static let serviceType = "_deskport._tcp"
    static let defaultPort: UInt16 = 52_700
    static let protocolVersion = 2
    static let urlScheme = "deskport"
    static let maxFrame = 64 * 1024 * 1024
    /// Clipboard text longer than this (UTF-16 units) isn't synced.
    static let maxClipboardChars = 1_000_000
}

enum MessageKind: UInt8 {
    case hello = 1          // phone -> host: Hello
    case serverInfo = 2     // host -> phone: ServerInfo
    case pair = 3           // phone -> host: PairRequest
    case pairResult = 4     // host -> phone: PairResult
    case error = 5          // host -> phone: ErrorMessage
    case videoFormat = 10   // host -> phone: H.264 parameter sets, each [UInt16 len][bytes]
    case videoFrame = 11    // host -> phone: [UInt8 flags][Int64 pts µs][AVCC NAL units]
    case input = 20         // phone -> host: InputEvent
    case control = 30       // phone -> host: ControlCommand
    case ping = 40          // phone -> host: 8 bytes
    case pong = 41          // host -> phone: echo
    case clipboard = 50     // either way: ClipboardMessage
    case cursor = 60        // host -> phone: CursorPosition (only after control localCursor(enabled: true))
    case cursorShape = 61   // host -> phone: CursorShape, when the pointer's look changes
    case fileOffer = 70     // either way: FileOffer, then chunks, then fileEnd
    case fileChunk = 71     // either way: [UInt32 id, big-endian][bytes]
    case fileEnd = 72       // either way: FileEnd
    case fileResult = 73    // receiver -> sender: FileResult (saved, or refused/failed: stop sending)
    case audio = 80         // host -> phone: AudioPacket (only after control audio(enabled: true))
}

/// The computer's sound: 16-bit little-endian PCM, interleaved.
/// Wire: [UInt8 format = 1][UInt8 channels][UInt32 sample rate, big-endian][Int16 LE samples…]
enum AudioPacket {
    static let pcm16: UInt8 = 1

    static func encode(channels: Int, sampleRate: Int, samples: UnsafeBufferPointer<Int16>) -> Data {
        var out = Data(capacity: 6 + samples.count * 2)
        out.append(pcm16)
        out.append(UInt8(channels))
        withUnsafeBytes(of: UInt32(sampleRate).bigEndian) { out.append(contentsOf: $0) }
        for s in samples { withUnsafeBytes(of: s.littleEndian) { out.append(contentsOf: $0) } }
        return out
    }

    /// (channels, sample rate, little-endian Int16 bytes)
    static func decode(_ data: Data) -> (channels: Int, sampleRate: Int, pcm: Data)? {
        guard data.count >= 6, data[data.startIndex] == pcm16 else { return nil }
        let channels = Int(data[data.startIndex + 1])
        let rate = data[(data.startIndex + 2)..<(data.startIndex + 6)].reduce(0) { $0 << 8 | Int($1) }
        let pcm = data.dropFirst(6)
        guard (1...8).contains(channels), (8_000...192_000).contains(rate), pcm.count % (2 * channels) == 0 else { return nil }
        return (channels, rate, pcm)
    }
}

/// Where the pointer is on the shared display, so the phone can draw it itself (no video lag).
struct CursorPosition: Codable, Equatable {
    var x: Double           // 0…1 across the shared display
    var y: Double
    var visible: Bool
    /// The display's size in the units pointerMove uses (points), so the phone can predict relative moves.
    var w: Double
    var h: Double
}

/// The pointer's current image. `hotX`/`hotY` and `width`/`height` are in the same units as `w`/`h` above.
struct CursorShape: Codable, Equatable {
    var png: String         // base64 PNG
    var width: Double
    var height: Double
    var hotX: Double
    var hotY: Double
}

/// Clipboard text. `paste` (phone -> host only): paste it right away with ⌘V / Ctrl+V.
struct ClipboardMessage: Codable, Equatable {
    var text: String
    var paste: Bool = false

    init(text: String, paste: Bool = false) { self.text = text; self.paste = paste }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try c.decode(String.self, forKey: .text)
        paste = try c.decodeIfPresent(Bool.self, forKey: .paste) ?? false
    }
}

struct Hello: Codable {
    var protocolVersion: Int
    var deviceName: String
}

struct PairRequest: Codable {
    var token: String       // base64, from the pairing code
    var deviceName: String
}

struct PairResult: Codable {
    var ok: Bool
    var message: String?
}

struct ErrorMessage: Codable {
    var message: String
}

struct DisplayInfo: Codable, Hashable, Identifiable {
    var id: UInt32
    var name: String
    var width: Int
    var height: Int
}

enum HostOS: String, Codable {
    case macos, windows
}

struct ServerInfo: Codable {
    var macName: String
    var os: HostOS
    var displays: [DisplayInfo]
    var activeDisplayID: UInt32
    var inputAllowed: Bool
    var quality: StreamQuality
    /// The host's current LAN and Tailscale addresses. The phone saves them, so a computer that
    /// gains Tailscale after pairing is reachable away from home without pairing again.
    var hosts: [String]? = nil
    /// Hardware (MAC) addresses of the host's LAN adapters, "aa:bb:cc:dd:ee:ff", for Wake-on-LAN.
    var macs: [String]? = nil
}

enum StreamQuality: String, Codable, CaseIterable, Identifiable {
    case saver, balanced, sharp, native
    var id: String { rawValue }

    var label: String {
        switch self {
        case .saver: return "Data saver"
        case .balanced: return "Balanced"
        case .sharp: return "Sharp"
        case .native: return "Native"
        }
    }
    var maxDimension: Int {
        switch self {
        case .saver: return 1280
        case .balanced: return 1920
        case .sharp: return 2560
        case .native: return 3456
        }
    }
    var fps: Int { self == .saver ? 30 : 60 }
    var bitrate: Int {
        switch self {
        case .saver: return 2_500_000
        case .balanced: return 8_000_000
        case .sharp: return 14_000_000
        case .native: return 24_000_000
        }
    }
}

enum MouseButton: String, Codable { case left, right, middle }

struct Modifiers: OptionSet, Codable, Hashable {
    let rawValue: UInt8
    static let command = Modifiers(rawValue: 1 << 0)   // ⌘ on Mac, Win key on Windows
    static let option  = Modifiers(rawValue: 1 << 1)   // ⌥ / Alt
    static let control = Modifiers(rawValue: 1 << 2)
    static let shift   = Modifiers(rawValue: 1 << 3)
    static let function = Modifiers(rawValue: 1 << 4)
}

/// JSON is Swift's synthesized Codable: {"caseName":{"label":value,...}}. Keep every associated value labeled.
enum InputEvent: Codable, Equatable {
    case pointerMove(dx: Double, dy: Double)
    case pointerAbsolute(x: Double, y: Double)
    case mouseDown(button: MouseButton)
    case mouseUp(button: MouseButton)
    case click(button: MouseButton, count: Int, modifiers: Modifiers)
    case scroll(dx: Double, dy: Double)
    /// `hid` is a USB HID keyboard usage id (page 7): platform-neutral.
    case key(hid: UInt16, down: Bool)
    case keyPress(hid: UInt16, modifiers: Modifiers)
    case text(string: String)
    case releaseAll
    /// Pinch on the trackpad: +1 zoom in, -1 zoom out (⌘= / ⌘- on Mac, Ctrl+wheel on Windows).
    case zoom(delta: Int)
}

enum ControlCommand: Codable {
    case selectDisplay(id: UInt32)
    case setQuality(quality: StreamQuality)
    case requestKeyframe
    case sleepDisplay
    case wake
    case lock
    case unlock(password: String)
    /// The phone draws the pointer: the host leaves it out of the video and sends cursor messages.
    case localCursor(enabled: Bool)
    /// Play the computer's sound on the phone.
    case audio(enabled: Bool)
    /// Opt-in: switch the streamed display to a lower resolution so text is readable on the phone, until
    /// this is sent with enabled false or the phone disconnects. `longSide` is the phone screen's long side in points.
    case fitDisplay(enabled: Bool, longSide: Int)
}

// MARK: - Pairing code

/// Shown as a QR code by the computer for 2 minutes. The token is single use.
struct PairingInfo: Codable, Equatable, Identifiable {
    var v: Int = 2
    var id: String          // host id
    var name: String        // computer name (also the Bonjour name on Mac)
    var os: HostOS
    var port: UInt16
    var hostKey: String     // base64 65-byte P-256 public key
    var token: String       // base64 16 bytes
    var hosts: [String]     // LAN and Tailscale IPv4 addresses

    var hostKeyData: Data? { Data(base64Encoded: hostKey) }

    func url() -> URL? {
        guard let json = try? JSONEncoder().encode(self) else { return nil }
        var comps = URLComponents()
        comps.scheme = Deskport.urlScheme
        comps.host = "pair"
        comps.queryItems = [URLQueryItem(name: "d", value: json.base64URLEncoded())]
        return comps.url
    }

    /// Accepts a deskport://pair?d=... URL, or the raw JSON.
    static func parse(_ string: String) -> PairingInfo? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        if let comps = URLComponents(string: trimmed), comps.scheme == Deskport.urlScheme,
           let d = comps.queryItems?.first(where: { $0.name == "d" })?.value,
           let data = Data(base64URLEncoded: d) {
            return validated(try? JSONDecoder().decode(PairingInfo.self, from: data))
        }
        return validated(try? JSONDecoder().decode(PairingInfo.self, from: Data(trimmed.utf8)))
    }

    private static func validated(_ info: PairingInfo?) -> PairingInfo? {
        guard let info, info.v == 2, info.hostKeyData?.count == 65 else { return nil }
        return info
    }
}

extension Data {
    func base64URLEncoded() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
    init?(base64URLEncoded s: String) {
        var b = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b.count % 4 != 0 { b += "=" }
        self.init(base64Encoded: b)
    }
}

enum JSON {
    static func encode<T: Encodable>(_ value: T) -> Data { (try? JSONEncoder().encode(value)) ?? Data() }
    static func decode<T: Decodable>(_ type: T.Type, _ data: Data) -> T? { try? JSONDecoder().decode(type, from: data) }
}
