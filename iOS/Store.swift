import OSLog
import StoreKit
import SwiftUI

private let log = Logger(subsystem: "Deskport", category: "Store")

/// Deskport Pro, two auto-renewing plans in one subscription group:
/// - Monthly $0.99 with a 7-day free trial (an App Store introductory offer), the default choice.
/// - Yearly $5.99, billed up front, no trial.
/// Pairing is free; controlling a computer needs an active subscription or trial.
///
/// App Store Connect setup (once): Subscriptions > group "Deskport Pro" > both product ids below at the
/// same level (so switching is a crossgrade at the next renewal). Monthly: $0.99, Introductory Offer
/// Free, 1 week, new subscribers. Yearly: $5.99. Local testing uses Deskport.storekit.
@MainActor
final class Store: ObservableObject {
    nonisolated static let monthlyID = "deskport.pro.monthly"
    nonisolated static let yearlyID = "deskport.pro.yearly"
    nonisolated static let productIDs: Set<String> = [monthlyID, yearlyID]

    @Published private(set) var monthly: Product?
    @Published private(set) var yearly: Product?
    /// The plan picked on the paywall.
    @Published var selectedID = Store.monthlyID
    /// Kept for callers that only need "the" subscription (status, display price): the monthly plan.
    var product: Product? { monthly ?? yearly }
    var selected: Product? { selectedID == Self.yearlyID ? yearly : monthly }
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
            let products = try await Product.products(for: Self.productIDs)
            monthly = products.first { $0.id == Self.monthlyID }
            yearly = products.first { $0.id == Self.yearlyID }
            // Trial eligibility is per subscription group: one free week per Apple ID, whichever plan.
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
        guard productIDs.contains(transaction.productID), transaction.revocationDate == nil else { return false }
        if let expiry = transaction.expirationDate, expiry < .now { return false }
        return true
    }

    func purchase() async {
        guard let product = selected else { await load(); return }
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

    private var monthlyPrice: String { store.monthly?.displayPrice ?? "$0.99" }
    private var yearlyPrice: String { store.yearly?.displayPrice ?? "$5.99" }
    private var yearlyPicked: Bool { store.selectedID == Store.yearlyID }
    /// The free week applies to the monthly plan only.
    private var trialApplies: Bool { store.trialEligible && !yearlyPicked }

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
                         ? "Then \(monthlyPrice) a month, or \(yearlyPrice) a year. Cancel anytime in Settings."
                         : "\(monthlyPrice) a month or \(yearlyPrice) a year. Cancel anytime in Settings.")
                        .multilineTextAlignment(.center)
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

                VStack(spacing: 10) {
                    planCard(id: Store.monthlyID, title: "Monthly",
                             detail: store.trialEligible ? "7 days free, then \(monthlyPrice)/month" : "\(monthlyPrice)/month",
                             badge: store.trialEligible ? "FREE WEEK" : nil)
                    planCard(id: Store.yearlyID, title: "Yearly",
                             detail: "\(yearlyPrice)/year · billed today", badge: savingsBadge)
                }
                .frame(maxWidth: 360)

                VStack(spacing: 12) {
                    Button {
                        working = true
                        Task { await store.purchase(); working = false }
                    } label: {
                        Group {
                            if working { ProgressView() }
                            else if trialApplies { Text("Start Free Trial") }
                            else if yearlyPicked { Text("Subscribe for \(yearlyPrice)/year") }
                            else { Text("Subscribe for \(monthlyPrice)/month") }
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
                    Text(trialApplies
                         ? "Payment of \(monthlyPrice) is charged to your Apple ID when the 7-day trial ends. The subscription renews monthly unless cancelled at least 24 hours before the end of the current period."
                         : "Payment is charged to your Apple ID at confirmation. The subscription renews \(yearlyPicked ? "yearly" : "monthly") unless cancelled at least 24 hours before the end of the current period.")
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

    /// "SAVE 50%": the yearly price against twelve monthly payments, from the real App Store prices.
    private var savingsBadge: String? {
        guard let m = store.monthly?.price, let y = store.yearly?.price, m > 0 else { return "SAVE 50%" }
        let yearOfMonths = NSDecimalNumber(decimal: m * 12).doubleValue
        let percent = Int(((1 - NSDecimalNumber(decimal: y).doubleValue / yearOfMonths) * 100).rounded())
        return percent >= 5 ? "SAVE \(percent)%" : nil
    }

    private func planCard(id: String, title: String, detail: String, badge: String?) -> some View {
        let picked = store.selectedID == id
        return Button {
            store.selectedID = id
        } label: {
            HStack(spacing: 12) {
                Image(systemName: picked ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(picked ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline).foregroundStyle(.primary)
                    Text(detail).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if let badge {
                    Text(badge)
                        .font(.caption2.bold())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.accentColor.opacity(0.18)))
                        .foregroundStyle(.tint)
                }
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(.secondarySystemBackground)))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(picked ? Color.accentColor : Color.clear, lineWidth: 2))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(picked ? .isSelected : [])
    }

    private func feature(_ symbol: String, _ text: String) -> some View {
        Label { Text(text) } icon: { Image(systemName: symbol).foregroundStyle(.tint).frame(width: 28) }
    }
}
