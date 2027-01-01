//  AppDelegate.m

#import "AppDelegate.h"

@interface AppDelegate ()

@end

@implementation AppDelegate


// Hooks point at this app: without it SpringBoard would crash at the next hooked call, so they are removed first.
- (void)applicationWillTerminate:(UIApplication *)application { extern int g_rl_ready; extern void rl_hooks_remove_all(void); if (g_rl_ready) rl_hooks_remove_all(); }

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    signal(SIGTERM, SIG_IGN); static dispatch_source_t term; term = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGTERM, 0, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0));
    dispatch_source_set_event_handler(term, ^{ extern int g_rl_ready; extern void rl_hooks_remove_all(void); if (g_rl_ready) rl_hooks_remove_all(); exit(0); }); dispatch_resume(term);
    // test aid: what the action of the Shortcuts app does, for a start without a window (devicectl ... --no-activate)
    extern void inject_in_background(void (^)(NSString *)); extern void app_log(const char *);
    if ([NSProcessInfo.processInfo.arguments containsObject:@"shortcut"]) inject_in_background(^(NSString *why) { app_log([@"[INJ] shortcut: " stringByAppendingString:why ?: @"the tweaks run"].UTF8String); });
    // personal seed: when the container was emptied by an update, put the usual sources and tweaks back
    extern void strata_seed(void); strata_seed();
    return YES;
}


#pragma mark - UISceneSession lifecycle


- (UISceneConfiguration *)application:(UIApplication *)application configurationForConnectingSceneSession:(UISceneSession *)connectingSceneSession options:(UISceneConnectionOptions *)options {
    // Called when a new scene session is being created.
    // Use this method to select a configuration to create the new scene with.
    return [[UISceneConfiguration alloc] initWithName:@"Default Configuration" sessionRole:connectingSceneSession.role];
}


- (void)application:(UIApplication *)application didDiscardSceneSessions:(NSSet<UISceneSession *> *)sceneSessions {
    // Called when the user discards a scene session.
    // If any sessions were discarded while the application was not running, this will be called shortly after application:didFinishLaunchingWithOptions.
    // Use this method to release any resources that were specific to the discarded scenes, as they will not return.
}


@end
