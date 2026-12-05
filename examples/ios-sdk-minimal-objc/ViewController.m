#import "ViewController.h"
#import "AppDelegate.h"
#import "Open4IDSocialClient.h"
@import Open4IDSDK;

NS_ASSUME_NONNULL_BEGIN

/// Mirrors `examples/ios-sdk-minimal/ContentView.swift`: editable
/// configuration fields, the same action order (bootstrap, social row,
/// refresh, credentials, user, sign-out, delete), and an append-only log
/// console. Pure Objective-C — no SwiftUI. StoreKit 2 is a Swift-only API,
/// so the payments feature lives in the SDK's built-in store
/// (`client.storeKitPayments`, SDK 0.6.0) — the same pattern
/// `examples/macos-sdk-minimal-objc` uses — and this sample only renders
/// host-owned Buy buttons from the `Open4IDStoreProduct` rows it returns.

/// SDK listeners and `@objc` completion handlers are delivered on the
/// client's callback queue — the main queue by default since 0.8.0
/// (`setCallbackQueue:`). `OnMain` stays as a cheap defensive hop for hosts
/// that changed the queue; this sample keeps the default.
static void OnMain(void (^block)(void)) {
    if ([NSThread isMainThread]) {
        block();
    } else {
        dispatch_async(dispatch_get_main_queue(), block);
    }
}

/// Typed-error detail for the log console: stable key (in
/// `NSLocalizedDescriptionKey` / `userInfo[@"key"]`) plus field errors, so a
/// failure names its exact gate. The proof value never reaches the string.
static NSString *DescribeError(NSError *error) {
    NSString *text = error.localizedDescription;
    id rawFields = [error.userInfo objectForKey:@"field_errors"];
    if ([rawFields isKindOfClass:[NSDictionary class]] &&
        [(NSDictionary *)rawFields count] > 0) {
        return [NSString stringWithFormat:@"%@ %@", text,
                (NSDictionary *)rawFields];
    }
    return text.length ? text : @"unknown error";
}

/// One-line paid-state summary for the Payments section. A `nil` snapshot
/// means "unknown" (not fetched yet) — never "not purchased".
static NSString *PaidStateDescription(EntitlementSnapshot * _Nullable snapshot) {
    if (!snapshot) {
        return @"unknown (not fetched)";
    }
    if (snapshot.entitlements.count == 0) {
        return @"none";
    }
    NSMutableArray<NSString *> *list = [NSMutableArray array];
    for (Entitlement *entitlement in snapshot.entitlements) {
        [list addObject:[NSString stringWithFormat:@"%@ [%@]",
                         entitlement.key, entitlement.state]];
    }
    [list sortUsingSelector:@selector(compare:)];
    return [NSString stringWithFormat:@"%lu row(s): %@",
            (unsigned long)snapshot.entitlements.count,
            [list componentsJoinedByString:@", "]];
}

/// One-line name for `sessionState`, so the log distinguishes "no session"
/// from "a session exists but its access token aged out" (which the SDK
/// rotates; it must never mint a new guest).
static NSString *SessionStateDescription(Open4IDSessionState state) {
    switch (state) {
        case Open4IDSessionStateNone: return @"none";
        case Open4IDSessionStateGuest: return @"guest";
        case Open4IDSessionStateAuthenticated: return @"authenticated";
        case Open4IDSessionStateExpired: return @"expired";
    }
    return @"unknown";
}

@interface ViewController ()

@property (strong, nonatomic) UIScrollView *scrollView;
@property (strong, nonatomic) UIView *formView;

/// Configuration fields
@property (strong, nonatomic) UITextField *appIdField;
@property (strong, nonatomic) UITextField *environmentField;
@property (strong, nonatomic) UITextField *publicSdkKeyField;
@property (strong, nonatomic) UITextField *endpointField;
@property (strong, nonatomic) UITextField *portalOriginField;
@property (strong, nonatomic) UITextField *redirectUriField;
@property (strong, nonatomic) UITextField *bundleIdField;
@property (strong, nonatomic) UITextField *googleIosClientIdField;

/// Credentials fields
@property (strong, nonatomic) UITextField *emailField;
@property (strong, nonatomic) UITextField *passwordField;
@property (strong, nonatomic) UITextField *emailField2; // for register/reset

/// Session + log
@property (strong, nonatomic) UILabel *sessionLabel;
@property (strong, nonatomic) UITextView *logView;
@property (strong, nonatomic) NSMutableArray<NSString *> *logLines;
@property (nonatomic, assign) BOOL busy;

/// Last fetched bootstrap (drives the login dialog's provider list).
@property (strong, nonatomic) Bootstrap *lastBootstrap;
/// Handle of the currently presented login dialog (close on demand).
@property (strong, nonatomic) Open4IDLoginDialogHandleObjC *loginDialogHandle;

/// Vertical stack holding every section (Auto Layout driven).
@property (strong, nonatomic) UIStackView *stackView;

/// Auth-state listener token (unsubscribe closure)
@property (strong, nonatomic) void (^ _Nullable authListenerUnsubscribe)(void);

/// Payments (App Store). The shop UI is host-owned: one Buy button per row
/// the SDK's built-in store returns.
@property (strong, nonatomic) NSArray<Open4IDStoreProduct *> *shopRows;
/// Buy button tag → shop row.
@property (strong, nonatomic) NSMutableDictionary<NSNumber *, Open4IDStoreProduct *> *rowsByTag;
@property (strong, nonatomic) UIStackView *buyButtonsStack;
/// SDK namespaces, cached once (stable for the client's lifetime, like the
/// payments/entitlements namespaces).
@property (strong, nonatomic) Open4IDPayments *payments;
@property (strong, nonatomic) Open4IDEntitlements *entitlements;
/// Unsubscribe handle for the entitlements listener (paid-state label).
@property (copy, nonatomic) void (^entitlementsUnsubscribe)(void);
/// Live paid-state row: purchases, the SDK's automatic launch restore, and
/// sign-in/sign-out all land here through `entitlements.onChanged`.
@property (strong, nonatomic) UILabel *paidLabel;
/// The SDK's built-in StoreKit store namespace (SDK 0.6.0
/// `auth.storeKitPayments()`): catalog → StoreKit products join, the whole
/// purchase pipeline, the restore proof source, and the Transaction.updates
/// listener.
@property (strong, nonatomic) Open4IDStoreKitPayments *paymentsStore;

@end

@implementation ViewController

static NSString *const kDefaultAppId = @"app_4a17c6406abaefdf0d9a705e7175b37c";
static NSString *const kDefaultEnvironment = @"development";
static NSString *const kDefaultPublicSdkKey =
    @"sdk_pk_1c91d1ee8bcf04e9226c09f291bd18c21ceeaa6f61b34203";
/// Dev fixture / launch-override defaults: `SIMCTL_CHILD_OPEN4ID_*`
/// environment variables pre-fill the config fields (same hook as the
/// Swift sibling sample) and `OPEN4ID_AUTOTEST` auto-runs one web flow
/// (`facebook`|`github`|`apple`) or the `payments` rehearsal.
static NSString *const kEnvEndpoint = @"OPEN4ID_ENDPOINT";
static NSString *const kEnvPortalOrigin = @"OPEN4ID_PORTAL_ORIGIN";
static NSString *const kEnvAutotest = @"OPEN4ID_AUTOTEST";

/// Launch-time field default (environment override pre-fills; empty keeps
/// the built-in fixture default).
static NSString *const kDefaultEndpoint = @"https://id.open4id.com/api";
static NSString *const kDefaultPortalOrigin = @"https://app.open4id.com";
static NSString *const kDefaultRedirectUri =
    @"com.open4id.example.ios://open4id/callback";
static NSString *const kDefaultBundleId = @"com.open4id.example.ios";
static NSString *const kDefaultGoogleIosClientId =
    @"240704269959-fgo38gpqj16f9ompn9kb1mcej1e4fo84.apps.googleusercontent.com";

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemBackgroundColor];
    self.logLines = [NSMutableArray arrayWithObject:@"[open4id-minimal-objc] Ready."];
    self.shopRows = @[];
    self.rowsByTag = [NSMutableDictionary dictionary];

    [self buildUI];
    [self reloadLog];
    // The shared client (Google-sign-in subclass).
    Open4IDAuthClient *client = [(AppDelegate *)[[UIApplication sharedApplication] delegate] authClient];

    // Register the auth-state listener so sign-in/sign-out events update
    // the UI — this is the ObjC side of the SDK's login-state-changed event.
    self.authListenerUnsubscribe = [client onAuthStateChanged:^(AuthSession * _Nullable session,
                                                                 UserInfo * _Nullable user) {
        if (session) {
            dispatch_async(dispatch_get_main_queue(), ^{
                self.sessionLabel.text = [NSString stringWithFormat:@"sub=%@ scope=%@",
                                          session.userId, session.scope];
                [self appendLog:[NSString stringWithFormat:@"signed in: sub=%@", session.userId]];
            });
        } else {
            dispatch_async(dispatch_get_main_queue(), ^{
                self.sessionLabel.text = @"not signed in";
                [self appendLog:@"signed out"];
            });
        }
    }];

    // One event stream (0.8.8). `onEvent` is additive sugar over the typed
    // listeners in this file: auth, products, entitlements, purchase,
    // restore, and StoreKit transaction changes arrive in one block on the
    // callback queue (main by default), so a host that re-publishes SDK
    // state into its own event bus can delete that plumbing. `message` is a
    // stable key or a short summary and is always safe to log.
    __weak typeof(self) weakSelf = self;
    client.onEvent = ^(Open4IDEvent *event) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) { return; }
        [strongSelf appendLog:[NSString stringWithFormat:@"event %@", event]];
        if (event.kind == Open4IDEventKindEntitlements) {
            strongSelf.paidLabel.text = [NSString stringWithFormat:@"Paid state: %@",
                PaidStateDescription(strongSelf.entitlements.current)];
        }
    };

    // Auto configure + bootstrap on launch (same behavior as the Swift
    // sibling sample) so a device/simulator launch proves the live path.
    [self performAutoLaunch];
}

- (void)dealloc {
    if (self.authListenerUnsubscribe) {
        self.authListenerUnsubscribe();
    }
    if (self.entitlementsUnsubscribe) {
        self.entitlementsUnsubscribe();
    }
}

#pragma mark - UI building

- (void)buildUI {
    self.scrollView = [[UIScrollView alloc] initWithFrame:self.view.bounds];
    self.scrollView.autoresizingMask = UIViewAutoresizingFlexibleWidth
        | UIViewAutoresizingFlexibleHeight;
    self.scrollView.alwaysBounceVertical = YES;
    self.scrollView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.scrollView];

    self.formView = [[UIView alloc] init];
    self.formView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.scrollView addSubview:self.formView];

    // Scroll view pinned to the safe area of the root view; the form view
    // matches the scroll view's width.
    [NSLayoutConstraint activateConstraints:@[
        [self.scrollView.leadingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.leadingAnchor],
        [self.scrollView.trailingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.trailingAnchor],
        [self.scrollView.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [self.scrollView.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor],
        [self.formView.leadingAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.leadingAnchor],
        [self.formView.trailingAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.trailingAnchor],
        [self.formView.topAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.topAnchor],
        [self.formView.bottomAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.bottomAnchor],
        [self.formView.widthAnchor constraintEqualToAnchor:self.scrollView.frameLayoutGuide.widthAnchor],
    ]];

    [self buildStack];

    CGFloat fieldHeight = 30.0f;
    CGFloat buttonHeight = 38.0f;

    // MARK: Configuration section
    [self.stackView addArrangedSubview:[self sectionLabel:@"Configuration"]];
    [self.stackView addArrangedSubview:
        [self labeledField:@"App ID" field:[self textFieldWithPlaceholder:@"App ID" defaultValue:kDefaultAppId] height:fieldHeight storingTo:&_appIdField]];
    [self.stackView addArrangedSubview:
        [self labeledField:@"Environment" field:[self textFieldWithPlaceholder:@"Environment" defaultValue:kDefaultEnvironment] height:fieldHeight storingTo:&_environmentField]];
    [self.stackView addArrangedSubview:
        [self labeledField:@"Public SDK key" field:[self textFieldWithPlaceholder:@"Public SDK key" defaultValue:kDefaultPublicSdkKey] height:fieldHeight storingTo:&_publicSdkKeyField]];
    [self.stackView addArrangedSubview:
        [self labeledField:@"Endpoint" field:[self textFieldWithPlaceholder:@"Endpoint" defaultValue:[self fieldDefault:kDefaultEndpoint envKey:kEnvEndpoint]] height:fieldHeight storingTo:&_endpointField]];
    [self.stackView addArrangedSubview:
        [self labeledField:@"Portal origin" field:[self textFieldWithPlaceholder:@"Portal origin" defaultValue:[self fieldDefault:kDefaultPortalOrigin envKey:kEnvPortalOrigin]] height:fieldHeight storingTo:&_portalOriginField]];
    [self.stackView addArrangedSubview:
        [self labeledField:@"Redirect URI" field:[self textFieldWithPlaceholder:@"Redirect URI" defaultValue:kDefaultRedirectUri] height:fieldHeight storingTo:&_redirectUriField]];
    [self.stackView addArrangedSubview:
        [self labeledField:@"Bundle ID" field:[self textFieldWithPlaceholder:@"Bundle ID" defaultValue:kDefaultBundleId] height:fieldHeight storingTo:&_bundleIdField]];
    [self.stackView addArrangedSubview:
        [self labeledField:@"Google iOS client ID" field:[self textFieldWithPlaceholder:@"Google iOS client ID" defaultValue:kDefaultGoogleIosClientId] height:fieldHeight storingTo:&_googleIosClientIdField]];

    // MARK: Bootstrap section
    [self.stackView addArrangedSubview:[self sectionLabel:@"Bootstrap"]];
    [self.stackView addArrangedSubview:[self buttonWithTitle:@"Load bootstrap" action:@selector(tapLoadBootstrap) height:buttonHeight style:UIButtonTypeSystem]];
    [self.stackView addArrangedSubview:[self buttonWithTitle:@"Start (one call)" action:@selector(tapStart) height:buttonHeight style:UIButtonTypeSystem]];

    // MARK: Social section
    [self.stackView addArrangedSubview:[self sectionLabel:@"Social"]];
    [self.stackView addArrangedSubview:[self buttonWithTitle:@"Sign in with Google" action:@selector(tapSignInGoogle) height:buttonHeight style:UIButtonTypeSystem]];
    [self.stackView addArrangedSubview:[self buttonWithTitle:@"Continue as guest" action:@selector(tapContinueAsGuest) height:buttonHeight style:UIButtonTypeSystem]];
    [self.stackView addArrangedSubview:[self buttonWithTitle:@"Sign in with GitHub" action:@selector(tapSignInGitHub) height:buttonHeight style:UIButtonTypeSystem]];
    [self.stackView addArrangedSubview:[self buttonWithTitle:@"Sign in with Facebook" action:@selector(tapSignInFacebook) height:buttonHeight style:UIButtonTypeSystem]];
    [self.stackView addArrangedSubview:[self buttonWithTitle:@"Sign in with Apple" action:@selector(tapSignInApple) height:buttonHeight style:UIButtonTypeSystem]];

    // MARK: Session section
    [self.stackView addArrangedSubview:[self sectionLabel:@"Session"]];
    [self.stackView addArrangedSubview:[self buttonWithTitle:@"Refresh session" action:@selector(tapRefreshSession) height:buttonHeight style:UIButtonTypeSystem]];

    self.sessionLabel = [[UILabel alloc] init];
    self.sessionLabel.text = @"not signed in";
    self.sessionLabel.font = [UIFont systemFontOfSize:14];
    self.sessionLabel.textColor = [UIColor secondaryLabelColor];
    [self.stackView addArrangedSubview:self.sessionLabel];

    [self.stackView addArrangedSubview:[self buttonWithTitle:@"Sign out" action:@selector(tapSignOut) height:buttonHeight style:UIButtonTypeSystem]];
    [self.stackView addArrangedSubview:[self buttonWithTitle:@"Delete account" action:@selector(tapDeleteAccount) height:buttonHeight style:UIButtonTypeSystem]];

    // MARK: Email / password section
    [self.stackView addArrangedSubview:[self sectionLabel:@"Email / password"]];
    [self.stackView addArrangedSubview:
        [self labeledField:@"Email" field:[self textFieldWithPlaceholder:@"Email" defaultValue:@""] height:fieldHeight storingTo:&_emailField]];
    [self.stackView addArrangedSubview:
        [self labeledField:@"Password" field:[self textFieldWithPlaceholder:@"Password" defaultValue:@""] height:fieldHeight secure:YES storingTo:&_passwordField]];
    [self.stackView addArrangedSubview:[self buttonWithTitle:@"Sign in" action:@selector(tapSignInPassword) height:buttonHeight style:UIButtonTypeSystem]];
    [self.stackView addArrangedSubview:
        [self labeledField:@"Email" field:[self textFieldWithPlaceholder:@"Email" defaultValue:@""] height:fieldHeight storingTo:&_emailField2]];

    [self.stackView addArrangedSubview:[self rowWithButtons:@[
        [self buttonWithTitle:@"Register" action:@selector(tapRegister) height:buttonHeight style:UIButtonTypeSystem],
        [self buttonWithTitle:@"Forgot password" action:@selector(tapRequestReset) height:buttonHeight style:UIButtonTypeSystem],
    ]]];

    // MARK: Account section
    [self.stackView addArrangedSubview:[self sectionLabel:@"Account"]];
    [self.stackView addArrangedSubview:[self buttonWithTitle:@"Get user" action:@selector(tapGetUser) height:buttonHeight style:UIButtonTypeSystem]];

    // MARK: Login UI section
    [self.stackView addArrangedSubview:[self sectionLabel:@"Login UI"]];
    [self.stackView addArrangedSubview:[self buttonWithTitle:@"Open login dialog" action:@selector(tapOpenLoginDialog) height:buttonHeight style:UIButtonTypeSystem]];

    // MARK: Payments section — the SDK's built-in store (SDK 0.6.0) feeds
    // the Buy buttons; the shop UI itself is host-owned (this sample's UIKit
    // stack), exactly like the macOS sibling `macos-sdk-minimal-objc`.
    self.buyButtonsStack = [[UIStackView alloc] init];
    self.buyButtonsStack.axis = UILayoutConstraintAxisVertical;
    self.buyButtonsStack.spacing = 6.0f;
    self.buyButtonsStack.alignment = UIStackViewAlignmentFill;
    [self.buyButtonsStack addArrangedSubview:[self subtleLabel:@"(no shop rows — load the shop first)"]];
    [self.stackView addArrangedSubview:[self sectionLabel:@"Payments (App Store)"]];
    [self.stackView addArrangedSubview:[self buttonWithTitle:@"Load shop (SDK store)" action:@selector(tapLoadShop) height:buttonHeight style:UIButtonTypeSystem]];
    [self.stackView addArrangedSubview:self.buyButtonsStack];
    [self.stackView addArrangedSubview:[self buttonWithTitle:@"Restore purchases" action:@selector(tapRestorePurchases) height:buttonHeight style:UIButtonTypeSystem]];
    [self.stackView addArrangedSubview:[self buttonWithTitle:@"Entitlements (ledger)" action:@selector(tapEntitlements) height:buttonHeight style:UIButtonTypeSystem]];

    self.paidLabel = [[UILabel alloc] init];
    self.paidLabel.text = @"Paid state: unknown (not fetched)";
    self.paidLabel.font = [UIFont systemFontOfSize:13];
    self.paidLabel.textColor = [UIColor secondaryLabelColor];
    self.paidLabel.numberOfLines = 0;
    [self.stackView addArrangedSubview:self.paidLabel];

    // MARK: Log section
    [self.stackView addArrangedSubview:[self sectionLabel:@"Log"]];

    self.logView = [[UITextView alloc] init];
    self.logView.font = [UIFont systemFontOfSize:11];
    self.logView.textColor = [UIColor labelColor];
    self.logView.backgroundColor = [UIColor systemGray6Color];
    self.logView.layer.cornerRadius = 6.0f;
    self.logView.editable = NO;
    [self.logView.heightAnchor constraintEqualToConstant:150.0f].active = YES;
    [self.stackView addArrangedSubview:self.logView];
}

/// Creates the vertical stack that contains every section. Called before
/// sections are appended, so sections can just add arranged subviews.
- (void)buildStack {
    self.stackView = [[UIStackView alloc] init];
    self.stackView.axis = UILayoutConstraintAxisVertical;
    self.stackView.spacing = 8.0f;
    self.stackView.alignment = UIStackViewAlignmentFill;
    self.stackView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.formView addSubview:self.stackView];

    [NSLayoutConstraint activateConstraints:@[
        [self.stackView.leadingAnchor constraintEqualToAnchor:self.formView.leadingAnchor constant:12.0f],
        [self.stackView.trailingAnchor constraintEqualToAnchor:self.formView.trailingAnchor constant:-12.0f],
        [self.stackView.topAnchor constraintEqualToAnchor:self.formView.topAnchor constant:12.0f],
        [self.stackView.bottomAnchor constraintEqualToAnchor:self.formView.bottomAnchor constant:-12.0f],
    ]];
}

/// Wraps two buttons side by side in a horizontal stack (Register /
/// Forgot password). Splitting is equal-width with an 8pt gap.
- (UIStackView *)rowWithButtons:(NSArray<UIButton *> *)buttons {
    UIStackView *row = [[UIStackView alloc] init];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.spacing = 8.0f;
    row.distribution = UIStackViewDistributionFillEqually;
    for (UIButton *button in buttons) {
        [row addArrangedSubview:button];
    }
    return row;
}

/// A muted helper label (empty-shop placeholder when no shop rows are
/// loaded yet).
- (UILabel *)subtleLabel:(NSString *)text {
    UILabel *label = [[UILabel alloc] init];
    label.text = text;
    label.font = [UIFont systemFontOfSize:13];
    label.textColor = [UIColor secondaryLabelColor];
    label.numberOfLines = 0;
    return label;
}

/// A section heading (bold gray label). Adds 20pt of extra space before the
/// heading (instead of the stack's default 8pt) so sections group visually.
- (UILabel *)sectionLabel:(NSString *)title {
    UIView *last = self.stackView.arrangedSubviews.lastObject;
    if (last) {
        [self.stackView setCustomSpacing:20.0f afterView:last];
    }
    UILabel *label = [[UILabel alloc] init];
    label.text = title;
    label.font = [UIFont boldSystemFontOfSize:15];
    label.textColor = [UIColor secondaryLabelColor];
    return label;
}

/// A label + text-field row. The field stretches to fill the remaining
/// width. Stores the field via IBOutlet-style indirection so callers can
/// keep a reference (the ObjC pattern `storingTo:&_prop`).
- (UIView *)labeledField:(NSString *)labelText field:(UITextField *)field height:(CGFloat)height storingTo:(UITextField *__strong * _Nullable)storingTo {
    return [self labeledField:labelText field:field height:height secure:NO storingTo:storingTo];
}

- (UIView *)labeledField:(NSString *)labelText field:(UITextField *)field height:(CGFloat)height secure:(BOOL)secure storingTo:(UITextField *__strong * _Nullable)storingTo {
    field.secureTextEntry = secure;

    UIStackView *row = [[UIStackView alloc] init];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.spacing = 8.0f;
    row.alignment = UIStackViewAlignmentCenter;

    UILabel *label = [[UILabel alloc] init];
    label.text = labelText;
    label.font = [UIFont systemFontOfSize:14];
    [label setContentCompressionResistancePriority:UILayoutPriorityRequired
                                          forAxis:UILayoutConstraintAxisHorizontal];
    [label setContentHuggingPriority:UILayoutPriorityRequired
                             forAxis:UILayoutConstraintAxisHorizontal];
    [row addArrangedSubview:label];
    [row addArrangedSubview:field];

    // The field is the flexible element of the row: minimal hugging so it
    // absorbs all remaining width after the label.
    [field setContentHuggingPriority:1.0f
                             forAxis:UILayoutConstraintAxisHorizontal];

    [field.heightAnchor constraintEqualToConstant:height].active = YES;
    [label.widthAnchor constraintGreaterThanOrEqualToConstant:110.0f].active = YES;

    if (storingTo) {
        *storingTo = field;
    }
    return row;
}

- (NSString *)fieldDefault:(NSString *)fallback envKey:(NSString *)key {
    NSString *value = [NSProcessInfo.processInfo.environment objectForKey:key];
    return value.length ? value : fallback;
}

- (UITextField *)textFieldWithPlaceholder:(NSString *)placeholder defaultValue:(NSString *)defaultValue {
    UITextField *field = [[UITextField alloc] init];
    field.placeholder = placeholder;
    field.text = defaultValue;
    field.borderStyle = UITextBorderStyleRoundedRect;
    field.font = [UIFont systemFontOfSize:14];
    field.autocorrectionType = UITextAutocorrectionTypeNo;
    field.autocapitalizationType = UITextAutocapitalizationTypeNone;
    return field;
}

- (UIButton *)buttonWithTitle:(NSString *)title action:(SEL)action height:(CGFloat)height style:(UIButtonType)style {
    UIButton *button = [UIButton buttonWithType:style];
    [button setTitle:title forState:UIControlStateNormal];
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    button.titleLabel.font = [UIFont systemFontOfSize:14];
    if (style == UIButtonTypeSystem) {
        button.backgroundColor = [UIColor systemBlueColor];
        [button setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    } else {
        button.backgroundColor = [UIColor systemRedColor];
        [button setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    }
    [button.heightAnchor constraintEqualToConstant:height].active = YES;
    return button;
}

#pragma mark - Helpers

- (Open4IDAuthClient *)authClient {
    return [(AppDelegate *)[[UIApplication sharedApplication] delegate] authClient];
}

- (Open4IDSocialClient *)socialClient {
    return [(AppDelegate *)[[UIApplication sharedApplication] delegate] socialClient];
}

- (void)configureClientWithError:(NSError * _Nullable * _Nullable)error {
    Open4IDAuthClient *client = self.authClient;
    [self.socialClient setGoogleIosClientId:self.googleIosClientIdField.text];
    [client configureWithAppId:self.appIdField.text
                     environment:self.environmentField.text
                 publicSdkKey:self.publicSdkKeyField.text
                        endpoint:self.endpointField.text
                    redirectUri:self.redirectUriField.text
                           scope:nil
                       bundleId:self.bundleIdField.text
                          error:error];
    if (error && *error) return;
    // The per-app Portal bridges (github/facebook/apple-callback) resolve
    // against this origin — never resets session state, so it is safe on
    // every configure (validation errors surface through `error` too).
    [client setPortalOriginWithPortalOrigin:self.portalOriginField.text error:error];
    if (error && *error) return;
    if (!self.payments) {
        // The namespace objects are stable for the client's lifetime.
        self.payments = client.payments;
        self.entitlements = client.entitlements;
        // Paid state updates itself: purchases, the SDK's automatic launch
        // restore (once per process, after the first bootstrap with a
        // payments catalog), and sign-in/sign-out all land here. The
        // session itself persists by default (Keychain, which outlives the
        // app sandbox — the same guest account survives a reinstall), so a
        // package bought in a previous run is active again right after a
        // relaunch.
        __weak typeof(self) weakSelf = self;
        self.entitlementsUnsubscribe = [self.entitlements
            onChanged:^(EntitlementSnapshot * _Nullable snapshot) {
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) { return; }
            dispatch_async(dispatch_get_main_queue(), ^{
                strongSelf.paidLabel.text = [NSString stringWithFormat:
                    @"Paid state: %@", PaidStateDescription(snapshot)];
            });
        }];
        dispatch_async(dispatch_get_main_queue(), ^{
            self.paidLabel.text = [NSString stringWithFormat:@"Paid state: %@",
                PaidStateDescription(self.entitlements.current)];
        });
        // One call enables the whole payment feature: products from the SDK
        // catalog request, the StoreKit purchase pipeline, the restore proof
        // source (registered on the payments namespace automatically), and
        // the Transaction.updates listener.
        self.paymentsStore = [client storeKitPayments];
        // Ask-to-buy approvals and cross-device buys complete outside the
        // Buy button's pipeline; the SDK verifies and finishes them
        // automatically and reports the outcome here (main queue).
        self.paymentsStore.onTransactionUpdate = ^(Open4IDPurchaseOutcome *outcome) {
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) { return; }
            if (outcome.isVerified) {
                [strongSelf appendLog:[NSString stringWithFormat:
                    @"update %@: verified — granted (ask-to-buy approval or "
                    "cross-device buy); refresh entitlements",
                    outcome.productId]];
            } else {
                [strongSelf appendLog:[NSString stringWithFormat:
                    @"update %@: %@", outcome.productId, outcome.kind]];
            }
        };
    }
}

- (void)runAction:(void (^ _Nullable)(NSError * _Nullable))action {
    if (self.busy) return;
    self.busy = YES;

    NSError *configureError = nil;
    [self configureClientWithError:&configureError];
    if (configureError) {
        self.busy = NO;
        [self appendLog:[NSString stringWithFormat:@"configure failed: %@", configureError.userInfo[@"key"] ?: configureError.localizedDescription]];
        return;
    }

    action(configureError);
    self.busy = NO;
}

- (void)appendLog:(NSString *)line {
    [self.logLines addObject:line];
    NSLog(@"[open4id-minimal-objc] %@", line);
    [self reloadLog];
}

- (void)reloadLog {
    NSString *combined = [self.logLines componentsJoinedByString:@"\n"];
    self.logView.text = combined;
    // Scroll to bottom.
    NSRange bottomRange = NSMakeRange(combined.length > 0 ? combined.length - 1 : 0, 1);
    [self.logView scrollRangeToVisible:bottomRange];
}

#pragma mark - Auto launch

- (void)performAutoLaunch {
    [self runAction:^(NSError * _Nullable error) {
        if (error) return;

        Open4IDAuthClient *client = self.authClient;
        // App-open analytics: one fire-and-forget cold-start ping per
        // launch feeds the dashboard's opens/devices. It never fails the
        // caller (the completion runs on every path), so the startup path
        // stays untouched. The configure in runAction: authorizes it
        // (public SDK key, exactly like bootstrap).
        [client appOpen:^{
            dispatch_async(dispatch_get_main_queue(), ^{
                [self appendLog:@"appOpen ping sent (fire-and-forget)"];
            });
        }];
        [client bootstrap:^(Bootstrap * _Nullable bootstrap, NSError * _Nullable err) {
            if (err) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [self appendLog:[NSString stringWithFormat:@"bootstrap failed: %@",
                                     err.userInfo[@"key"] ?: err.localizedDescription]];
                });
                return;
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                [self appendLog:[NSString stringWithFormat:@"bootstrap ok: app=%@ google=%@",
                                 bootstrap.displayName ?: bootstrap.appId,
                                 bootstrap.login.google.enabled ? @"true" : @"false"]];
                self.lastBootstrap = bootstrap;
                [self runAutotestIfRequested];
            });
        }];
    }];
}

/// Debug hook for automated verification (mirrors the Swift sibling
/// sample): when launched with `OPEN4ID_AUTOTEST=<value>`, auto-run one
/// web flow (`facebook`|`github`|`apple`), the `payments` rehearsal, the
/// `restore` path, or the `restore-after-delete` scenario five seconds after
/// bootstrap so the typed outcome lands in the log console without tapping
/// anything. `restore` calls the same interactive restore as the button,
/// including the App Store account sync; if no sandbox account is signed in
/// the store sheet still needs the human. `restore-after-delete` deletes the
/// current player first, so the store proof has to move the purchase to a
/// fresh guest — the reinstall-recovery case. Only the interactive calls
/// sync; the automatic launch restore stays passive.
- (void)runAutotestIfRequested {
    NSString *autotest = [NSProcessInfo.processInfo.environment objectForKey:kEnvAutotest];
    if (!autotest.length) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if ([autotest isEqualToString:@"facebook"]) {
            [self tapSignInFacebook];
        } else if ([autotest isEqualToString:@"github"]) {
            [self tapSignInGitHub];
        } else if ([autotest isEqualToString:@"apple"]) {
            [self tapSignInApple];
        } else if ([autotest isEqualToString:@"restore"]) {
            [self appendLog:@"autotest: interactive restore (store sync)"];
            [self tapRestorePurchases];
        } else if ([autotest isEqualToString:@"restore-after-delete"]) {
            [self appendLog:@"autotest: delete account, then interactive restore"];
            [self tapDeleteAccount];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5.0 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                [self tapRestorePurchases];
            });
        } else if ([autotest isEqualToString:@"payments"]) {
            // Payment rehearsal through the SDK's built-in store: shop load,
            // then purchase of the first resolvable row (the StoreKit sheet
            // needs the human's confirm in DeviceHub).
            [self tapLoadShop];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5.0 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                for (Open4IDStoreProduct *row in self.shopRows) {
                    if (row.isResolvable) {
                        [self appendLog:[NSString stringWithFormat:
                            @"autotest: buying %@", row.product.productId]];
                        [self buyRow:row];
                        return;
                    }
                }
            });
        }
    });
}

#pragma mark - Actions

/// One-call startup (SDK 0.8.0): store adapter → bootstrap → the launch
/// restore bootstrap scheduled → guest sign-in only when nothing was
/// restored. `sessionState` is the honest branch (an expired token still
/// means "signed in"), and `hasStoredSession` says whether a previous run
/// persisted a session (the Keychain default survives a reinstall).
- (void)tapStart {
    [self runAction:^(NSError * _Nullable error) {
        if (error) return;
        Open4IDAuthClient *client = self.authClient;
        [client start:^(AuthSession * _Nullable session, NSError * _Nullable error) {
            OnMain(^{
                if (error) {
                    [self appendLog:[NSString stringWithFormat:@"start failed: %@",
                        error.userInfo[@"key"] ?: error.localizedDescription]];
                    return;
                }
                // start() also bootstraps, so the login dialog's provider
                // list comes from the snapshot it loaded.
                self.lastBootstrap = [client getBootstrap];
                [self appendLog:[NSString stringWithFormat:
                    @"start ok: state=%@ sub=%@ stored=%@",
                    SessionStateDescription(client.sessionState),
                    session.userId ?: @"-",
                    [client hasStoredSession] ? @"true" : @"false"]];
            });
        }];
    }];
}

- (void)tapLoadBootstrap {
    [self runAction:^(NSError * _Nullable error) {
        if (error) return;
        [self.authClient bootstrap:^(Bootstrap * _Nullable bootstrap, NSError * _Nullable err) {
            if (err) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [self appendLog:[NSString stringWithFormat:@"bootstrap failed: %@",
                                     err.userInfo[@"key"] ?: err.localizedDescription]];
                });
                return;
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                [self appendLog:[NSString stringWithFormat:@"bootstrap ok: app=%@ google=%@",
                                 bootstrap.displayName ?: bootstrap.appId,
                                 bootstrap.login.google.enabled ? @"true" : @"false"]];
                self.lastBootstrap = bootstrap;
            });
        }];
    }];
}

- (void)tapSignInGoogle {
    [self runAction:^(NSError * _Nullable error) {
        if (error) return;
        [self.authClient signInWithGoogle:^(AuthSession * _Nullable session, NSError * _Nullable err) {
            if (err) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [self appendLog:[NSString stringWithFormat:@"google failed: %@",
                                     err.userInfo[@"key"] ?: err.localizedDescription]];
                });
                return;
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                [self appendLog:[NSString stringWithFormat:@"google ok: sub=%@ scope=%@",
                                 session.userId, session.scope]];
            });
        }];
    }];
}

- (void)tapContinueAsGuest {
    [self runAction:^(NSError * _Nullable error) {
        if (error) return;
        [self.authClient continueAsGuest:^(AuthSession * _Nullable session, NSError * _Nullable err) {
            if (err) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [self appendLog:[NSString stringWithFormat:@"guest failed: %@",
                                     err.userInfo[@"key"] ?: err.localizedDescription]];
                });
                return;
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                [self appendLog:[NSString stringWithFormat:@"guest ok: sub=%@ scope=%@",
                                 session.userId, session.scope]];
            });
        }];
    }];
}

- (void)tapSignInGitHub {
    [self runAction:^(NSError * _Nullable error) {
        if (error) return;
        [self.authClient signInWithGitHubWithCallbackUri:nil
                                               completion:^(AuthSession * _Nullable session,
                                                            NSError * _Nullable err) {
            if (err) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [self appendLog:[NSString stringWithFormat:@"github failed: %@",
                                     err.userInfo[@"key"] ?: err.localizedDescription]];
                });
                return;
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                [self appendLog:[NSString stringWithFormat:@"github ok: sub=%@ scope=%@",
                                 session.userId, session.scope]];
            });
        }];
    }];
}

- (void)tapSignInFacebook {
    [self runAction:^(NSError * _Nullable error) {
        if (error) return;
        [self.authClient signInWithFacebookWithCallbackUri:nil
                                                completion:^(AuthSession * _Nullable session,
                                                             NSError * _Nullable err) {
            if (err) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [self appendLog:[NSString stringWithFormat:@"facebook failed: %@",
                                      err.userInfo[@"key"] ?: err.localizedDescription]];
                });
                return;
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                [self appendLog:[NSString stringWithFormat:@"facebook ok: sub=%@ scope=%@",
                                  session.userId, session.scope]];
            });
        }];
    }];
}

- (void)tapSignInApple {
    [self runAction:^(NSError * _Nullable error) {
        if (error) return;
        [self.authClient signInWithAppleWithReturnUri:nil
                                            completion:^(AuthSession * _Nullable session,
                                                         NSError * _Nullable err) {
            if (err) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [self appendLog:[NSString stringWithFormat:@"apple failed: %@",
                                     err.userInfo[@"key"] ?: err.localizedDescription]];
                });
                return;
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                [self appendLog:[NSString stringWithFormat:@"apple ok: sub=%@ scope=%@",
                                 session.userId, session.scope]];
            });
        }];
    }];
}

- (void)tapRefreshSession {
    [self runAction:^(NSError * _Nullable error) {
        if (error) return;
        [self.authClient refresh:^(AuthSession * _Nullable session, NSError * _Nullable err) {
            if (err) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [self appendLog:[NSString stringWithFormat:@"refresh failed: %@",
                                     err.userInfo[@"key"] ?: err.localizedDescription]];
                });
                return;
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                [self appendLog:[NSString stringWithFormat:@"refresh ok: sub=%@", session.userId]];
            });
        }];
    }];
}

- (void)tapSignInPassword {
    [self runAction:^(NSError * _Nullable error) {
        if (error) return;
        [self.authClient signInWithPasswordWithEmail:self.emailField.text
                                              password:self.passwordField.text
                                        completion:^(AuthSession * _Nullable session,
                                                     NSError * _Nullable err) {
            if (err) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [self appendLog:[NSString stringWithFormat:@"sign-in failed: %@",
                                     err.userInfo[@"key"] ?: err.localizedDescription]];
                });
                return;
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                [self appendLog:[NSString stringWithFormat:@"sign-in ok: sub=%@ scope=%@",
                                 session.userId, session.scope]];
            });
        }];
    }];
}

- (void)tapRegister {
    [self runAction:^(NSError * _Nullable error) {
        if (error) return;
        [self.authClient registerWithEmail:self.emailField2.text
                                  password:self.passwordField.text
                                completion:^(NSError * _Nullable err) {
            if (err) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [self appendLog:[NSString stringWithFormat:@"register failed: %@",
                                     err.userInfo[@"key"] ?: err.localizedDescription]];
                });
                return;
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                [self appendLog:@"register ok: verification email sent (generic response)"];
            });
        }];
    }];
}

- (void)tapRequestReset {
    [self runAction:^(NSError * _Nullable error) {
        if (error) return;
        [self.authClient requestPasswordResetWithEmail:self.emailField2.text
                                              completion:^(NSError * _Nullable err) {
            if (err) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [self appendLog:[NSString stringWithFormat:@"reset failed: %@",
                                     err.userInfo[@"key"] ?: err.localizedDescription]];
                });
                return;
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                [self appendLog:@"reset email requested (generic response)"];
            });
        }];
    }];
}

#pragma mark - Payments (App Store, SDK 0.6.0 store)

/// Loads the shop: the catalog log comes from the SDK request (both stores),
/// and the Buy-button rows come from the SDK's built-in store
/// (`loadProducts:` — catalog rows joined with StoreKit products and prices;
/// the scheme's StoreKit test configuration locally, the App Store sandbox
/// on a device). The shop UI stays this sample's job — one Buy button per
/// row, exactly like a game renders its own.
- (void)tapLoadShop {
    [self runAction:^(NSError * _Nullable error) {
        if (error) return;
        PaymentCatalog *catalog = [self.payments products];
        NSMutableArray<NSString *> *rows = [NSMutableArray array];
        if (catalog.enabled) {
            for (PaymentProduct *product in catalog.products) {
                [rows addObject:[NSString stringWithFormat:@"%@[%@/%@]",
                    product.productId, product.platform, product.type]];
            }
            [rows sortUsingSelector:@selector(compare:)];
        }
        [self appendLog:[NSString stringWithFormat:
            @"payments catalog: enabled=%d rows=[%@]",
            catalog.enabled, [rows componentsJoinedByString:@" "]]];
        __weak typeof(self) weakSelf = self;
        [self.paymentsStore
            loadProducts:^(NSArray<Open4IDStoreProduct *> * _Nullable products,
                           NSError * _Nullable err) {
            __strong typeof(weakSelf) strongSelf = weakSelf;
            OnMain(^{
            if (err) {
                [strongSelf appendLog:[NSString stringWithFormat:
                    @"failed: %@", DescribeError(err)]];
                return;
            }
            strongSelf.shopRows = products;
            [strongSelf rebuildBuyButtons];
            NSMutableArray<NSString *> *described = [NSMutableArray array];
            for (Open4IDStoreProduct *row in products) {
                [described addObject:[NSString stringWithFormat:@"%@ %@",
                    row.product.productId, row.displayPrice ?: @"-"]];
            }
            [strongSelf appendLog:[NSString stringWithFormat:
                @"storekit: %lu products %@",
                (unsigned long)products.count,
                [described componentsJoinedByString:@", "]]];
            });
        }];
    }];
}

/// One Buy button: the SDK's built-in store runs the whole pipeline
/// (StoreKit sheet → JWS proof → verify → finish); this sample only renders
/// the outcome, like a game would.
- (void)tapBuyRow:(UIButton *)sender {
    Open4IDStoreProduct *row = self.rowsByTag[@(sender.tag)];
    if (!row) return;
    [self runAction:^(NSError * _Nullable error) {
        if (error) return;
        [self buyRow:row];
    }];
}

- (void)buyRow:(Open4IDStoreProduct *)row {
    // The row in hand is exactly what the user clicked — pass it as-is so
    // the pipeline never re-looks it up against a possibly stale snapshot.
    __weak typeof(self) weakSelf = self;
    [self.paymentsStore
        purchase:row.product
        completion:^(Open4IDPurchaseOutcome * _Nullable outcome,
                     NSError * _Nullable error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        OnMain(^{
        if (error) {
            [strongSelf appendLog:[NSString stringWithFormat:
                @"buy %@: failed → %@",
                row.product.productId, DescribeError(error)]];
            return;
        }
        if (outcome.isVerified) {
            if (outcome.receipt) {
                [strongSelf appendLog:[NSString stringWithFormat:
                    @"buy %@: verifyConsumable ok state=%@ quantity=%ld ref=%@",
                    row.product.productId, outcome.receipt.state,
                    (long)outcome.receipt.quantity, outcome.receipt.transactionRef]];
            } else {
                NSMutableArray<NSString *> *keys = [NSMutableArray array];
                BOOL expiredGrant = NO;
                for (Entitlement *entitlement in outcome.entitlements) {
                    [keys addObject:[NSString stringWithFormat:@"%@ [%@, expires=%@]",
                        entitlement.key, entitlement.state,
                        entitlement.expiresAt ?: @"-"]];
                    if ([entitlement.state isEqualToString:@"expired"]) {
                        expiredGrant = YES;
                    }
                }
                [keys sortUsingSelector:@selector(compare:)];
                [strongSelf appendLog:[NSString stringWithFormat:
                    @"buy %@: verifyTransaction ok, %lu entitlement(s) %@",
                    row.product.productId, (unsigned long)outcome.entitlements.count,
                    [keys componentsJoinedByString:@", "]]];
                if (expiredGrant) {
                    // Re-purchase of a lapsed subscription: Apple's sandbox
                    // returns the existing transaction WITHOUT a sheet, so
                    // no payment happens. Production resubscribes normally;
                    // see the README's subscription section for the local
                    // StoreKit path that re-purchases with a fresh sheet.
                    [strongSelf appendLog:@"storekit: no sheet shown — Apple's sandbox "
                        "returned the subscription's existing (lapsed) transaction "
                        "instead of the purchase sheet, so no new payment started. "
                        "Known sandbox limitation. In production the resubscribe sheet "
                        "shows and starts a new cycle. To re-test here: clear the "
                        "sandbox tester's subscription history (App Store Connect → "
                        "Users and Access → Sandbox → the tester), or run via Xcode so "
                        "the local StoreKit configuration applies — expired "
                        "subscriptions re-purchase with a fresh sheet there."];
                }
            }
        } else if (outcome.isPending) {
            [strongSelf appendLog:[NSString stringWithFormat:
                @"buy %@: pending (ask-to-buy)", row.product.productId]];
        } else {
            [strongSelf appendLog:[NSString stringWithFormat:
                @"buy %@: cancelled by user", row.product.productId]];
            if ([row.product.type isEqualToString:@"subscription"]) {
                // Apple refuses a second purchase of a subscription the
                // store account still holds ("You're currently subscribed
                // to this") and surfaces it as userCancelled — no payment
                // happens. The subscription becomes re-purchasable after
                // it lapses.
                [strongSelf appendLog:@"storekit: Apple refused the second purchase — "
                    "the store account still holds an active subscription for this "
                    "product. It becomes re-purchasable once it lapses (sandbox "
                    "1-month ≈ 5 minutes)."];
            }
        }
        });
    }];
}

/// SDK restore through the built-in store, initiated by the player.
///
/// This is deliberately **not** the passive `payments.restore()` the SDK's
/// automatic launch restore runs. `restoreInteractive:` asks the App Store
/// account first (`AppStore.sync()`, inside the SDK), so a device with no
/// signed-in store account — or a fresh install whose local receipt does not
/// yet carry the purchase — presents the store sign-in sheet instead of
/// silently restoring nothing. A dismissed sheet is a typed error
/// (`client.payment.store_sign_in_cancelled`), never "verified=0".
- (void)tapRestorePurchases {
    [self runAction:^(NSError * _Nullable error) {
        if (error) return;
        __weak typeof(self) weakSelf = self;
        [self.paymentsStore
            restoreInteractive:^(RestoreResult * _Nullable result,
                                 NSError * _Nullable err) {
            __strong typeof(weakSelf) strongSelf = weakSelf;
            OnMain(^{
            if (err) {
                NSString *key = err.userInfo[@"key"] ?: err.localizedDescription;
                if ([key isEqualToString:@"client.payment.store_sign_in_cancelled"]) {
                    [strongSelf appendLog:@"store: sign-in cancelled — nothing submitted"];
                } else if ([key isEqualToString:@"client.payment.store_unavailable"]) {
                    [strongSelf appendLog:@"store: sign-in failed — store unreachable, retry"];
                } else {
                    [strongSelf appendLog:[NSString stringWithFormat:
                        @"failed: %@", DescribeError(err)]];
                }
                return;
            }
            [strongSelf appendLog:[NSString stringWithFormat:
                @"restore ok: verified=%ld rejected=%ld conflict=%ld noProofs=%d "
                @"storeSynced=%d",
                (long)result.verified, (long)result.rejected, (long)result.conflict,
                result.proofsUnavailable, result.storeSynced]];
            });
        }];
    }];
}

- (void)tapEntitlements {
    [self runAction:^(NSError * _Nullable error) {
        if (error) return;
        __weak typeof(self) weakSelf = self;
        [self.entitlements
            refresh:^(EntitlementSnapshot * _Nullable snapshot,
                      NSError * _Nullable err) {
            __strong typeof(weakSelf) strongSelf = weakSelf;
            OnMain(^{
            if (err) {
                [strongSelf appendLog:[NSString stringWithFormat:
                    @"failed: %@", DescribeError(err)]];
                return;
            }
            NSMutableArray<NSString *> *list = [NSMutableArray array];
            for (Entitlement *entitlement in snapshot.entitlements) {
                [list addObject:[NSString stringWithFormat:
                    @"%@ [state=%@, src=%@, product=%@, expires=%@]",
                    entitlement.key, entitlement.state, entitlement.source,
                    entitlement.productId ?: @"-", entitlement.expiresAt ?: @"-"]];
            }
            [list sortUsingSelector:@selector(compare:)];
            [strongSelf appendLog:[NSString stringWithFormat:
                @"entitlements: %lu -> [%@]",
                (unsigned long)snapshot.entitlements.count,
                [list componentsJoinedByString:@" "]]];
            });
        }];
    }];
}

/// One Buy button per shop row. Rows the store could not resolve
/// (`isResolvable == NO`) render disabled instead of disappearing, so a
/// missing product is visible, not silent.
- (void)rebuildBuyButtons {
    for (UIView *view in self.buyButtonsStack.arrangedSubviews) {
        [view removeFromSuperview];
    }
    [self.rowsByTag removeAllObjects];
    if (self.shopRows.count == 0) {
        [self.buyButtonsStack addArrangedSubview:
            [self subtleLabel:@"(no shop rows — load the shop first)"]];
        return;
    }
    NSInteger tag = 0;
    for (Open4IDStoreProduct *row in self.shopRows) {
        NSString *price = row.displayPrice;
        NSString *suffix = price.length ? [NSString stringWithFormat:@" %@", price] : @"";
        UIButton *button = [self buttonWithTitle:
            [NSString stringWithFormat:@"Buy %@ [%@]%@",
             row.product.productId, row.product.type, suffix]
            action:@selector(tapBuyRow:) height:38.0f style:UIButtonTypeSystem];
        button.tag = tag++;
        button.enabled = row.isResolvable;
        [self.buyButtonsStack addArrangedSubview:button];
        self.rowsByTag[@(button.tag)] = row;
    }
}

#pragma mark - Login UI (SDK phase 13)

/// Mirrors the Swift sibling's `prepareLoginUI()` + present: the ObjC
/// facade binds a fresh `Open4IDAuthViewModel` to the live client and the
/// last bootstrap before the dialog opens (Android `setAuthClient` +
/// `setBootstrap`), then presents the same centered-card dialog. The
/// client was configured + bootstrapped by the auto-launch, so provider
/// availability matches the headless buttons above.
- (void)tapOpenLoginDialog {
    [self appendLog:@"login ui: opening dialog"];
    self.loginDialogHandle = [Open4IDLoginDialogObjC
        showOn:self
        client:self.authClient
        bootstrap:self.lastBootstrap
        localeTag:@"en"
        dismissOnSignIn:YES
        onSignedIn:^(NSString *provider) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [self appendLog:
                    [NSString stringWithFormat:@"login ui: signed in provider=%@", provider]];
            });
        }
        onSignedOut:^{
            dispatch_async(dispatch_get_main_queue(), ^{
                [self appendLog:@"login ui: signed out"];
            });
        }
        onAccountDeleted:^{
            dispatch_async(dispatch_get_main_queue(), ^{
                [self appendLog:@"login ui: account deleted"];
            });
        }];
}

- (void)tapGetUser {
    [self runAction:^(NSError * _Nullable error) {
        if (error) return;
        [self.authClient getUser:^(UserInfo * _Nullable user, NSError * _Nullable err) {
            if (err) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [self appendLog:[NSString stringWithFormat:@"get-user failed: %@",
                                     err.userInfo[@"key"] ?: err.localizedDescription]];
                });
                return;
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                [self appendLog:[NSString stringWithFormat:@"user: sub=%@%@ verified=%@",
                                 user.sub,
                                 user.email ? [NSString stringWithFormat:@" email=%@", user.email] : @"",
                                 user.emailVerified ? @"true" : @"false"]];
            });
        }];
    }];
}

- (void)tapSignOut {
    [self runAction:^(NSError * _Nullable error) {
        if (error) return;
        [self.authClient signOut:^(NSError * _Nullable err) {
            if (err) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [self appendLog:[NSString stringWithFormat:@"sign-out failed: %@",
                                     err.userInfo[@"key"] ?: err.localizedDescription]];
                });
                return;
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                [self appendLog:@"signed out"];
            });
        }];
    }];
}

- (void)tapDeleteAccount {
    [self runAction:^(NSError * _Nullable error) {
        if (error) return;
        [self.authClient deleteAccount:^(NSError * _Nullable err) {
            if (err) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [self appendLog:[NSString stringWithFormat:@"delete failed: %@",
                                     err.userInfo[@"key"] ?: err.localizedDescription]];
                });
                return;
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                [self appendLog:@"account deleted"];
            });
        }];
    }];
}

@end

NS_ASSUME_NONNULL_END
