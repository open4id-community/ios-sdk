# Open4ID iOS SDK Minimal Example (Objective-C)

Pure Objective-C port of `examples/ios-sdk-minimal/`. Demonstrates consuming
the `Open4IDSDK` and optional `Open4IDAuthBridge` products from a **pure ObjC
iOS app** — no Swift, no SwiftUI. Uses `UIKit` and the SDK's `@objc`
completion-handler surface.

## What it shows

- `Open4IDAuthBridge` owns the auth lifecycle: immutable configuration,
  validation, bootstrap, StoreKit store creation before bootstrap, login
  dialog, session/tracking/payments/entitlements operations, and semantic
  events (`auth.bootstrapSucceeded`, `auth.signedIn`, `auth.stateChanged`,
  `entitlements.changed`, `payment.result`, …)
- Configuration from editable fields; changing a field resets and recreates
  the bridge (a started bridge's configuration is immutable)
- `bootstrap` against the live Core API node
- Guest sign-in, email/password sign-in, register, forgot-password via the
  bridge; raw social and password-reset operations via the documented
  `bridge.client` host seam
- GitHub and Apple sign-in via `ASWebAuthenticationSession` (SDK-owned web
  flows)
- Google sign-in via an app-local `Open4IDAuthClient` subclass
  (`Open4IDSocialClient`, Google Sign-In SDK override) injected through
  `configuration.googleAuthorizationProvider`
- Login dialog presented through `[bridge showLogin]`
- Session refresh, get-user, sign-out, delete account
- Semantic event stream updating the session and paid-state labels
- Auto start + bootstrap + one fire-and-forget `appOpen()` ping per launch
- Payments (App Store) through the bridge's built-in store
  (`bridge.storeKitStore`): shop rows, StoreKit purchase pipeline
  (`purchaseProduct:completion:`), interactive restore
  (`restorePurchasesInteractiveWithCompletion:`), entitlement ledger
  (`refreshEntitlementsWithCompletion:`), host-owned Buy buttons
- Live **Paid state** row driven by `entitlements.changed`: the SDK
  rehydrates paid state once per process after the first bootstrap, and the
  session persists in the Keychain by default — the same player (guest
  included) and their purchases come back after a relaunch or an
  uninstall/reinstall

## Files

| File | Purpose |
|------|---------|
| `main.m` | App entry point (`UIApplicationMain`) |
| `AppDelegate.h/.m` | App delegate; owns the app-local Google provider (`Open4IDSocialClient`) injected into the bridge config |
| `ViewController.h/.m` | Main UI: config fields, bridge lifecycle + semantic event sink, action buttons, session label, log console |
| `Open4IDSocialClient.h/.m` | `Open4IDAuthClient` subclass overriding the Google code-acquisition seam |
| `Open4IDSDKModule/module.modulemap` | Clang module map bridging the core XCFramework's Swift-generated header so pure-ObjC consumers can `@import Open4IDSDK;`; `Open4IDSDK-Swift.h` inside it is a symlink to the 1.2.0 slice's header |
| `Open4IDAuthBridgeModule/module.modulemap` | Clang module map bridging the optional bridge XCFramework's Swift-generated header so pure-ObjC consumers can `@import Open4IDAuthBridge;`; `Open4IDAuthBridge-Swift.h` inside it is a symlink to the 1.2.0 slice's header |
| `Info.plist` | App bundle config, custom URL scheme for callbacks |
| `ios-sdk-minimal-objc.xcodeproj/` | Xcode project (links `Open4IDSDK-1.2.0.xcframework` + `Open4IDAuthBridge-1.2.0.xcframework` + SPM `GoogleSignIn-iOS`) |

## Building

1. Open `examples/ios-sdk-minimal-objc/ios-sdk-minimal-objc.xcodeproj` in Xcode.
2. Select a device or simulator target.
3. Build and run.

The SDK is linked as the prebuilt **XCFrameworks** at the repo root
(`../../Open4IDSDK-1.2.0.xcframework` and
`../../Open4IDAuthBridge-1.2.0.xcframework`); the project's
`-fmodule-map-file` build settings point Clang at
`Open4IDSDKModule/module.modulemap` and
`Open4IDAuthBridgeModule/module.modulemap` so `@import Open4IDSDK;` and
`@import Open4IDAuthBridge;` resolve. The `GoogleSignIn-iOS` package is
fetched remotely via SPM for the Google sign-in override. The shared scheme
pins the StoreKit test configuration `examples/Open4IDStoreConfig.storekit`,
so simulator runs resolve the shop products locally.

For hosted apps consuming the published SwiftPM packages instead of repo-root
XCFrameworks, see the Axmol `SampleProject` and the SwiftPM wiring in
`README.md` at the repo root.

## Local-stack runs

Launch-time environment variables pre-fill the config fields (same hook as
the Swift sibling sample): `SIMCTL_CHILD_OPEN4ID_ENDPOINT`,
`SIMCTL_CHILD_OPEN4ID_PORTAL_ORIGIN`, and `SIMCTL_CHILD_OPEN4ID_AUTOTEST`
(`facebook` | `github` | `apple`) auto-runs one web flow five seconds after
start. `OPEN4ID_AUTOTEST=payments|restore|restore-after-delete` runs the
payments rehearsals. The `Portal origin` field configures the origin hosting
the per-app `/facebook-callback/<bundle id>` and sibling bridges.

## Bridge wiring from ObjC

```objc
Open4IDAuthBridgeConfiguration *config =
    [[Open4IDAuthBridgeConfiguration alloc]
        initWithAppId:@"app_..."
          environment:@"development"
         publicSdkKey:@"sdk_pk_..."
             endpoint:@"https://id.open4id.com/api"
         portalOrigin:@"https://portal.open4id.com"
          redirectUri:@"com.example.app://open4id/callback"
             bundleId:@"com.example.app"];
config.googleAuthorizationProvider = socialClient; // app-local Google provider
config.presenterProvider = ^UIViewController * _Nullable { return weakSelf; };

Open4IDAuthBridge *bridge = [[Open4IDAuthBridge alloc] initWithConfiguration:config];
bridge.onEvent = ^(NSString *event, NSDictionary<NSString *, id> *payload) {
    // Semantic events only — never Lua ids or publisher credentials.
};
[bridge startWithCompletion:^(NSError * _Nullable error) {
    if (error) {
        // error.userInfo[@"key"]: bridge.invalid_configuration,
        // bridge.not_configured, or an SDK error
        return;
    }
}];
```

`startWithCompletion:` is idempotent: a second call on a started bridge
completes immediately. Raw operations the bridge does not wrap (social
sign-in providers, password reset) are called on the public `bridge.client`
seam. The bridge sets the SDK presentation anchor internally from
`presenterProvider`'s `view.window`.

Errors bridge as `NSError` with the SDK's domain, the integer `error_code`
as the code, and the stable key in `userInfo[@"key"]`
(e.g. `client.auth.invalid_request`, `client.auth.provider_unavailable`).

## Login dialog from ObjC

The **Open login dialog** button calls `[bridge showLogin]`. The bridge
binds its last bootstrap, resolves the presenter through
`configuration.presenterProvider`, and presents the same centered-card
dialog as the Swift sample. Sign-in/sign-out/delete outcomes arrive through
the bridge's semantic events (`auth.signedIn`, `auth.signedOut`,
`auth.accountDeleted`); `[bridge hideLogin]` closes it on demand.

## Payments (App Store) from ObjC

The bridge creates the built-in StoreKit store before bootstrap and exposes
it through `bridge.storeKitStore`, so the sample stays pure Objective-C
with **zero Swift files** — StoreKit 2 is a Swift-only API and the SDK owns
that side. The sample only renders host-owned Buy buttons from the rows
`loadProducts:` returns and reports outcomes through the bridge's semantic
events (`payment.result`).

```objc
// Shop rows: catalog joined with StoreKit products (name/price); the
// scheme's StoreKit configuration locally, the App Store sandbox on device.
Open4IDStoreKitPayments *store = [bridge storeKitStore];
[store loadProducts:^(NSArray<Open4IDStoreProduct *> *products, NSError *error) { ... }];

// Buy: the bridge runs sheet → verify → finish; the host renders the outcome.
[bridge purchaseProduct:row.product.productId
             completion:^(Open4IDPurchaseOutcome *outcome, NSError *error) { ... }];

// Restore: asks the App Store account first (may show the store sign-in
// sheet), then repairs the ledger.
[bridge restorePurchasesInteractiveWithCompletion:^(RestoreResult *result, NSError *error) {
    // error.userInfo[@"key"] == @"client.payment.store_sign_in_cancelled"
    // when the player dismissed the sheet: nothing was submitted.
}];

// Entitlement ledger (also refreshes the live Paid state row).
[bridge refreshEntitlementsWithCompletion:^(EntitlementSnapshot *snapshot, NSError *error) { ... }];
```

A purchase that has no session signs in as a guest automatically, which
requires guest login to be enabled for the application. Products resolve
through the scheme's StoreKit test configuration
(`examples/Open4IDStoreConfig.storekit`) on the simulator and through the
App Store sandbox on a real device. `OPEN4ID_AUTOTEST=payments` auto-runs
the rehearsal (shop load + purchase of the first resolvable row; the
StoreKit sheet still needs the human's confirm), `OPEN4ID_AUTOTEST=restore`
auto-runs the interactive restore (the same call as the Restore button,
including the App Store account sync), and
`OPEN4ID_AUTOTEST=restore-after-delete` deletes the current player first so
the store proof has to move the purchase to a fresh guest.

## Notes

- `Open4IDAuthBridge` is additive and independent: the core `Open4IDSDK`
  facade is unchanged, and the auth bridge pulls no ads/UMP dependencies.
- Google sign-in requires the `GoogleSignIn-iOS` SPM package and a valid
  GCP iOS OAuth client ID. Without one, the Google button reports
  `provider_unavailable` by design.
- GitHub and Apple flows need the production Portal bridge deployed and
  provider-console callback URIs registered for the sample bundle ID.
