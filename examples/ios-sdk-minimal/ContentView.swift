import SwiftUI
import os
import Open4IDSDK

/// Mirrors `examples/android-sdk-minimal`: editable configuration fields,
/// the same action order (bootstrap, social row, refresh, credentials,
/// user, sign-out, delete), and an append-only log console.
struct ContentView: View {

    // MARK: - Configuration (dev fixtures; the sample bundle id
    // com.open4id.example.ios is registered on the development application)

    @State private var appId = "app_4a17c6406abaefdf0d9a705e7175b37c"
    @State private var environment = "development"
    @State private var publicSdkKey = "sdk_pk_1c91d1ee8bcf04e9226c09f291bd18c21ceeaa6f61b34203"
    @State private var endpoint = "https://id.open4id.com/api"
    /// Portal origin hosting the per-app social bridges (GitHub/Facebook/
    /// Apple callback pages). Defaults to the production Portal; override
    /// via OPEN4ID_PORTAL_ORIGIN for local development runs.
    @State private var portalOrigin =
        ProcessInfo.processInfo.environment["OPEN4ID_PORTAL_ORIGIN"] ?? "https://app.open4id.com"
    @State private var redirectUri = "com.open4id.example.ios://open4id/callback"
    @State private var bundleId = "com.open4id.example.ios"
    /// The GCP iOS-type Google OAuth client (same project as the Web
    /// client). GoogleSignIn-iOS requires it; empty keeps the typed
    /// `provider_unavailable` Google button.
    @State private var googleIosClientId =
        "240704269959-fgo38gpqj16f9ompn9kb1mcej1e4fo84.apps.googleusercontent.com"

    // MARK: - Credentials

    @State private var email = ""
    @State private var password = ""
    @State private var emailField = ""

    // MARK: - Session + log

    @State private var sessionText = "not signed in"
    @State private var logLines: [String] = ["[open4id-minimal] Ready."]
    @State private var busy = false

    // MARK: - Login UI (phase 13)

    @State private var showLoginUI = false
    @State private var authModel = Open4IDAuthViewModel()

    /// Logs the login-UI host callbacks into the shared console, mirroring
    /// the Android sample's listener wiring.
    private final class SampleAuthListener: Open4IDAuthViewModel.Listener {
        var onEvent: ((String) -> Void)?
        func onSignedIn(provider: String) {
            onEvent?("login ui: signed in provider=\(provider)")
        }
        func onSignedOut() {
            onEvent?("login ui: signed out")
        }
        func onAccountDeleted() {
            onEvent?("login ui: account deleted")
        }
    }

    @State private var authListener = SampleAuthListener()

    // MARK: - Payments (App Store)

    /// One Keychain store instance reused by every `configure` call: the
    /// session (and the guest/player identity behind it) survives relaunches,
    /// so the server ledger keeps binding grants to the same player,
    /// consumable deliveries stay idempotent, and the SDK's launch restore
    /// finds the player without needing store proofs.
    private let sessionStore = KeychainSessionStore()

    /// Live paid-state line for the Payments section, driven by
    /// `entitlements().onChanged`: the SDK refreshes it on purchase, on the
    /// automatic launch restore, and on sign-in/sign-out.
    @State private var paidText = "unknown (not fetched)"
    @State private var paidUnsubscribe: (() -> Void)?

    /// Shop rows from the SDK's built-in store: the `app_store` catalog rows
    /// joined with the StoreKit products (name/price). The sample renders one
    /// Buy button per row; the SDK owns everything behind the button. There
    /// is no shop view in the SDK on purpose — the shop UI stays host-owned.
    @State private var shopRows: [Open4IDStoreProduct] = []

    /// Console mirror for automated verification (simulator unified log:
    /// `subsystem == "com.open4id.example.ios"`).
    private let console = Logger(subsystem: "com.open4id.example.ios",
                                 category: "minimal")

    var body: some View {
        NavigationStack {
            Form {
                Section("Configuration") {
                    field("App ID", $appId)
                    field("Environment", $environment)
                    field("Public SDK key", $publicSdkKey)
                    field("Endpoint", $endpoint)
                    field("Portal origin", $portalOrigin)
                    field("Redirect URI", $redirectUri)
                    field("Bundle ID", $bundleId)
                    field("Google iOS client ID", $googleIosClientId)
                }

                Section("Bootstrap") {
                    Button("Load bootstrap") { run(loadBootstrap) }
                    Button("Start (one call)") { run(startClient) }
                }

                Section("Social") {
                    Button("Sign in with Google") { run(signInGoogle) }
                    Button("Continue as guest") { run(continueAsGuest) }
                    Button("Sign in with GitHub") { run(signInGitHub) }
                    Button("Sign in with Facebook") { run(signInFacebook) }
                    Button("Sign in with Apple") { run(signInApple) }
                }

                Section("Session") {
                    Button("Refresh session") { run(refreshSession) }
                    LabeledContent("Session", value: sessionText)
                    Button("Sign out") { run(signOut) }
                    Button("Delete account", role: .destructive) { run(deleteAccount) }
                }

                Section("Email / password") {
                    field("Email", $email)
                    SecureField("Password", text: $password)
                    Button("Sign in") { run(signInPassword) }
                    field("Email", $emailField)
                    HStack {
                        Button("Register") { run(register) }
                        Button("Forgot password") { run(requestReset) }
                    }
                }

                Section("Account") {
                    Button("Get user") { run(getUser) }
                }

                Section("Payments (App Store)") {
                    Button("Load shop (SDK store)") { run(loadShop) }
                    ForEach(shopRows, id: \.product.productId) { row in
                        Button("Buy \(row.product.productId) [\(row.product.type)]"
                               + (row.displayPrice.map { " \($0)" } ?? "")) {
                            run { try await buy(row) }
                        }
                        .disabled(!row.isResolvable)
                    }
                    Button("Restore purchases") { run(restorePurchases) }
                    Button("Entitlements (ledger)") { run(refreshEntitlements) }
                    LabeledContent("Paid state", value: paidText)
                    LabeledContent("StoreKit", value: "\(shopRows.count) products")
                }

                Section("Login UI") {
                    Button("Open login dialog") {
                        prepareLoginUI()
                        showLoginUI = true
                    }
                    LabeledContent("Locale", value: "en")
                }

                Section("Log") {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(logLines.enumerated()), id: \.offset) { _, line in
                                Text(line)
                                    .font(.system(size: 11, design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .frame(minHeight: 180)
                }
            }
            .navigationTitle("Open4ID Minimal")
            .disabled(busy)
            .open4IDLoginSheet(isPresented: $showLoginUI, model: authModel)
        }
        .onAppear {
            authListener.onEvent = { line in
                append(line)
                if line.contains("signed in provider=") {
                    if let session = appClient.getSession() {
                        sessionText = "sub=\(session.userId) scope=\(session.scope)"
                    }
                } else if line.contains("signed out") || line.contains("account deleted") {
                    sessionText = "not signed in"
                }
            }
            authModel.addListener(authListener)
            // Paid state updates itself: purchases, the SDK's automatic
            // launch restore, and sign-in/sign-out all land here. The SDK
            // rehydrates grants once per process after the first bootstrap,
            // so this flips back to paid shortly after a relaunch.
            paidUnsubscribe = appClient.entitlements().onChanged { snapshot in
                DispatchQueue.main.async {
                    paidText = Self.paidDescription(snapshot)
                }
            }
            paidText = Self.paidDescription(appClient.entitlements().current())
            // One event stream (0.8.8): auth, products, entitlements,
            // purchase, restore, and StoreKit transaction changes arrive in
            // one block on the callback queue (main by default), so a host
            // does not need four listeners plus its own event bus. Additive:
            // the typed listeners here still fire.
            appClient.onEvent = { event in
                append("event \(event)")
                if event.kind == .entitlements {
                    paidText = Self.paidDescription(appClient.entitlements().current())
                }
            }
            // The GitHub/Apple web sessions present from the first scene window.
            appClient.setPresentationAnchor {
                UIApplication.shared.connectedScenes
                    .compactMap { ($0 as? UIWindowScene)?.keyWindow }
                    .first
            }
            // Auto configure + bootstrap on launch (same behavior as the
            // sibling minimal samples) so a device/simulator launch proves
            // the live path in the console without tapping anything.
            Task {
                do {
                    try configureClient()
                    // App-open analytics: one fire-and-forget cold-start
                    // ping per launch feeds the dashboard's opens/devices.
                    // It never fails and never blocks — every error resolves
                    // normally — so the startup path stays untouched. The
                    // configure above authorizes it (public SDK key, exactly
                    // like bootstrap).
                    await appClient.appOpen()
                    append("appOpen ping sent (fire-and-forget)")
                    // One call enables the whole payment feature: products
                    // from the SDK catalog request, the StoreKit purchase
                    // pipeline, the restore proof source, and the
                    // Transaction.updates listener. The Buy buttons below
                    // stay host-owned.
                    let store = appClient.storeKitPayments()
                    // Ask-to-buy approvals and cross-device buys complete
                    // outside the Buy button's pipeline; the SDK verifies
                    // and finishes them automatically and reports the
                    // outcome here.
                    store.onTransactionUpdate = { outcome in
                        if outcome.isVerified {
                            append("update \(outcome.productId): verified — granted "
                                + "(ask-to-buy approval or cross-device buy); "
                                + "refresh entitlements")
                        } else {
                            append("update \(outcome.productId): \(outcome.kind)")
                        }
                    }
                    let bootstrap = try await appClient.bootstrap()
                    append("bootstrap ok: app=\(bootstrap.displayName ?? bootstrap.appId) "
                        + "google=\(bootstrap.login.google.enabled)")
                    // The login-UI model tracks this bootstrap + client.
                    authModel.setBootstrap(bootstrap)
                    // Phase-12 posture row: the App Attest probe is audit-only.
                    let report = await Attestation.collect()
                    append("attestation: \(report.verdict.rawValue) (\(report.reason ?? "-"))")
                    // Debug hook for automated verification: launch with
                    // SIMCTL_CHILD_OPEN4ID_AUTOTEST=github|facebook|apple to
                    // auto-run one web flow, =payments to auto-run the
                    // payment rehearsal (catalog + StoreKit products +
                    // purchase of the first one_time row; the StoreKit sheet
                    // needs the human's confirm in DeviceHub), or =restore to
                    // run the interactive restore (same call as the button,
                    // including the App Store account sync).
                    if let autotest = ProcessInfo.processInfo.environment["OPEN4ID_AUTOTEST"] {
                        try await Task.sleep(nanoseconds: 5_000_000_000)
                        if autotest == "github" {
                            try await signInGitHub()
                        } else if autotest == "facebook" {
                            try await signInFacebook()
                        } else if autotest == "apple" {
                            try await signInApple()
                        } else if autotest == "github-ephemeral" {
                            appClient.setPrefersEphemeralWebSessions(true)
                            try await signInGitHub()
                        } else if autotest == "restore" {
                            append("autotest: interactive restore (store sync)")
                            try await restorePurchases()
                        } else if autotest == "payments" {
                            try await loadShop()
                            try await Task.sleep(nanoseconds: 10_000_000_000)
                            if let row = shopRows.first(where: { $0.isResolvable }) {
                                append("autotest: buying \(row.product.productId)")
                                try await buy(row)
                            }
                        }
                    }
                } catch {
                    append("bootstrap failed: \(Self.describe(error))")
                }
            }
        }
    }

    private func field(_ title: String, _ text: Binding<String>) -> some View {
        LabeledContent(title) {
            TextField("", text: text)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
        }
    }

    // MARK: - Actions

    private func run(_ action: @escaping () async throws -> Void) {
        busy = true
        Task {
            defer { busy = false }
            do {
                try configureClient()
                try await action()
            } catch {
                append("failed: \(Self.describe(error))")
            }
        }
    }

    /// Typed-error detail for the log console: stable key plus field errors
    /// (e.g. `popup_blocked ["presentationAnchor": "required"]`), so a
    /// failure names its exact gate.
    private static func describe(_ error: Error) -> String {
        var detail = "\(error)"
        if let sdkError = error as? SdkError,
           let fields = sdkError.errorUserInfo["field_errors"] as? [String: String],
           !fields.isEmpty {
            detail += " \(fields)"
        }
        return detail
    }

    private func configureClient() throws {
        if let social = appClient as? Open4IDSocialClient {
            social.setGoogleIosClientId(googleIosClientId)
        }
        try appClient.configure(appId: appId,
                                environment: environment,
                                publicSdkKey: publicSdkKey,
                                endpoint: endpoint,
                                redirectUri: redirectUri,
                                bundleId: bundleId,
                                store: sessionStore)
        // Never resets session state, so this is safe on every configure.
        try appClient.setPortalOrigin(portalOrigin)
    }

    /// One-line paid-state summary for the Payments section.
    private static func paidDescription(_ snapshot: EntitlementSnapshot?) -> String {
        guard let snapshot else { return "unknown (not fetched)" }
        guard !snapshot.entitlements.isEmpty else { return "none" }
        let list = snapshot.entitlements
            .map { "\($0.key) [\($0.state)]" }
            .sorted()
            .joined(separator: ", ")
        return "\(snapshot.entitlements.count) row(s): \(list)"
    }

    /// Binds the login-UI view model to the current client + bootstrap
    /// before the dialog opens (Android `setAuthClient` + `setBootstrap`).
    private func prepareLoginUI() {
        authModel.setLocale("en")
        authModel.appName = nil
        authModel.githubCallbackUri = nil
        authModel.facebookCallbackUri = nil
        authModel.appleReturnUri = nil
        authModel.setAuthClient(appClient)
        authModel.setBootstrap(appClient.getBootstrap())
        authModel.setMode(.signIn)
    }

    private func append(_ line: String) {
        logLines.append(line)
        print("[open4id-minimal] \(line)")
        console.notice("open4id-minimal: \(line, privacy: .public)")
        persistLog()
    }

    /// Mirrors the log console into Documents/open4id-log.txt so a device
    /// session can be inspected afterwards via
    /// `devicectl device copy from --domain-type appDataContainer`.
    private func persistLog() {
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("open4id-log.txt")
        try? logLines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    private func showSession(_ session: AuthSession) {
        sessionText = "sub=\(session.userId) scope=\(session.scope)"
        append("signed in: sub=\(session.userId)")
    }

    private func loadBootstrap() async throws {
        let bootstrap = try await appClient.bootstrap()
        append("bootstrap ok: app=\(bootstrap.displayName ?? bootstrap.appId) "
            + "google=\(bootstrap.login.google.enabled)")
    }

    /// One-call startup (SDK 0.8.0): store adapter → bootstrap → the launch
    /// restore bootstrap scheduled → guest sign-in only when nothing was
    /// restored. `sessionState` is the honest branch (`.expired` is still a
    /// session), and `hasStoredSession()` reports a previous run.
    private func startClient() async throws {
        let session = try await appClient.start()
        showSession(session)
        append("start ok: state=\(Self.sessionStateName(appClient.sessionState)) "
            + "stored=\(appClient.hasStoredSession())")
        // start() bootstraps internally, so bind the login UI to that
        // snapshot instead of fetching it twice.
        if let bootstrap = appClient.getBootstrap() {
            authModel.setBootstrap(bootstrap)
        }
    }

    private static func sessionStateName(_ state: Open4IDSessionState) -> String {
        switch state {
        case .none: return "none"
        case .guest: return "guest"
        case .authenticated: return "authenticated"
        case .expired: return "expired"
        @unknown default: return "unknown"
        }
    }

    private func signInGoogle() async throws {
        let session = try await appClient.signInWithGoogle()
        showSession(session)
    }

    private func continueAsGuest() async throws {
        let session = try await appClient.continueAsGuest()
        sessionText = "sub=\(session.userId) scope=\(session.scope)"
        append("guest ok: sub=\(session.userId) scope=\(session.scope)")
    }

    private func signInGitHub() async throws {
        let session = try await appClient.signInWithGitHub()
        showSession(session)
    }

    private func signInFacebook() async throws {
        let session = try await appClient.signInWithFacebook()
        showSession(session)
    }

    private func signInApple() async throws {
        let session = try await appClient.signInWithApple()
        showSession(session)
    }

    private func refreshSession() async throws {
        let session = try await appClient.refresh()
        append("refresh ok: sub=\(session.userId)")
    }

    private func signInPassword() async throws {
        let session = try await appClient.signInWithPassword(email: email, password: password)
        showSession(session)
    }

    private func register() async throws {
        try await appClient.register(email: emailField, password: password)
        append("register ok: verification email sent (generic response)")
    }

    private func requestReset() async throws {
        try await appClient.requestPasswordReset(email: emailField)
        append("reset email requested (generic response)")
    }

    private func getUser() async throws {
        let user = try await appClient.getUser()
        append("user: sub=\(user.sub)"
            + (user.email.map { " email=\($0)" } ?? "")
            + " verified=\(user.emailVerified)")
    }

    private func signOut() async throws {
        try await appClient.signOut()
        sessionText = "not signed in"
        append("signed out")
    }

    private func deleteAccount() async throws {
        try await appClient.deleteAccount()
        sessionText = "not signed in"
        append("account deleted")
    }

    // MARK: - Shop actions (host UI over the SDK store)

    /// Loads the shop through the SDK's built-in store: the catalog log comes
    /// from the SDK request (both stores), the Buy-button rows from
    /// `loadProducts()` — catalog rows joined with StoreKit products and
    /// prices (the scheme's StoreKit test configuration locally, the App
    /// Store sandbox on a real build).
    private func loadShop() async throws {
        let catalog = appClient.payments().products()
        let rows = catalog.enabled
            ? catalog.products.map { "\($0.productId)[\($0.platform)/\($0.type)]" }.sorted()
            : []
        append("payments catalog: enabled=\(catalog.enabled) rows=[\(rows.joined(separator: " "))]")
        shopRows = try await appClient.storeKitPayments().loadProducts()
        let described = shopRows.map { row in
            row.product.productId + " " + (row.displayPrice ?? "-")
        }
        append("storekit: \(shopRows.count) products \(described.joined(separator: ", "))")
    }

    /// Buys one row through the SDK's built-in store and logs the outcome.
    /// The row in hand is exactly what the user clicked — pass it as-is so
    /// the pipeline never re-looks it up against a possibly stale snapshot.
    /// The SDK ran the whole pipeline (StoreKit sheet → JWS proof → verify →
    /// finish); the sample only renders the result, like a game would.
    private func buy(_ row: Open4IDStoreProduct) async throws {
        let productId = row.product.productId
        let outcome = try await appClient.storeKitPayments().purchase(row.product)
        switch outcome.kind {
        case Open4IDPurchaseOutcome.verified:
            if let receipt = outcome.receipt {
                append("buy \(productId): verifyConsumable ok state=\(receipt.state) "
                    + "quantity=\(receipt.quantity) ref=\(receipt.transactionRef)")
            } else {
                let granted = outcome.entitlements
                    .map { "\($0.key) [\($0.state), expires=\($0.expiresAt ?? "-")]" }
                    .sorted()
                    .joined(separator: ", ")
                append("buy \(productId): verifyTransaction ok, "
                    + "\(outcome.entitlements.count) entitlement(s) \(granted)")
                // Re-subscribe hint: for a subscription the store account
                // already owns, Apple returns the existing transaction
                // WITHOUT a purchase sheet. An expired state means the
                // sandbox account owns a lapsed subscription (sandbox
                // 1-month ≈ 5 minutes).
                if outcome.entitlements.contains(where: { $0.state == "expired" }) {
                    append("storekit: no sheet shown — Apple's sandbox returned the "
                        + "subscription's existing (lapsed) transaction instead of the "
                        + "purchase sheet, so no new payment started. Known sandbox "
                        + "limitation; production resubscribes normally. To re-test: clear "
                        + "the sandbox tester's subscription history, or run via Xcode so "
                        + "the local StoreKit configuration applies (fresh sheet there).")
                }
            }
        case Open4IDPurchaseOutcome.pending:
            append("buy \(productId): pending (ask-to-buy)")
        default:
            append("buy \(productId): cancelled by user")
            if row.product.type == "subscription" {
                // Apple refuses a second purchase of a subscription the store
                // account still holds ("You're currently subscribed to this")
                // and surfaces it as userCancelled — no payment happens.
                append("storekit: Apple refused the second purchase — the store "
                    + "account still holds an active subscription for this product. "
                    + "It becomes re-purchasable once it lapses (sandbox 1-month ≈ "
                    + "5 minutes).")
            }
        }
    }

    /// User-initiated **Restore purchases**. The interactive variant asks the
    /// App Store account first (`AppStore.sync()`, which is what raises the
    /// store sign-in sheet after a reinstall) and only then repairs the
    /// ledger. The passive `payments().restore()` the launch bootstrap runs
    /// never prompts — that one is for the automatic path only.
    private func restorePurchases() async throws {
        do {
            let result = try await appClient.storeKitPayments().restoreInteractive()
            append("restore ok: verified=\(result.verified) rejected=\(result.rejected) "
                + "conflict=\(result.conflict) noProofs=\(result.proofsUnavailable) "
                + "storeSynced=\(result.storeSynced)")
        } catch let error as SdkStoreSignInCancelledError {
            // The player dismissed the sheet: nothing was submitted, so this
            // is not a failed restore and must not read as "no purchases".
            append("store: sign-in cancelled — nothing submitted (\(error.key))")
        }
    }

    private func refreshEntitlements() async throws {
        let snapshot = try await appClient.entitlements().refresh()
        let list = snapshot.entitlements
            .map { "\($0.key) [state=\($0.state), src=\($0.source), "
                + "product=\($0.productId ?? "-")]" }.sorted()
        append("entitlements: \(snapshot.entitlements.count) -> [\(list.joined(separator: " "))]")
    }
}
