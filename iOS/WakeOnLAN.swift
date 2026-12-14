import Foundation
import Network

/// Wake-on-LAN: a "magic packet" (6 × 0xFF, then the adapter's MAC 16 times) over UDP ports 9 and 7.
/// Sent to the limited broadcast, to each known LAN subnet's broadcast (assuming /24) and to the
/// computer's last address (works while the router still remembers it). Only works on the same network.
///
/// Broadcasts from iOS need Apple's multicast networking entitlement
/// (com.apple.developer.networking.multicast, requested at developer.apple.com). Without it only the
/// direct (unicast) packets go out.
enum WakeOnLAN {
    static func packet(for mac: String) -> Data? {
        let bytes = mac.split(whereSeparator: { $0 == ":" || $0 == "-" }).compactMap { UInt8($0, radix: 16) }
        guard bytes.count == 6 else { return nil }
        var data = Data(repeating: 0xFF, count: 6)
        for _ in 0..<16 { data.append(contentsOf: bytes) }
        return data
    }

    static func targets(knownHosts: [String]) -> [String] {
        var list = ["255.255.255.255"]
        for host in knownHosts {
            let parts = host.split(separator: ".").compactMap { Int($0) }
            guard parts.count == 4 else { continue }
            if parts[0] == 100 && (64...127).contains(parts[1]) { continue }   // Tailscale: can't wake through it
            let broadcast = "\(parts[0]).\(parts[1]).\(parts[2]).255"
            if !list.contains(broadcast) { list.append(broadcast) }
            if !list.contains(host) { list.append(host) }
        }
        return list
    }

    private static let queue = DispatchQueue(label: "deskport.wol")

    static func send(macs: [String], knownHosts: [String]) {
        let packets = macs.compactMap(packet(for:))
        guard !packets.isEmpty else { return }
        for target in targets(knownHosts: knownHosts) {
            for port: NWEndpoint.Port in [9, 7] {
                let connection = NWConnection(host: NWEndpoint.Host(target), port: port, using: .udp)
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        // Three rounds: UDP can drop, and some adapters need a second packet.
                        for round in 0..<3 {
                            queue.asyncAfter(deadline: .now() + .milliseconds(150 * round)) {
                                for packet in packets { connection.send(content: packet, completion: .idempotent) }
                            }
                        }
                        queue.asyncAfter(deadline: .now() + 1) { connection.cancel() }
                    case .failed, .waiting:
                        connection.cancel()
                    default:
                        break
                    }
                }
                connection.start(queue: queue)
            }
        }
    }
}
