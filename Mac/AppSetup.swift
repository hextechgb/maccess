import AppKit
import ServiceManagement

/// Install-from-inside-the-app on the Mac: move to /Applications and open at login. Plus away-from-home
/// access, which goes through Tailscale (free, peer-to-peer, end-to-end encrypted; no Deskport server).
enum AppSetup {
    // MARK: Applications folder

    static var isInApplications: Bool {
        let path = Bundle.main.bundlePath
        return path.hasPrefix("/Applications/") || path.hasPrefix(NSHomeDirectory() + "/Applications/")
    }

    /// Copies the app to /Applications (asking for an admin password only if needed), opens the copy and quits.
    static func moveToApplications() {
        let source = URL(fileURLWithPath: Bundle.main.bundlePath)
        let target = URL(fileURLWithPath: "/Applications").appendingPathComponent(source.lastPathComponent)
        let fm = FileManager.default
        do {
            if fm.fileExists(atPath: target.path) { try fm.trashItem(at: target, resultingItemURL: nil) }
            try fm.copyItem(at: source, to: target)
        } catch {
            // Not writable for this user: let macOS ask for an administrator.
            let script = "do shell script \"rm -rf \(quoted(target.path)) && /usr/bin/ditto \(quoted(source.path)) \(quoted(target.path))\" with administrator privileges"
            var err: NSDictionary?
            NSAppleScript(source: script)?.executeAndReturnError(&err)
            if err != nil { return }
        }
        // Downloads keep a quarantine flag; the copy is the user's own choice now.
        _ = try? Process.run(URL(fileURLWithPath: "/usr/bin/xattr"), arguments: ["-dr", "com.apple.quarantine", target.path])
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: target, configuration: config) { _, _ in
            DispatchQueue.main.async {
                if source.path.contains("/Downloads/") || source.path.contains("AppTranslocation") {
                    try? fm.trashItem(at: source, resultingItemURL: nil)
                }
                NSApp.terminate(nil)
            }
        }
    }

    private static func quoted(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\\\''") + "'"
    }

    // MARK: Open at login

    static var opensAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                // Needs approval in System Settings → General → Login Items.
                SMAppService.openSystemSettingsLoginItems()
            }
        }
    }

    // MARK: Away from home (Tailscale)

    private static let tailscaleBundleIDs = ["io.tailscale.ipn.macsys", "io.tailscale.ipn.macos"]

    static var tailscaleApp: URL? {
        for id in tailscaleBundleIDs {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) { return url }
        }
        return nil
    }

    /// Opens Tailscale to sign in, or its official download page if it isn't installed.
    static func setUpAwayAccess() {
        if let app = tailscaleApp {
            NSWorkspace.shared.openApplication(at: app, configuration: .init())
        } else if let url = URL(string: "https://tailscale.com/download/mac") {
            NSWorkspace.shared.open(url)
        }
    }
}
