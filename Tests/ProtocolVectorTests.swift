import XCTest
import CryptoKit

/// Proves the Swift implementation produces the same bytes as the C# one (and Python's `cryptography`).
/// Expected values: docs/protocol-v2-vectors.json.
final class ProtocolVectorTests: XCTestCase {
    private func scalar(_ label: String) -> Data { Data(SHA256.hash(data: Data(label.utf8))) }
    private func hex(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }

    private func expected() throws -> [String: String] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/protocol-v2-vectors.json")
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        return json["expected"] as! [String: String]
    }

    func testHandshakeAndFirstRecordMatchVectors() throws {
        let e = try expected()
        let deviceStatic = try P256.Signing.PrivateKey(rawRepresentation: scalar("deskport vector device static"))
        let deviceEph = try P256.KeyAgreement.PrivateKey(rawRepresentation: scalar("deskport vector device ephemeral"))
        let hostStatic = try P256.Signing.PrivateKey(rawRepresentation: scalar("deskport vector host static"))
        let hostEph = try P256.KeyAgreement.PrivateKey(rawRepresentation: scalar("deskport vector host ephemeral"))

        XCTAssertEqual(hex(deviceStatic.publicKeyX963), e["deviceStaticPub"])
        XCTAssertEqual(hex(hostStatic.publicKeyX963), e["hostStaticPub"])
        XCTAssertEqual(HandshakeMath.deviceID(deviceStatic.publicKeyX963), e["deviceId"])

        let clientHello = HandshakeMath.magic + deviceStatic.publicKeyX963 + deviceEph.publicKey.x963Representation + Data(repeating: 0x11, count: 32)
        let th1 = HandshakeMath.th1(clientHello: clientHello, hostStaticPub: hostStatic.publicKeyX963,
                                    hostEphPub: hostEph.publicKey.x963Representation, hostNonce: Data(repeating: 0x22, count: 32))
        XCTAssertEqual(hex(th1), e["th1"])
        let th2 = HandshakeMath.th2(th1: th1, hostSig: Data(repeating: 0x33, count: 64))
        XCTAssertEqual(hex(th2), e["th2"])

        let shared = try deviceEph.sharedSecretFromKeyAgreement(with: hostEph.publicKey)
        XCTAssertEqual(hex(shared.withUnsafeBytes { Data($0) }), e["shared"])
        let (p2h, h2p) = HandshakeMath.keys(shared: shared, th2: th2)
        XCTAssertEqual(hex(p2h.withUnsafeBytes { Data($0) }), e["phoneToHostKey"])
        XCTAssertEqual(hex(h2p.withUnsafeBytes { Data($0) }), e["hostToPhoneKey"])

        var plaintext = Data([MessageKind.input.rawValue])
        plaintext.append(JSON.encode(InputEvent.releaseAll))
        XCTAssertEqual(String(data: plaintext.dropFirst(), encoding: .utf8), "{\"releaseAll\":{}}")
        let box = try AES.GCM.seal(plaintext, using: p2h, nonce: HandshakeMath.nonce(0))
        XCTAssertEqual(hex(box.ciphertext + box.tag), e["firstRecord"])
    }

    func testJSONShapesMatchWindowsHost() throws {
        // Key order isn't guaranteed by JSONEncoder, so compare parsed objects.
        func same<T: Encodable>(_ v: T, _ json: String, file: StaticString = #filePath, line: UInt = #line) {
            let a = try! JSONSerialization.jsonObject(with: JSON.encode(v)) as! NSDictionary
            let b = try! JSONSerialization.jsonObject(with: Data(json.utf8)) as! NSDictionary
            XCTAssertEqual(a, b, file: file, line: line)
        }
        same(InputEvent.key(hid: 4, down: true), "{\"key\":{\"hid\":4,\"down\":true}}")
        same(InputEvent.text(string: "hi"), "{\"text\":{\"string\":\"hi\"}}")
        same(InputEvent.click(button: .left, count: 2, modifiers: [.command, .shift]),
             "{\"click\":{\"button\":\"left\",\"count\":2,\"modifiers\":9}}")
        same(ControlCommand.setQuality(quality: .sharp), "{\"setQuality\":{\"quality\":\"sharp\"}}")
        same(ControlCommand.requestKeyframe, "{\"requestKeyframe\":{}}")
        same(InputEvent.releaseAll, "{\"releaseAll\":{}}")
        same(ControlCommand.localCursor(enabled: true), "{\"localCursor\":{\"enabled\":true}}")
        same(ControlCommand.audio(enabled: false), "{\"audio\":{\"enabled\":false}}")
        same(ControlCommand.fitDisplay(enabled: true, longSide: 932), "{\"fitDisplay\":{\"enabled\":true,\"longSide\":932}}")
        let samples: [Int16] = [1, -2]
        let packet = samples.withUnsafeBufferPointer { AudioPacket.encode(channels: 2, sampleRate: 48_000, samples: $0) }
        XCTAssertEqual(packet, Data([1, 2, 0x00, 0x00, 0xBB, 0x80, 0x01, 0x00, 0xFE, 0xFF]))
        XCTAssertEqual(AudioPacket.decode(packet)?.sampleRate, 48_000)
        same(CursorPosition(x: 0.5, y: 0.25, visible: true, w: 1440, h: 900),
             "{\"x\":0.5,\"y\":0.25,\"visible\":true,\"w\":1440,\"h\":900}")
        same(InputEvent.zoom(delta: -1), "{\"zoom\":{\"delta\":-1}}")
        same(ClipboardMessage(text: "hi", paste: true), "{\"text\":\"hi\",\"paste\":true}")
    }
}
