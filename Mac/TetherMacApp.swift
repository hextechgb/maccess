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
    @State private var confirmReset = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            Divider()
            permissions
            Divider()
            settings
            Divider()
            pairing
            Divider()
            deviceList
            if let message = host.statusMessage {
                Text(message).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                Button("Forget all devices…", role: .destructive) { confirmReset = true }
                    .confirmationDialog("Forget every device and make a new identity key? Each device must pair again.",
                                        isPresented: $confirmReset) {
                        Button("Forget all", role: .destructive) { host.resetIdentity() }
                    }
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
            Toggle("Tailscale only (hide from the local network)", isOn: $host.tailscaleOnly)
        }
        .font(.callout)
    }

    @ViewBuilder
    private var pairing: some View {
        if let expires = host.pairingExpires, let qr = host.pairingQR {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Scan with the Tether app").font(.subheadline.bold())
                    Spacer()
                    Text(expires, style: .timer).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                HStack(alignment: .top, spacing: 12) {
                    Image(decorative: qr, scale: 1)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 150, height: 150)
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(host.addresses, id: \.self) { address in
                            Label(address.ip, systemImage: address.isTailscale ? "network.badge.shield.half.filled" : "wifi")
                                .font(.caption.monospaced())
                        }
                        Text("Port \(String(host.port))").font(.caption2).foregroundStyle(.secondary)
                        Text("Works once, for 2 minutes.").font(.caption2).foregroundStyle(.secondary)
                        Button("Copy pairing link") { host.copyPairingLink() }.font(.caption)
                        Button("Cancel") { host.closePairing() }.font(.caption)
                    }
                }
            }
        } else {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Pair a device").font(.subheadline.bold())
                    Text("Shows a one-time QR code for 2 minutes.").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Pair new device") { host.openPairing() }
            }
        }
    }

    private var deviceList: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Paired devices").font(.subheadline.bold())
            if host.pairedDevices.isEmpty {
                Text("None yet.").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(host.pairedDevices) { device in
                HStack {
                    Image(systemName: device.name == host.connectedDevice ? "iphone.radiowaves.left.and.right" : "iphone")
                    VStack(alignment: .leading, spacing: 0) {
                        Text(device.name).font(.callout)
                        Text("Added \(device.added.formatted(date: .abbreviated, time: .omitted))")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Remove") { host.removeDevice(device) }.font(.caption)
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
