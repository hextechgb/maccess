import AppIntents
import Foundation
import Network
import StoreKit

// Siri and Shortcuts: "Lock my PC with Deskport", "Wake my Mac with Deskport", and actions for the
// Shortcuts app. Each one connects to the computer, sends one command and disconnects, without opening
// the app. Like the remote itself, they need an active subscription or trial.

// MARK: - Computer entity

struct ComputerEntity: AppEntity {
    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Computer")
    static var defaultQuery = ComputerQuery()

    var id: String
    var name: String
    var isWindows: Bool

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: isWindows ? "Windows PC" : "Mac")
    }

    init(_ computer: SavedComputer) {
        id = computer.id
        name = computer.name
        isWindows = computer.info.os == .windows
    }
}

struct ComputerQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [ComputerEntity] {
        ComputerStore.load().filter { identifiers.contains($0.id) }.map(ComputerEntity.init)
    }

    func suggestedEntities() async throws -> [ComputerEntity] {
        ComputerStore.load().filter(\.paired).map(ComputerEntity.init)
    }

    func defaultResult() async -> ComputerEntity? {
        QuickCommand.defaultComputer().map(ComputerEntity.init)
    }
}

// MARK: - Intents

struct LockComputerIntent: AppIntent {
    static var title: LocalizedStringResource = "Lock Computer"
    static var description = IntentDescription("Locks your Mac or PC.")

    @Parameter(title: "Computer") var computer: ComputerEntity?

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let target = try QuickCommand.resolve(computer)
        try await QuickCommand.send(.lock, to: target)
        return .result(dialog: "Locked \(target.name).")
    }
}

struct SleepDisplayIntent: AppIntent {
    static var title: LocalizedStringResource = "Sleep Computer Display"
    static var description = IntentDescription("Turns off your computer's display.")

    @Parameter(title: "Computer") var computer: ComputerEntity?

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let target = try QuickCommand.resolve(computer)
        try await QuickCommand.send(.sleepDisplay, to: target)
        return .result(dialog: "\(target.name)'s display is off.")
    }
}

struct WakeComputerIntent: AppIntent {
    static var title: LocalizedStringResource = "Wake Computer"
    static var description = IntentDescription(
        "Wakes your computer: turns its display on, or wakes it from sleep with Wake-on-LAN when it's on the same network.")

    @Parameter(title: "Computer") var computer: ComputerEntity?

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let target = try QuickCommand.resolve(computer)
        try await QuickCommand.requireSubscription()
        if let macs = target.macs, !macs.isEmpty {
            WakeOnLAN.send(macs: macs, knownHosts: target.info.hosts)
        }
        // Awake already (or once the magic packet lands): also turn the display on.
        do {
            try await QuickCommand.send(.wake, to: target, timeout: 10)
            return .result(dialog: "\(target.name) is awake.")
        } catch {
            if !(target.macs ?? []).isEmpty { return .result(dialog: "Sent a wake signal to \(target.name).") }
            throw error
        }
    }
}

struct PasteOnComputerIntent: AppIntent {
    static var title: LocalizedStringResource = "Paste on Computer"
    static var description = IntentDescription("Puts text on your computer's clipboard and pastes it where the cursor is.")

    @Parameter(title: "Text") var text: String
    @Parameter(title: "Computer") var computer: ComputerEntity?

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let target = try QuickCommand.resolve(computer)
        try await QuickCommand.send(clipboard: ClipboardMessage(text: text, paste: true), to: target)
        return .result(dialog: "Pasted on \(target.name).")
    }
}

struct DeskportShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: LockComputerIntent(),
                    phrases: ["Lock my computer with \(.applicationName)", "Lock my PC with \(.applicationName)",
                              "Lock my Mac with \(.applicationName)"],
                    shortTitle: "Lock Computer", systemImageName: "lock")
        AppShortcut(intent: WakeComputerIntent(),
                    phrases: ["Wake my computer with \(.applicationName)", "Wake my PC with \(.applicationName)",
                              "Wake my Mac with \(.applicationName)"],
                    shortTitle: "Wake Computer", systemImageName: "sun.max")
        AppShortcut(intent: SleepDisplayIntent(),
                    phrases: ["Sleep my computer's display with \(.applicationName)",
                              "Turn off my computer screen with \(.applicationName)"],
                    shortTitle: "Sleep Display", systemImageName: "moon")
        AppShortcut(intent: PasteOnComputerIntent(),
                    phrases: ["Paste on my computer with \(.applicationName)"],
                    shortTitle: "Paste on Computer", systemImageName: "doc.on.clipboard")
    }
}

// MARK: - One-shot connection

enum QuickCommandError: Error, CustomLocalizedStringResourceConvertible {
    case noComputer, notSubscribed, unreachable(String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .noComputer: return "Pair a computer in Deskport first."
        case .notSubscribed: return "Start your Deskport trial or subscription in the app first."
        case .unreachable(let name): return "Couldn't reach \(name). Is Deskport running there, and are you on the same network or Tailscale?"
        }
    }
}

enum QuickCommand {
    /// The computer last used in the app, else the first paired one.
    static func defaultComputer() -> SavedComputer? {
        let computers = ComputerStore.load().filter(\.paired)
        let current = UserDefaults.standard.string(forKey: "currentComputer")
        return computers.first { $0.id == current } ?? computers.first
    }

    static func resolve(_ entity: ComputerEntity?) throws -> SavedComputer {
        let computers = ComputerStore.load().filter(\.paired)
        if let entity, let match = computers.first(where: { $0.id == entity.id }) { return match }
        guard let fallback = defaultComputer() else { throw QuickCommandError.noComputer }
        return fallback
    }

    static func requireSubscription() async throws {
        #if DEBUG
        return   // Xcode builds: StoreKit testing isn't available outside the app's own run.
        #else
        for await result in Transaction.currentEntitlements {
            if case .verified(let t) = result, Store.productIDs.contains(t.productID), t.revocationDate == nil,
               (t.expirationDate ?? .distantFuture) > .now { return }
        }
        throw QuickCommandError.notSubscribed
        #endif
    }

    static func send(_ command: ControlCommand, to computer: SavedComputer, timeout: TimeInterval = 6) async throws {
        try await requireSubscription()
        try await QuickRunner(computer: computer, timeout: timeout) { $0.send(.control, json: command) }.run()
    }

    static func send(clipboard: ClipboardMessage, to computer: SavedComputer) async throws {
        try await requireSubscription()
        try await QuickRunner(computer: computer, timeout: 6) { $0.send(.clipboard, json: clipboard) }.run()
    }
}

/// Races every known address (and Bonjour for a Mac), authenticates as this paired phone,
/// runs `work` on the first connection that completes the handshake, then closes everything.
/// All mutable state is touched only on `queue`, so handing it to that queue's closures is safe.
private final class QuickRunner: @unchecked Sendable {
    private let computer: SavedComputer
    private let timeout: TimeInterval
    private let work: (SecureConnection) -> Void
    private let queue = DispatchQueue(label: "deskport.quick")
    private var racers: [SecureConnection] = []
    private var continuation: CheckedContinuation<Void, Error>?

    init(computer: SavedComputer, timeout: TimeInterval, work: @escaping (SecureConnection) -> Void) {
        self.computer = computer
        self.timeout = timeout
        self.work = work
    }

    func run() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { self.start(continuation) }
        }
    }

    private func start(_ continuation: CheckedContinuation<Void, Error>) {
        self.continuation = continuation
        guard let hostKey = computer.info.hostKeyData else { return finish(.unreachable(computer.name)) }
        let identity = DeviceIdentity.loadOrCreate()
        var endpoints: [NWEndpoint] = []
        if computer.info.os == .macos {
            endpoints.append(.service(name: computer.info.name, type: Deskport.serviceType, domain: "local.", interface: nil))
        }
        if let port = NWEndpoint.Port(rawValue: computer.info.port) {
            endpoints += computer.info.hosts.map { .hostPort(host: NWEndpoint.Host($0), port: port) }
        }
        for endpoint in endpoints {
            let channel = SecureConnection(NWConnection(to: endpoint, using: SecureConnection.tcpParameters()),
                                           role: .client(signer: identity, expectedHostKey: hostKey), queue: queue)
            racers.append(channel)
            channel.onReady = { [weak self, weak channel] _ in
                guard let self, let channel, self.continuation != nil else { return }
                channel.send(.hello, json: Hello(protocolVersion: Deskport.protocolVersion,
                                                 deviceName: "Deskport Shortcut"))
                self.work(channel)
                // Give the records time to leave before closing.
                self.queue.asyncAfter(deadline: .now() + 0.6) { self.finish(nil) }
            }
            channel.start()
        }
        queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
            guard let self else { return }
            self.finish(.unreachable(self.computer.name))
        }
    }

    private func finish(_ error: QuickCommandError?) {
        guard let continuation else { return }
        self.continuation = nil
        racers.forEach { $0.cancel() }
        racers = []
        if let error { continuation.resume(throwing: error) } else { continuation.resume() }
    }
}
