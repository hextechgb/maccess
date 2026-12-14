import AppKit
import ApplicationServices
import CoreImage.CIFilterBuiltins

enum Permissions {
    static var screenRecording: Bool { CGPreflightScreenCaptureAccess() }
    static var accessibility: Bool { AXIsProcessTrusted() }

    static func requestScreenRecording() {
        if !CGRequestScreenCaptureAccess() { open("Privacy_ScreenCapture") }
    }

    static func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(options) { open("Privacy_Accessibility") }
    }

    private static func open(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }
}

struct NetworkAddress: Hashable {
    var ip: String
    var interface: String
    var isTailscale: Bool
}

enum NetworkInfo {
    /// IPv4 addresses of active, non-loopback interfaces. Tailscale uses 100.64.0.0/10.
    static func addresses() -> [NetworkAddress] {
        var result: [NetworkAddress] = []
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = ptr.pointee
            guard let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  (ifa.ifa_flags & UInt32(IFF_UP)) != 0, (ifa.ifa_flags & UInt32(IFF_LOOPBACK)) == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(cString: host)
            let name = String(cString: ifa.ifa_name)
            let parts = ip.split(separator: ".").compactMap { Int($0) }
            let tailscale = parts.count == 4 && parts[0] == 100 && (64...127).contains(parts[1])
            if ip.hasPrefix("169.254.") { continue } // link-local
            result.append(NetworkAddress(ip: ip, interface: name, isTailscale: tailscale))
        }
        // LAN first, then Tailscale.
        return result.sorted { !$0.isTailscale && $1.isTailscale }
    }
}

extension NetworkInfo {
    /// MAC addresses of the interfaces that carry a LAN (non-Tailscale) address: what Wake-on-LAN needs.
    static func hardwareAddresses() -> [String] {
        let lanInterfaces = Set(addresses().filter { !$0.isTailscale }.map(\.interface))
        var result: [String] = []
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = ptr.pointee
            guard let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_LINK),
                  lanInterfaces.contains(String(cString: ifa.ifa_name)) else { continue }
            let raw = UnsafeRawPointer(addr)
            let link = raw.load(as: sockaddr_dl.self)
            guard link.sdl_alen == 6, let offset = MemoryLayout<sockaddr_dl>.offset(of: \sockaddr_dl.sdl_data) else { continue }
            let start = raw.advanced(by: offset + Int(link.sdl_nlen))
            let bytes = (0..<6).map { start.load(fromByteOffset: $0, as: UInt8.self) }
            guard bytes.contains(where: { $0 != 0 }) else { continue }
            let mac = bytes.map { String(format: "%02x", $0) }.joined(separator: ":")
            if !result.contains(mac) { result.append(mac) }
        }
        return result
    }
}

enum Displays {
    static func list() -> [DisplayInfo] {
        NSScreen.screens.compactMap { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            return DisplayInfo(id: number.uint32Value, name: screen.localizedName,
                               width: Int(screen.frame.width), height: Int(screen.frame.height))
        }
    }
}

enum QRCode {
    static func image(for string: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)) else { return nil }
        return CIContext().createCGImage(output, from: output.extent)
    }
}
