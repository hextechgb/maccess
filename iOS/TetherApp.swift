import SwiftUI

@main
struct TetherApp: App {
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .onOpenURL { url in
                    if let info = PairingInfo.parse(url.absoluteString) { model.pair(with: info) }
                }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: model.resume()
            case .background: model.client.disconnect()
            default: break
            }
        }
    }
}

struct RootView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if model.pairing == nil {
            PairingView()
        } else {
            RemoteView(client: model.client)
        }
    }
}

/// App-wide state: pairing, armed modifier keys, control preferences.
final class AppModel: ObservableObject {
    @Published private(set) var pairing: PairingInfo?
    /// One-shot modifiers armed from the toolbar; applied to the next key or click.
    @Published var armed: Modifiers = []
    @Published var showSoftKeyboard = false
    @Published var keyCaptureActive = true
    @Published var screenAsTrackpad: Bool { didSet { defaults.set(screenAsTrackpad, forKey: "screenAsTrackpad") } }
    @Published var sensitivity: Double { didSet { defaults.set(sensitivity, forKey: "sensitivity") } }

    let client = RemoteClient()
    private let defaults = UserDefaults.standard
    private static let pairingService = "tether.pairing"

    init() {
        screenAsTrackpad = defaults.bool(forKey: "screenAsTrackpad")
        sensitivity = defaults.object(forKey: "sensitivity") as? Double ?? 1.0
        if let data = Keychain.get(service: Self.pairingService),
           let saved = try? JSONDecoder().decode(PairingInfo.self, from: data) {
            pairing = saved
            client.connect(to: saved)
        }
    }

    func pair(with info: PairingInfo) {
        client.disconnect()
        if let data = try? JSONEncoder().encode(info) { Keychain.set(data, service: Self.pairingService) }
        pairing = info
        client.connect(to: info)
    }

    func unpair() {
        client.disconnect()
        Keychain.delete(service: Self.pairingService)
        if let id = pairing?.id { UnlockPasswordStore.delete(account: id) }
        pairing = nil
    }

    func resume() {
        if let pairing { client.connect(to: pairing) }
    }

    // MARK: Input helpers

    func send(_ event: InputEvent) { client.send(event) }

    /// Consumes the armed modifiers (used by clicks).
    func takeModifiers() -> Modifiers {
        let m = armed
        if !m.isEmpty { DispatchQueue.main.async { self.armed = [] } }
        return m
    }

    func press(_ code: UInt16, _ modifiers: Modifiers = []) {
        client.send(.keyPress(code: code, modifiers: modifiers.union(takeModifiers())))
    }

    func toggle(_ modifier: Modifiers) {
        if armed.contains(modifier) { armed.remove(modifier) } else { armed.insert(modifier) }
    }

    /// Text from the on-screen keyboard. With a modifier armed, a single character becomes a shortcut.
    func typed(_ text: String) {
        if text == "\n" { press(MacKey.returnKey); return }
        if !armed.isEmpty, text.count == 1, let ch = text.first, let stroke = MacKey.usKeystroke(for: ch) {
            press(stroke.code, stroke.shift ? [.shift] : [])
            return
        }
        client.send(.text(text))
    }
}
