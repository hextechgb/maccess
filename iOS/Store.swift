import OSLog
import StoreKit
import SwiftUI

private let log = Logger(subsystem: "Deskport", category: "Store")

/// Deskport Pro: one auto-renewing monthly subscription with a 7-day free trial (an App Store
/// introductory offer). Pairing is free; controlling a computer needs an active subscription or trial.
///
/// App Store Connect setup (once): Subscriptions > group "Deskport Pro" > product id below,
/// $0.99/month, Introductory Offer: Free, 1 week, new subscribers. Local testing uses Deskport.storekit.
@MainActor
final class Store: ObservableObject {
    nonisolated static let monthlyID = "deskport.pro.monthly"

    @Published private(set) var product: Product?
    @Published private(set) var isSubscribed = false
    @Published private(set) var trialEligible = true
    @Published private(set) var loaded = false
    @Published var errorMessage: String?

    private var updates: Task<Void, Never>?

    init() {
        updates = Task { [weak self] in
            for await result in Transaction.updates {
                if case .verified(let transaction) = result { await transaction.finish() }
                await self?.refresh()
            }
        }
        Task { await load() }
    }

    deinit { updates?.cancel() }

    func load() async {
        do {
            product = try await Product.products(for: [Self.monthlyID]).first
            if let subscription = product?.subscription {
                trialEligible = await subscription.isEligibleForIntroOffer
            }
        } catch {
            errorMessage = "Couldn't reach the App Store. Check your connection and try again."
        }
        await refresh()
        loaded = true
    }

    /// Entitlement comes only from verified App Store transactions on this Apple ID (works across devices
    /// and Family Sharing). Nothing is stored or checked on our side: there is no server.
    func refresh() async {
        var active = false
        for await result in Transaction.currentEntitlements {
            guard case .verified(let transaction) = result else {
                log.error("Unverified entitlement ignored")
                continue
            }
            if Self.isLive(transaction) { active = true }
        }
        // Second source: the subscription group's status. Right after a purchase the entitlement list can lag.
        if !active, let statuses = try? await product?.subscription?.status {
            active = statuses.contains {
                $0.state == .subscribed || $0.state == .inGracePeriod || $0.state == .inBillingRetryPeriod
            }
        }
        log.info("Subscription active: \(active)")
        // Don't flip back to the paywall straight after a confirmed purchase because of that lag.
        if active || !justPurchased { isSubscribed = active }
    }

    private var justPurchased = false

    #if DEBUG
    func debugUnlock() { justPurchased = true; isSubscribed = true }
    #endif

    private static func isLive(_ transaction: StoreKit.Transaction) -> Bool {
        guard transaction.productID == monthlyID, transaction.revocationDate == nil else { return false }
        if let expiry = transaction.expirationDate, expiry < .now { return false }
        return true
    }

    func purchase() async {
        guard let product else { await load(); return }
        do {
            switch try await product.purchase() {
            case .success(.verified(let transaction)):
                log.info("Purchase verified: \(transaction.productID)")
                if Self.isLive(transaction) {
                    justPurchased = true
                    isSubscribed = true
                }
                await transaction.finish()
                await refresh()
            case .success(.unverified(_, let error)):
                log.error("Purchase unverified: \(error.localizedDescription)")
                errorMessage = "The App Store couldn't verify this purchase: \(error.localizedDescription)"
            case .pending:
                errorMessage = "Your purchase is waiting for approval."
            case .userCancelled:
                log.info("Purchase cancelled")
            @unknown default:
                break
            }
        } catch {
            log.error("Purchase failed: \(error.localizedDescription)")
            errorMessage = error.localizedDescription
        }
    }

    func restore() async {
        do { try await AppStore.sync() } catch { errorMessage = error.localizedDescription }
        await refresh()
        if !isSubscribed { errorMessage = "No active Deskport subscription on this Apple ID." }
    }
}

/// Shown instead of the remote screen when there's no active subscription or trial.
struct PaywallView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var model: AppModel
    @State private var working = false

    private var price: String { store.product?.displayPrice ?? "$0.99" }

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                Image(systemName: "laptopcomputer.and.iphone")
                    .font(.system(size: 64, weight: .light))
                    .foregroundStyle(.tint)
                    .padding(.top, 40)
                VStack(spacing: 8) {
                    Text(store.trialEligible ? "Try Deskport free for 7 days" : "Continue with Deskport")
                        .font(.title.bold())
                        .multilineTextAlignment(.center)
                    Text(store.trialEligible
                         ? "Then \(price) a month. Cancel anytime in Settings."
                         : "\(price) a month. Cancel anytime in Settings.")
                        .foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 14) {
                    feature("display", "Live screen at up to 60 fps")
                    feature("hand.point.up.left", "Trackpad, full keyboard and shortcuts")
                    feature("lock.shield", "Direct and end-to-end encrypted")
                    feature("person.crop.circle.badge.xmark", "No account, no ads, no tracking")
                    feature("macbook.and.iphone", "Mac and Windows PC, as many as you like")
                }
                .frame(maxWidth: 360, alignment: .leading)

                VStack(spacing: 12) {
                    Button {
                        working = true
                        Task { await store.purchase(); working = false }
                    } label: {
                        Group {
                            if working { ProgressView() }
                            else { Text(store.trialEligible ? "Start Free Trial" : "Subscribe for \(price)/month") }
                        }
                        .frame(maxWidth: .infinity, minHeight: 28)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(working || !store.loaded)

                    Button("Restore Purchases") {
                        working = true
                        Task { await store.restore(); working = false }
                    }
                    .disabled(working)
                }
                .frame(maxWidth: 360)

                // Required by App Review for auto-renewing subscriptions.
                VStack(spacing: 6) {
                    Text("Payment is charged to your Apple ID when the trial ends. The subscription renews monthly unless cancelled at least 24 hours before the end of the current period.")
                        .multilineTextAlignment(.center)
                    HStack(spacing: 16) {
                        Link("Terms of Use", destination: URL(string: "https://deskport.app/terms")!)
                        Link("Privacy Policy", destination: URL(string: "https://deskport.app/privacy")!)
                    }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal)

                Button("Pair a different computer") { model.addingComputer = true }
                    .font(.footnote)
                    .padding(.bottom, 24)
                #if DEBUG
                // Xcode builds only: get past the paywall while testing. Not in TestFlight/App Store builds.
                Button("Skip (debug build)") { store.debugUnlock() }
                    .font(.footnote)
                    .foregroundStyle(.orange)
                #endif
            }
            .padding(.horizontal, 24)
        }
        .alert("Deskport", isPresented: Binding(get: { store.errorMessage != nil },
                                                set: { if !$0 { store.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(store.errorMessage ?? "")
        }
    }

    private func feature(_ symbol: String, _ text: String) -> some View {
        Label { Text(text) } icon: { Image(systemName: symbol).foregroundStyle(.tint).frame(width: 28) }
    }
}
