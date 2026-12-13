import SwiftUI
import VisionKit

/// Camera-first pairing: the scanner fills the screen, instructions sit on a frosted card.
struct PairingView: View {
    @EnvironmentObject var model: AppModel
    @State private var error: String?

    private var canScan: Bool { DataScannerViewController.isSupported && DataScannerViewController.isAvailable }

    var body: some View {
        ZStack {
            if canScan {
                QRScanner { code in
                    if let info = PairingInfo.parse(code) {
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                        model.pair(with: info)
                    }
                }
                .ignoresSafeArea()
            } else {
                RadialGradient(colors: [Color(white: 0.2), .black], center: .center, startRadius: 0, endRadius: 500)
                    .ignoresSafeArea()
            }

            VStack(spacing: 0) {
                HStack {
                    Spacer()
                    if !model.computers.isEmpty {
                        Button("Cancel") { model.addingComputer = false }
                            .fontWeight(.semibold)
                            .padding(.horizontal, 14).padding(.vertical, 7)
                            .background(.ultraThinMaterial, in: Capsule())
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)

                Spacer()
                Viewfinder()
                    .frame(width: 230, height: 230)
                    .overlay {
                        if !canScan {
                            Image(systemName: "qrcode.viewfinder").font(.system(size: 64, weight: .light)).foregroundStyle(.white.opacity(0.4))
                        }
                    }
                Spacer()

                card
            }
        }
        .preferredColorScheme(.dark)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Pair a Computer").font(.title2.bold())
            Text("Works with a Mac or a Windows PC running Deskport.")
                .font(.subheadline).foregroundStyle(.secondary)
                .padding(.top, 6)
            VStack(alignment: .leading, spacing: 12) {
                step(1, Text("On the computer, choose ") + Text("Pair New Device").fontWeight(.semibold) + Text("."))
                step(2, Text(canScan ? "Point your camera at the code. It works once, for 2 minutes."
                                     : "Copy the pairing link on the computer, then paste it here."))
                step(3, Text("Away from home? Connect both to Tailscale first."))
            }
            .padding(.top, 18)

            if let error {
                Text(error).font(.footnote).foregroundStyle(.red).padding(.top, 12)
            }
            Button("Paste Pairing Link") {
                if let text = UIPasteboard.general.string, let info = PairingInfo.parse(text) {
                    model.pair(with: info)
                } else {
                    error = "The clipboard doesn't have a Deskport pairing link. Use “Copy pairing link” on the computer."
                }
            }
            .font(.body.weight(.medium))
            .frame(maxWidth: .infinity)
            .padding(.top, 20)
        }
        .padding(.horizontal, 24)
        .padding(.top, 26)
        .padding(.bottom, 12)
        .frame(maxWidth: 520)
        .background(.regularMaterial, in: UnevenRoundedRectangle(topLeadingRadius: 30, topTrailingRadius: 30, style: .continuous))
        .overlay(UnevenRoundedRectangle(topLeadingRadius: 30, topTrailingRadius: 30, style: .continuous)
            .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5))
    }

    private func step(_ n: Int, _ text: Text) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(n)")
                .font(.caption.weight(.semibold))
                .frame(width: 22, height: 22)
                .background(Color.white.opacity(0.12), in: Circle())
            text.font(.subheadline).foregroundStyle(.primary.opacity(0.85))
        }
    }
}

/// Four rounded corner brackets.
private struct Viewfinder: View {
    var body: some View {
        GeometryReader { geo in
            let s = geo.size, l: CGFloat = 44, r: CGFloat = 18
            Path { p in
                // top-left
                p.move(to: CGPoint(x: 0, y: l)); p.addLine(to: CGPoint(x: 0, y: r))
                p.addQuadCurve(to: CGPoint(x: r, y: 0), control: .zero); p.addLine(to: CGPoint(x: l, y: 0))
                // top-right
                p.move(to: CGPoint(x: s.width - l, y: 0)); p.addLine(to: CGPoint(x: s.width - r, y: 0))
                p.addQuadCurve(to: CGPoint(x: s.width, y: r), control: CGPoint(x: s.width, y: 0)); p.addLine(to: CGPoint(x: s.width, y: l))
                // bottom-right
                p.move(to: CGPoint(x: s.width, y: s.height - l)); p.addLine(to: CGPoint(x: s.width, y: s.height - r))
                p.addQuadCurve(to: CGPoint(x: s.width - r, y: s.height), control: CGPoint(x: s.width, y: s.height)); p.addLine(to: CGPoint(x: s.width - l, y: s.height))
                // bottom-left
                p.move(to: CGPoint(x: l, y: s.height)); p.addLine(to: CGPoint(x: r, y: s.height))
                p.addQuadCurve(to: CGPoint(x: 0, y: s.height - r), control: CGPoint(x: 0, y: s.height)); p.addLine(to: CGPoint(x: 0, y: s.height - l))
            }
            .stroke(.white, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
        }
        .allowsHitTesting(false)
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
