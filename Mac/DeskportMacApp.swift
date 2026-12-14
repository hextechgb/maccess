import SwiftUI

@main
struct DeskportMacApp: App {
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

/// The menu bar panel, styled like Control Center: grouped translucent tiles, small switches.
struct HostPanel: View {
    @EnvironmentObject var host: HostController
    @State private var confirmReset = false
    @State private var opensAtLogin = AppSetup.opensAtLogin

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if !AppSetup.isInApplications {
                Tile {
                    Row("Move Deskport to Applications", help: "So it keeps working after you empty Downloads, and can open at login.") {
                        Button("Move") { AppSetup.moveToApplications() }.controlSize(.small)
                    }
                }
            }
            if let device = host.connectedDevice {
                Tile {
                    Row(host.sendingFile ?? "Send files to \(device)") {
                        Button("Choose…") { host.chooseFilesToSend() }
                            .controlSize(.small)
                            .disabled(host.sendingFile != nil)
                    }
                }
            }
            Tile {
                PermissionRow(title: "Screen Recording", granted: host.screenRecordingAllowed, action: host.requestScreenRecording)
                PermissionRow(title: "Accessibility", granted: host.accessibilityAllowed, action: host.requestAccessibility)
            }
            Tile {
                Row("Display") {
                    Picker("", selection: $host.selectedDisplayID) {
                        ForEach(host.displays) { Text($0.name).tag($0.id) }
                    }
                    .labelsHidden().fixedSize()
                }
                Row("Quality") {
                    Picker("", selection: $host.quality) {
                        ForEach(StreamQuality.allCases) { Text($0.label).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                }
                Row("Allow remote control") { SmallSwitch(isOn: $host.allowRemoteInput) }
                Row("Keep awake while sharing") { SmallSwitch(isOn: $host.keepAwake) }
                Row("Share clipboard with iPhone") { SmallSwitch(isOn: $host.syncClipboard) }
                Row("Tailscale only", help: "Listen only on the Tailscale address and don't appear on the local network.") {
                    SmallSwitch(isOn: $host.tailscaleOnly)
                }
                Row("Open at login") {
                    SmallSwitch(isOn: Binding(get: { opensAtLogin },
                                              set: { AppSetup.opensAtLogin = $0; opensAtLogin = AppSetup.opensAtLogin }))
                }
            }
            Tile { awayAccess }
            Tile { pairing }
            SectionLabel("Paired Devices")
            Tile { deviceList }
            if let message = host.statusMessage {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }
            HStack {
                Button("Forget All Devices…", role: .destructive) { confirmReset = true }
                    .foregroundStyle(.red)
                    .confirmationDialog("Forget every device and make a new identity key? Each device must pair again.",
                                        isPresented: $confirmReset) {
                        Button("Forget All", role: .destructive) { host.resetIdentity() }
                    }
                Spacer()
                Button("Quit Deskport") { NSApp.terminate(nil) }
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .font(.caption)
            .padding(.horizontal, 4)
            .padding(.top, 2)
        }
        .padding(12)
        .frame(width: 340)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "rectangle.on.rectangle")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(LinearGradient(colors: [Color(red: 0.31, green: 0.64, blue: 1), Color(red: 0.04, green: 0.36, blue: 0.84)],
                                           startPoint: .top, endPoint: .bottom),
                            in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text("Deskport").font(.system(size: 13.5, weight: .semibold))
                Text(statusLine).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            SmallSwitch(isOn: Binding(get: { host.isSharing },
                                      set: { $0 ? host.startSharing() : host.stopSharing() }))
        }
        .padding(.horizontal, 2)
    }

    /// Away from home: ready when Tailscale gives this Mac a 100.x address.
    @ViewBuilder
    private var awayAccess: some View {
        let address = host.addresses.first(where: \.isTailscale)?.ip
        HStack(spacing: 10) {
            Image(systemName: "globe")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(address != nil ? Color.green : Color.gray, in: Circle())
            VStack(alignment: .leading, spacing: 1) {
                Text("Away From Home").font(.system(size: 13))
                Text(address.map { "On · \($0)" }
                     ?? (AppSetup.tailscaleApp != nil ? "Sign in to Tailscale to turn on" : "Uses Tailscale (free)"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if address == nil {
                Button(AppSetup.tailscaleApp != nil ? "Open Tailscale" : "Set Up") { AppSetup.setUpAwayAccess() }
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private var statusLine: String {
        if !host.isSharing { return "Not sharing" }
        if let device = host.connectedDevice { return "Connected to \(device)" }
        return "Sharing · waiting for a device"
    }

    @ViewBuilder
    private var pairing: some View {
        if let expires = host.pairingExpires, let qr = host.pairingQR {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Scan with the Deskport app").font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Text(expires, style: .timer).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                HStack(alignment: .top, spacing: 12) {
                    Image(decorative: qr, scale: 1)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 140, height: 140)
                        .padding(6)
                        .background(.white, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(host.addresses, id: \.self) { address in
                            Label(address.ip, systemImage: address.isTailscale ? "network.badge.shield.half.filled" : "wifi")
                                .font(.caption.monospaced())
                        }
                        Text("Port \(String(host.port))").font(.caption2).foregroundStyle(.secondary)
                        Text("Works once, for 2 minutes.").font(.caption2).foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        Button("Copy Link") { host.copyPairingLink() }.controlSize(.small)
                        Button("Cancel") { host.closePairing() }.controlSize(.small)
                    }
                }
            }
            .padding(11)
        } else {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Pair a device").font(.system(size: 13, weight: .semibold))
                    Text("One-time QR code for 2 minutes").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Pair New Device") { host.openPairing() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
        }
    }

    @ViewBuilder
    private var deviceList: some View {
        if host.pairedDevices.isEmpty {
            Text("No devices yet.")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 11).padding(.vertical, 9)
        }
        ForEach(host.pairedDevices) { device in
            let connected = device.name == host.connectedDevice
            HStack(spacing: 9) {
                Image(systemName: device.name.localizedCaseInsensitiveContains("ipad") ? "ipad" : "iphone")
                    .foregroundStyle(connected ? Color.accentColor : .secondary)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 0) {
                    Text(device.name).font(.system(size: 13))
                    Text(connected ? "Connected" : "Added \(device.added.formatted(date: .abbreviated, time: .omitted))")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Remove") { host.removeDevice(device) }.controlSize(.small)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            if device.id != host.pairedDevices.last?.id { Divider().padding(.leading, 38) }
        }
    }
}

// MARK: - Control Center style pieces

/// A rounded translucent group, like a Control Center module.
struct Tile<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background.opacity(0.55), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.separator.opacity(0.5), lineWidth: 0.5))
    }
}

/// A labeled row inside a tile, with a hairline above every row but the first.
struct Row<Accessory: View>: View {
    let title: String
    var help: String?
    @ViewBuilder var accessory: Accessory

    init(_ title: String, help: String? = nil, @ViewBuilder accessory: () -> Accessory) {
        self.title = title
        self.help = help
        self.accessory = accessory()
    }

    var body: some View {
        HStack {
            Text(title).font(.system(size: 13))
            Spacer()
            accessory
        }
        .padding(.horizontal, 11)
        .frame(minHeight: 34)
        .help(help ?? "")
        .overlay(alignment: .top) { Divider().opacity(0.6) }
    }
}

struct SmallSwitch: View {
    @Binding var isOn: Bool
    var body: some View {
        Toggle("", isOn: $isOn).toggleStyle(.switch).controlSize(.mini).labelsHidden()
    }
}

struct SectionLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.top, 2)
    }
}

struct PermissionRow: View {
    let title: String
    let granted: Bool
    let action: () -> Void

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(.white, granted ? .green : .orange)
                .font(.system(size: 15))
            Text(title).font(.system(size: 13))
            Spacer()
            if !granted { Button("Allow…", action: action).controlSize(.small) }
        }
        .padding(.horizontal, 11)
        .frame(minHeight: 34)
        .overlay(alignment: .top) { Divider().opacity(0.6) }
    }
}
