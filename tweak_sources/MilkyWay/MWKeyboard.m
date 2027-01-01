// MWKeyboard.m - the keyboard for an app that is shown in a window.
//
// SpringBoard hands the keyboard to the scene that is in front, and a scene in a window here is not one of those. Two things
// change that (found by nullptr, pull request #116), and the third draws it:
//  * The app is shown by SpringBoard's own view for it, which the scene handle makes. A bare view of the scene's layers leaves
//    the keyboard out: that is a scene of another process (InputUI), and only the real view tells it where to be.
//  * The app's scene handle goes into the lists of SBSceneManager for apps that are in front on top of the one it shows itself.
//    Its keyboard coordinator is told of that, and then accepts a request from the app.
//  * The scene gets UIKit's extension for deferring events, with a responder of this window: so that key events go on to the
//    app instead of ending in SpringBoard's window.
#import "MWKeyboard.h"
#import "MWWindowView.h"
#import "MWPassthroughWindow.h"
#import <objc/runtime.h>
#import "substrate.h"

@interface NSObject (MWKeyboardPrivate)
- (id)sceneManager;
- (id)delegate;
+ (id)mainDisplaySceneManager;
- (id)existingSceneHandleForScene:(id)scene;
- (void)_addReportedForegroundExternalApplicationSceneHandle:(id)handle;
- (void)_removeReportedForegroundExternalApplicationSceneHandle:(id)handle;
- (BOOL)conformsToExtension:(Class)extension;
- (void)addExtension:(Class)extension;
- (id)componentForExtension:(Class)extension ofClass:(Class)cls;
- (void)sceneDidActivate:(id)scene;
- (id)newSceneViewController;
- (void)setContentReferenceSize:(CGSize)size withContentOrientation:(long long)content andContainerOrientation:(long long)container;
- (void)setSceneResizesHostedContext:(BOOL)resizes;
- (id)_sceneView;
- (void)setActive:(BOOL)active;
- (void)setVisible:(BOOL)visible;
- (void)setOcclusionState:(long long)state inSteadyState:(BOOL)steady;
- (void)_updateReferenceSize:(CGSize)size andOrientation:(long long)orientation;
- (void)setDisplayMode:(long long)mode animationFactory:(id)factory completion:(id)completion;
- (void)_refresh;
@end

static NSMutableDictionary<NSString *, NSDictionary *> *mw_attached;       // bundle -> { handle, manager, path }

// A touch on a window of SpringBoard gives that window the keyboard. The one the apps are shown in must not take it from them.
static BOOL (*orig_tracking)(id, SEL, id), (*orig_shell)(id, SEL, id);
static BOOL mw_host(id window) { return mw_attached.count && window && [NSStringFromClass([window class]) containsString:@"MWPassthrough"]; }
static BOOL mw_tracking(id self, SEL _cmd, id window) { return mw_host(window) ? NO : orig_tracking(self, _cmd, window); }
static BOOL mw_shell(id self, SEL _cmd, id window) { return mw_host(window) ? NO : orig_shell(self, _cmd, window); }

static void mw_hook(NSString *cls, NSString *sel, IMP imp, IMP *orig) {
    Class c = NSClassFromString(cls); SEL s = NSSelectorFromString(sel);
    if (c && class_getInstanceMethod(c, s)) MSHookMessageEx(c, s, imp, orig); else NSLog(@"[MilkyWay] keyboard: no -[%@ %@]", cls, sel);
}

static id mw_scene_manager(id scene) {
    NSMutableArray *places = [NSMutableArray array];
    @try { id ws = [MWPassthroughWindow activeWindowScene]; if ([ws respondsToSelector:@selector(sceneManager)]) { id m = [ws sceneManager]; if (m) [places addObject:m]; } } @catch (id e) {}
    @try { id d = [scene delegate]; if (d) [places addObject:d]; } @catch (id e) {}
    Class c = NSClassFromString(@"SBSceneManagerCoordinator");
    @try { if ([(id)c respondsToSelector:@selector(mainDisplaySceneManager)]) { id m = [(id)c mainDisplaySceneManager]; if (m) [places addObject:m]; } } @catch (id e) {}
    for (id m in places) if ([m respondsToSelector:@selector(existingSceneHandleForScene:)]) return m;
    return nil;
}
static void mw_list(id manager, id handle, BOOL add) {
    for (NSString *name in @[@"_externalApplicationSceneHandles", @"_externalForegroundApplicationSceneHandles"]) {
        id set = nil; @try { set = MW_GetIvar(manager, name.UTF8String); } @catch (id e) {}
        if (!set) { NSLog(@"[MilkyWay] keyboard: no %@", name); continue; }
        if (add) [set addObject:handle]; else [set removeObject:handle];
    }
    SEL s = add ? @selector(_addReportedForegroundExternalApplicationSceneHandle:) : @selector(_removeReportedForegroundExternalApplicationSceneHandle:);
    if (![manager respondsToSelector:s]) { NSLog(@"[MilkyWay] keyboard: no -[SBSceneManager %@]", NSStringFromSelector(s)); return; }
    if (add) [manager _addReportedForegroundExternalApplicationSceneHandle:handle]; else [manager _removeReportedForegroundExternalApplicationSceneHandle:handle];
}

UIView *mw_keyboard_scene_view(id scene, CGSize size, UIViewController **controller) {
    @try {
        id handle = [mw_scene_manager(scene) existingSceneHandleForScene:scene]; if (![handle respondsToSelector:@selector(newSceneViewController)]) return nil;
        UIViewController *c = [handle newSceneViewController]; if (!c) return nil;
        [(id)c setContentReferenceSize:size withContentOrientation:1 andContainerOrientation:1]; [(id)c setSceneResizesHostedContext:YES];
        UIView *view = c.view, *inner = [c respondsToSelector:@selector(_sceneView)] ? [(id)c _sceneView] : nil; if (!view) return nil;
        for (UIView *v in inner && inner != view ? @[view, inner] : @[view]) {
            v.frame = CGRectMake(0, 0, size.width, size.height); id o = v;
            if ([o respondsToSelector:@selector(setActive:)]) [o setActive:YES];
            if ([o respondsToSelector:@selector(setVisible:)]) [o setVisible:YES];
            if ([o respondsToSelector:@selector(setOcclusionState:inSteadyState:)]) [o setOcclusionState:0 inSteadyState:YES];
            if ([o respondsToSelector:@selector(_updateReferenceSize:andOrientation:)]) [o _updateReferenceSize:size andOrientation:1];
            if ([o respondsToSelector:@selector(setDisplayMode:animationFactory:completion:)]) [o setDisplayMode:4 animationFactory:nil completion:nil];      // the running app, not its snapshot
            if ([o respondsToSelector:@selector(_refresh)]) [o _refresh];
        }
        [(id)c setDisplayMode:4 animationFactory:nil completion:nil];
        *controller = c; return view;
    } @catch (id e) { NSLog(@"[MilkyWay] keyboard: no scene view: %@", e); return nil; }
}

void mw_keyboard_attach(MWWindowView *window) {
    id scene = window.scene; NSString *bundle = window.bundleIdentifier; if (!scene || !bundle) return;
    static dispatch_once_t once; dispatch_once(&once, ^{ mw_attached = [NSMutableDictionary dictionary];
        mw_hook(@"SBKeyboardFocusCoordinator", @"shouldAllowInteractionTrackingKeyboardFocusUpdateForWindow:", (IMP)mw_tracking, (IMP *)&orig_tracking);
        mw_hook(@"SpringBoard", @"_systemShellAllowsInteractionTrackingKeyboardFocusUpdateForWindow:", (IMP)mw_shell, (IMP *)&orig_shell); });
    mw_keyboard_detach(bundle);
    @try {
        id manager = mw_scene_manager(scene), handle = [manager existingSceneHandleForScene:scene];
        if (!handle) { NSLog(@"[MilkyWay] keyboard: no scene handle for %@ (manager %@)", bundle, manager); return; }
        UIViewController *path = window.keyboardPath;           // one for the life of the window: UIKit raises when a view gets a second controller
        if (!path) { path = [[UIViewController alloc] init]; path.view = window; window.keyboardPath = path; }
        mw_attached[bundle] = @{ @"handle": handle, @"manager": manager, @"path": path };
        mw_list(manager, handle, YES);
        Class extension = NSClassFromString(@"_UISceneEventDeferringExtension"), host = NSClassFromString(@"_UISceneEventDeferringHostComponent");
        if (!extension || !host) { NSLog(@"[MilkyWay] keyboard: UIKit has no event deferring for scenes here"); return; }
        if (![scene conformsToExtension:extension]) [scene addExtension:extension];
        id component = [scene componentForExtension:extension ofClass:host];
        [component setValue:path forKey:@"_firstResponderTrackingSelectionPath"];
        uint8_t flags = 0; rl_ivar_bytes(component, "_flags", &flags, sizeof flags, 0);
        if (!(flags & 1)) [component sceneDidActivate:scene];      // (it was added to a scene that runs already: nobody else tells it)
        NSLog(@"[MilkyWay] keyboard: ready for %@ (%@)", bundle, component);
    } @catch (id e) { NSLog(@"[MilkyWay] keyboard: %@: %@", bundle, e); }
}
void mw_keyboard_detach(NSString *bundle) {
    NSDictionary *d = bundle ? mw_attached[bundle] : nil; if (!d) return; [mw_attached removeObjectForKey:bundle];
    @try { mw_list(d[@"manager"], d[@"handle"], NO); } @catch (id e) { NSLog(@"[MilkyWay] keyboard: %@: %@", bundle, e); }
}
