import SwiftUI

@main
struct TetherMacApp: App {
    @StateObject private var host = HostController()

    var body: some Scene {
        MenuBarExtra {
            HostPanel().environmentObject(host)
        } label: {
            Image(systemName: host.connectedDevice != nil ? "iphone.radiowaves.left.and.right" : "display")
        }
        .menuBarExtraStyle(.window)
    }
}

struct HostPanel: View {
    @EnvironmentObject var host: HostController

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            Divider()
            permissions
            Divider()
            settings
            Divider()
            pairing
            if let message = host.statusMessage {
                Text(message).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                Button("Reset pairing", role: .destructive) { host.resetPairing() }
                Spacer()
                Button("Quit Tether") { NSApp.terminate(nil) }
            }
            .font(.caption)
        }
        .padding(16)
        .frame(width: 340)
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Tether").font(.headline)
                Text(statusLine).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("", isOn: Binding(get: { host.isSharing },
                                     set: { $0 ? host.startSharing() : host.stopSharing() }))
                .toggleStyle(.switch)
                .labelsHidden()
        }
    }

    private var statusLine: String {
        if !host.isSharing { return "Not sharing" }
        if let device = host.connectedDevice { return "Connected to \(device)" }
        return "Sharing. Waiting for your iPhone or iPad."
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 8) {
            PermissionRow(title: "Screen Recording", granted: host.screenRecordingAllowed, action: host.requestScreenRecording)
            PermissionRow(title: "Accessibility (control)", granted: host.accessibilityAllowed, action: host.requestAccessibility)
        }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Display", selection: $host.selectedDisplayID) {
                ForEach(host.displays) { Text($0.name).tag($0.id) }
            }
            Picker("Quality", selection: $host.quality) {
                ForEach(StreamQuality.allCases) { Text($0.label).tag($0) }
            }
            Toggle("Allow remote keyboard and pointer", isOn: $host.allowRemoteInput)
            Toggle("Keep this Mac awake while sharing", isOn: $host.keepAwake)
        }
        .font(.callout)
    }

    private var pairing: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Pair a device").font(.subheadline.bold())
            Text("Scan with the iPhone Camera or the Tether app. Pair while both devices can see each other; Tailscale addresses are included automatically.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .top, spacing: 12) {
                if let qr = host.pairingQR {
                    Image(decorative: qr, scale: 1)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 150, height: 150)
                }
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(host.addresses, id: \.self) { address in
                        Label(address.ip, systemImage: address.isTailscale ? "network.badge.shield.half.filled" : "wifi")
                            .font(.caption.monospaced())
                    }
                    if host.addresses.isEmpty {
                        Text("No network").font(.caption).foregroundStyle(.secondary)
                    }
                    Text("Port \(String(host.pairing.port))").font(.caption2).foregroundStyle(.secondary)
                    Button("Copy pairing link") { host.copyPairingLink() }.font(.caption)
                }
            }
        }
    }
}

struct PermissionRow: View {
    let title: String
    let granted: Bool
    let action: () -> Void

    var body: some View {
        HStack {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(granted ? .green : .orange)
            Text(title).font(.callout)
            Spacer()
            if !granted { Button("Allow…", action: action).font(.caption) }
        }
    }
}
