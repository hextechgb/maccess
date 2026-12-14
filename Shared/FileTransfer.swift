import Foundation

// File transfer, either direction, over the same encrypted channel as everything else.
// AES-GCM records and TCP ordering already guarantee integrity, so there's no extra checksum.

struct FileOffer: Codable, Equatable {
    var id: UInt32
    var name: String
    var size: Int64
}

struct FileEnd: Codable, Equatable {
    var id: UInt32
}

struct FileResult: Codable, Equatable {
    var id: UInt32
    var ok: Bool
    var message: String?
}

enum FileTransfer {
    static let maxBytes: Int64 = 4 * 1024 * 1024 * 1024
    static let chunkBytes = 128 * 1024
    /// Records the sender lets queue up before waiting (keeps video and input responsive).
    static let maxPending = 3

    static func chunk(id: UInt32, _ bytes: Data) -> Data {
        var out = Data(capacity: 4 + bytes.count)
        withUnsafeBytes(of: id.bigEndian) { out.append(contentsOf: $0) }
        out.append(bytes)
        return out
    }

    static func parseChunk(_ data: Data) -> (id: UInt32, bytes: Data)? {
        guard data.count >= 4 else { return nil }
        let id = data.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        return (id, data.dropFirst(4))
    }

    /// A bare file name that can't escape the folder or hide itself.
    static func safeName(_ raw: String) -> String {
        let last = raw.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
        let banned = CharacterSet(charactersIn: ":*?\"<>|").union(.controlCharacters)
        var name = String(String.UnicodeScalarView(last.unicodeScalars.filter { !banned.contains($0) }))
        name = name.trimmingCharacters(in: .whitespaces)
        while name.hasPrefix(".") { name.removeFirst() }
        if name.isEmpty { name = "File" }
        return String(name.prefix(200))
    }

    /// `name`, or `name 2.ext`, `name 3.ext`… whichever is free.
    static func uniqueURL(in folder: URL, name: String) -> URL {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var candidate = folder.appendingPathComponent(name)
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            n += 1
        }
        return candidate
    }
}

/// Receives files into a folder. Use from one queue. Call the send closure with replies.
final class FileReceiver {
    struct Progress { var name: String; var received: Int64; var size: Int64 }

    let folder: URL
    /// A file finished and was saved here.
    var onSaved: ((URL) -> Void)?
    var onProgress: ((Progress) -> Void)?
    private let reply: (FileResult) -> Void
    private var open: [UInt32: (handle: FileHandle, temp: URL, name: String, size: Int64, received: Int64, reported: Int64)] = [:]

    init(folder: URL, reply: @escaping (FileResult) -> Void) {
        self.folder = folder
        self.reply = reply
    }

    func handle(_ kind: MessageKind, _ data: Data) {
        switch kind {
        case .fileOffer:
            guard let offer = JSON.decode(FileOffer.self, data) else { return }
            start(offer)
        case .fileChunk:
            guard let (id, bytes) = FileTransfer.parseChunk(data), var file = open[id] else { return }
            file.received += Int64(bytes.count)
            guard file.received <= file.size else { return fail(id, "The file was bigger than announced.") }
            do { try file.handle.write(contentsOf: bytes) } catch { return fail(id, "Couldn't write the file: \(error.localizedDescription)") }
            if file.received - file.reported >= 512 * 1024 || file.received == file.size {
                file.reported = file.received
                onProgress?(Progress(name: file.name, received: file.received, size: file.size))
            }
            open[id] = file
        case .fileEnd:
            guard let end = JSON.decode(FileEnd.self, data), let file = open.removeValue(forKey: end.id) else { return }
            try? file.handle.close()
            guard file.received == file.size else {
                try? FileManager.default.removeItem(at: file.temp)
                return reply(FileResult(id: end.id, ok: false, message: "The file arrived incomplete."))
            }
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let target = FileTransfer.uniqueURL(in: folder, name: file.name)
                try FileManager.default.moveItem(at: file.temp, to: target)
                reply(FileResult(id: end.id, ok: true, message: target.lastPathComponent))
                onSaved?(target)
            } catch {
                try? FileManager.default.removeItem(at: file.temp)
                reply(FileResult(id: end.id, ok: false, message: "Couldn't save the file: \(error.localizedDescription)"))
            }
        default:
            break
        }
    }

    private func start(_ offer: FileOffer) {
        guard offer.size >= 0, offer.size <= FileTransfer.maxBytes else {
            return reply(FileResult(id: offer.id, ok: false, message: "Files over 4 GB can't be sent."))
        }
        if let old = open.removeValue(forKey: offer.id) { discard(old.handle, old.temp) }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("deskport-\(UUID().uuidString).part")
        guard FileManager.default.createFile(atPath: temp.path, contents: nil),
              let handle = try? FileHandle(forWritingTo: temp) else {
            return reply(FileResult(id: offer.id, ok: false, message: "Couldn't create the file."))
        }
        let name = FileTransfer.safeName(offer.name)
        open[offer.id] = (handle, temp, name, offer.size, 0, 0)
        onProgress?(Progress(name: name, received: 0, size: offer.size))
    }

    private func fail(_ id: UInt32, _ message: String) {
        if let file = open.removeValue(forKey: id) { discard(file.handle, file.temp) }
        reply(FileResult(id: id, ok: false, message: message))
    }

    private func discard(_ handle: FileHandle, _ temp: URL) {
        try? handle.close()
        try? FileManager.default.removeItem(at: temp)
    }

    /// The connection ended: drop half-received files.
    func cancelAll() {
        open.values.forEach { discard($0.handle, $0.temp) }
        open.removeAll()
    }
}

/// Streams one file in chunks on its own queue, waiting while the connection is backed up.
final class FileSender {
    private static let queue = DispatchQueue(label: "deskport.files", qos: .utility)
    private static var nextID: UInt32 = UInt32.random(in: 1...0xFFFF) << 8
    private static let lock = NSLock()

    private(set) var cancelled = false
    let id: UInt32
    let name: String

    /// `send` must be thread-safe; `pending` returns records not yet written to the network.
    /// `progress` (sent, total) and `done` (error message or nil) are called on the main thread.
    @discardableResult
    static func send(_ url: URL, name: String? = nil,
                     send: @escaping (MessageKind, Data) -> Void, pending: @escaping () -> Int,
                     progress: @escaping (Int64, Int64) -> Void, done: @escaping (String?) -> Void) -> FileSender {
        lock.lock(); nextID &+= 1; let id = nextID; lock.unlock()
        let sender = FileSender(id: id, name: FileTransfer.safeName(name ?? url.lastPathComponent))
        queue.async { sender.run(url, send: send, pending: pending, progress: progress, done: done) }
        return sender
    }

    private init(id: UInt32, name: String) { self.id = id; self.name = name }

    func cancel() { cancelled = true }

    private func run(_ url: URL, send: @escaping (MessageKind, Data) -> Void, pending: () -> Int,
                     progress: @escaping (Int64, Int64) -> Void, done: @escaping (String?) -> Void) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let handle = try? FileHandle(forReadingFrom: url),
              let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value else {
            return DispatchQueue.main.async { done("Couldn't open \(url.lastPathComponent).") }
        }
        defer { try? handle.close() }
        guard size <= FileTransfer.maxBytes else {
            return DispatchQueue.main.async { done("Files over 4 GB can't be sent.") }
        }
        send(.fileOffer, JSON.encode(FileOffer(id: id, name: name, size: size)))
        var sent: Int64 = 0
        var lastReport = Date.distantPast
        while sent < size {
            if cancelled { return DispatchQueue.main.async { done("Cancelled.") } }
            while pending() > FileTransfer.maxPending, !cancelled { usleep(3000) }
            let bytes: Data
            do { bytes = try handle.read(upToCount: FileTransfer.chunkBytes) ?? Data() } catch {
                return DispatchQueue.main.async { done("Couldn't read the file.") }
            }
            if bytes.isEmpty { break }
            send(.fileChunk, FileTransfer.chunk(id: id, bytes))
            sent += Int64(bytes.count)
            if Date().timeIntervalSince(lastReport) > 0.1 {
                lastReport = Date()
                let s = sent
                DispatchQueue.main.async { progress(s, size) }
            }
        }
        send(.fileEnd, JSON.encode(FileEnd(id: id)))
        DispatchQueue.main.async { progress(size, size) }
        // `done` for success comes from the receiver's FileResult.
    }
}
