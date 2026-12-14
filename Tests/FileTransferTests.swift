import XCTest

final class FileTransferTests: XCTestCase {
    func testSafeNames() {
        XCTAssertEqual(FileTransfer.safeName("../../etc/passwd"), "passwd")
        XCTAssertEqual(FileTransfer.safeName("C:\\Windows\\evil.exe"), "evil.exe")
        XCTAssertEqual(FileTransfer.safeName(".hidden"), "hidden")
        XCTAssertEqual(FileTransfer.safeName("a:b*c?.txt"), "abc.txt")
        XCTAssertEqual(FileTransfer.safeName(""), "File")
    }

    /// Same bytes as the C# FileTransfer.Chunk test.
    func testChunkLayout() {
        let chunk = FileTransfer.chunk(id: 0x01020304, Data([9, 8]))
        XCTAssertEqual(chunk, Data([1, 2, 3, 4, 9, 8]))
        let parsed = FileTransfer.parseChunk(chunk)
        XCTAssertEqual(parsed?.id, 0x01020304)
        XCTAssertEqual(parsed.map { Data($0.bytes) }, Data([9, 8]))
    }

    func testReceiverSavesAndDedupes() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("deskport-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        var results: [FileResult] = []
        let receiver = FileReceiver(folder: folder) { results.append($0) }
        let bytes = Data((0..<300_000).map { UInt8($0 % 251) })
        for id: UInt32 in [1, 2] {
            receiver.handle(.fileOffer, JSON.encode(FileOffer(id: id, name: "../photo.jpg", size: Int64(bytes.count))))
            var offset = 0
            while offset < bytes.count {
                let end = min(offset + FileTransfer.chunkBytes, bytes.count)
                receiver.handle(.fileChunk, FileTransfer.chunk(id: id, bytes[offset..<end]))
                offset = end
            }
            receiver.handle(.fileEnd, JSON.encode(FileEnd(id: id)))
        }
        XCTAssertEqual(results, [FileResult(id: 1, ok: true, message: "photo.jpg"), FileResult(id: 2, ok: true, message: "photo 2.jpg")])
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("photo 2.jpg")), bytes)
    }

    func testOversizedChunkIsRefused() {
        var results: [FileResult] = []
        let receiver = FileReceiver(folder: FileManager.default.temporaryDirectory) { results.append($0) }
        receiver.handle(.fileOffer, JSON.encode(FileOffer(id: 3, name: "a", size: 1)))
        receiver.handle(.fileChunk, FileTransfer.chunk(id: 3, Data([1, 2])))
        XCTAssertEqual(results.first?.ok, false)
    }
}
