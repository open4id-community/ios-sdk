#import "AppDelegate.h"
#import "SceneDelegate.h"
#import "Open4IDSocialClient.h"

@implementation AppDelegate

- (BOOL)application:(UIApplication *)application
    didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    // The window is created by SceneDelegate (scene lifecycle adoption).
    // The auth bridge is created and started by ViewController, which owns
    // its configuration and semantic event stream.
    return YES;
}

// Scene configuration: the class name comes from the application scene
// manifest ("Default" configuration). Implementing this keeps UIKit and
// the manifest in sync.
- (UISceneConfiguration *)application:(UIApplication *)application
    configurationForConnectingSceneSession:(UISceneSession *)connectingSceneSession
                                   options:(UISceneConnectionOptions *)options {
    UISceneConfiguration *config =
        [[UISceneConfiguration alloc] initWithName:@"Default"
                                       sessionRole:connectingSceneSession.role];
    config.delegateClass = [SceneDelegate class];
    return config;
}

- (Open4IDSocialClient *)socialClient {
    static Open4IDSocialClient *sharedSocial = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sharedSocial = [[Open4IDSocialClient alloc] init];
    });
    return sharedSocial;
}

@end
