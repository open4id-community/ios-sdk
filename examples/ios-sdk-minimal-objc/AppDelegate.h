#import <UIKit/UIKit.h>

@class Open4IDSocialClient;

NS_ASSUME_NONNULL_BEGIN

@interface AppDelegate : UIResponder <UIApplicationDelegate>

@property (strong, nonatomic) UIWindow *window;

/// The app-local Google code provider. The view controller injects it into
/// the `Open4IDAuthBridgeConfiguration` (`googleAuthorizationProvider`);
/// the bridge owns the auth client lifecycle.
@property (strong, nonatomic, readonly) Open4IDSocialClient *socialClient;

@end

NS_ASSUME_NONNULL_END
