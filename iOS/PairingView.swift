import SwiftUI
import VisionKit

struct PairingView: View {
    @EnvironmentObject var model: AppModel
    @State private var scanning = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: 24) {
            if !model.computers.isEmpty {
                HStack { Spacer(); Button("Cancel") { model.addingComputer = false } }
            }
            Spacer()
            Image(systemName: "macbook.and.iphone")
                .font(.system(size: 64))
                .foregroundStyle(.tint)
            Text("Pair a computer").font(.largeTitle.bold())
            VStack(alignment: .leading, spacing: 10) {
                step(1, "Mac: open Tether from the menu bar and allow Screen Recording and Accessibility. PC: open Tether from the system tray.")
                step(2, "Choose “Pair new device”. A one-time code appears for 2 minutes.")
                step(3, "Scan it. For use away from home, connect both devices to Tailscale first.")
            }
            .padding(.horizontal)
            Spacer()
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            Button {
                if DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
                    scanning = true
                } else {
                    error = "Scanning isn't available here. Use the Camera app, or paste the pairing link."
                }
            } label: {
                Label("Scan pairing code", systemImage: "qrcode.viewfinder").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)

            Button("Paste pairing link") {
                if let text = UIPasteboard.general.string, let info = PairingInfo.parse(text) {
                    model.pair(with: info)
                } else {
                    error = "The clipboard doesn't have a Tether pairing link. Use “Copy pairing link” on the computer."
                }
            }
        }
        .padding()
        .sheet(isPresented: $scanning) {
            QRScanner { code in
                if let info = PairingInfo.parse(code) {
                    scanning = false
                    model.pair(with: info)
                }
            }
            .ignoresSafeArea()
        }
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(n)").font(.headline).frame(width: 28, height: 28).background(.tint.opacity(0.15), in: Circle())
            Text(text).font(.callout)
        }
    }
}

struct QRScanner: UIViewControllerRepresentable {
    var onCode: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                                qualityLevel: .balanced, isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        context.coordinator.onCode = onCode
        if !scanner.isScanning { try? scanner.startScanning() }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onCode: onCode) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var onCode: (String) -> Void
        init(onCode: @escaping (String) -> Void) { self.onCode = onCode }

        func dataScanner(_ scanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for item in addedItems {
                if case .barcode(let code) = item, let value = code.payloadStringValue {
                    onCode(value)
                    return
                }
            }
        }
    }
}
