import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/// Turns Photos picks into files to send, and opens the received-files folder in the Files app.
enum PhotoExport {
    /// A picked photo or video as a file in a temporary folder, keeping its original format.
    struct PickedFile: Transferable {
        let url: URL
        static var transferRepresentation: some TransferRepresentation {
            FileRepresentation(importedContentType: .item) { received in
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Outgoing-\(UUID().uuidString)")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let target = folder.appendingPathComponent(received.file.lastPathComponent)
                try FileManager.default.copyItem(at: received.file, to: target)
                return PickedFile(url: target)
            }
        }
    }

    static func files(for items: [PhotosPickerItem]) async -> [URL] {
        var urls: [URL] = []
        for item in items {
            if let file = try? await item.loadTransferable(type: PickedFile.self) {
                urls.append(file.url)
            } else if let data = try? await item.loadTransferable(type: Data.self) {
                let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("Photo-\(UUID().uuidString.prefix(6)).\(ext)")
                if (try? data.write(to: url)) != nil { urls.append(url) }
            }
        }
        return urls
    }

    /// Files app, at Deskport's "From Computer" folder.
    static func openReceivedFolder() {
        let folder = RemoteClient.receivedFolder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard var components = URLComponents(url: folder, resolvingAgainstBaseURL: false) else { return }
        components.scheme = "shareddocuments"
        if let url = components.url { UIApplication.shared.open(url) }
    }
}
