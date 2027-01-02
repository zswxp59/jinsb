//  AppInject.m - see AppInject.h.
#import "AppInject.h"
#import <JavaScriptCore/JavaScriptCore.h>
#include <signal.h>
#import "Bridge.h"
#import "KeepRunning.h"
#import "Kernel.h"
#import "Prefs.h"
#import "Script.h"
#import "Sources.h"
#include <mach-o/fat.h>
#include <mach-o/loader.h>
#include <objc/message.h>
#include "AppEngine/AppEngines.h"

extern void app_log(const char *line);
@implementation TargetApp
@end

// All AppEngine slots share one JSVirtualMachine (SpringBoard's Script.m keeps its own VM so they never contend).
JSVirtualMachine *app_shared_jsvm(void) {
    static JSVirtualMachine *vm; static dispatch_once_t once;
    dispatch_once(&once, ^{ vm = [JSVirtualMachine new]; });
    return vm;
}

// ---------------- the engines ----------------
#define ENGINE(n) \
    extern void ae##n##_inject_set_target(NSString *, NSString *, NSString *, int); extern int ae##n##_inject_bootstrap(void), ae##n##_inject_app_channel(void), ae##n##_rl_start(void), ae##n##_g_rl_ready, ae##n##_g_inj_armed; \
    extern void ae##n##_script_set_active(NSString *, BOOL), ae##n##_rl_engine_reset(void); extern BOOL ae##n##_script_is_running(NSString *); extern NSString *ae##n##_script_eval(NSString *), *ae##n##_rl_hook_stats(void); extern dispatch_queue_t ae##n##_rl_tweak_queue(void); extern int ae##n##_inj_target_alive(void);
APP_ENGINE_DECLS
typedef struct {
    void (*set_target)(NSString *, NSString *, NSString *, int); int (*bootstrap)(void), (*channel)(void), (*start)(void), *ready, *armed;
    void (*set_active)(NSString *, BOOL); BOOL (*is_running)(NSString *); NSString *(*eval)(NSString *), *(*stats)(void); int (*alive)(void); void (*reset)(void);
    __unsafe_unretained NSString *bundle; int used;
} engine;
#define E(n) { ae##n##_inject_set_target, ae##n##_inject_bootstrap, ae##n##_inject_app_channel, ae##n##_rl_start, &ae##n##_g_rl_ready, &ae##n##_g_inj_armed, ae##n##_script_set_active, ae##n##_script_is_running, ae##n##_script_eval, ae##n##_rl_hook_stats, ae##n##_inj_target_alive, ae##n##_rl_engine_reset, nil, 0 }
static engine gE[] = { APP_ENGINE_LIST };
enum { NE = sizeof gE / sizeof *gE };
static engine *gNow; static BOOL gBusy;
static void engine_release(engine *e) {
    if (!e) return;
    if (gNow == e) gNow = NULL;
    e->reset();
    if (e->bundle) { CFRelease((__bridge CFTypeRef)e->bundle); e->bundle = nil; }
    e->used = 0;
}
static engine *engine_of(NSString *bundle) { for (int i = 0; i < NE; i++) if (gE[i].bundle && *gE[i].ready && [gE[i].bundle isEqualToString:bundle] && gE[i].alive()) return &gE[i]; return NULL; }
BOOL app_is_running_tweaks(NSString *bundle) { return engine_of(bundle) != NULL; }
BOOL app_is_entering(void) { return gBusy; }

// ---------------- what SpringBoard knows about the apps ----------------
@interface NSObject (AppInjectRemote)
+ (id)defaultWorkspace; - (NSArray *)allInstalledApplications; + (id)applicationProxyForIdentifier:(NSString *)i;
- (NSString *)applicationIdentifier; - (NSString *)localizedName; - (NSString *)bundleExecutable; - (NSURL *)bundleURL; - (NSURL *)dataContainerURL; - (NSString *)applicationType;
+ (id)sharedInstance; - (id)applicationWithBundleIdentifier:(NSString *)i; - (id)processState; - (int)pid;
- (BOOL)launchApplicationWithIdentifier:(NSString *)i suspended:(BOOL)s;
@end
static TargetApp *describe(id proxy) {
    NSString *bundle = [proxy applicationIdentifier], *exe = [proxy bundleExecutable]; if (!bundle.length || !exe.length) return nil;
    TargetApp *a = [TargetApp new]; a.bundle = bundle; a.executable = exe; a.name = [proxy localizedName] ?: bundle; return a;
}
static void locations(TargetApp *a) {       // the two paths, asked for only when they are needed
    id proxy = [(id)rl_getClass("LSApplicationProxy") applicationProxyForIdentifier:a.bundle];
    NSString *(^path)(id) = ^NSString *(id url) { NSString *p = url ? ((NSString *(*)(id, SEL))objc_msgSend)(url, @selector(path)) : nil; return p.length && ![p hasPrefix:@"/private"] ? [@"/private" stringByAppendingString:p] : p; };
    a.path = path([proxy bundleURL]); a.container = path([proxy dataContainerURL]);
}
NSArray<TargetApp *> *app_list(void) {
    if (!g_rl_ready) return @[]; NSMutableArray *out = [NSMutableArray array];
    @try { for (id p in [[(id)rl_getClass("LSApplicationWorkspace") defaultWorkspace] allInstalledApplications]) {
            if (![[p applicationType] isEqualToString:@"User"]) continue;
            TargetApp *a = describe(p); if (a && ![a.bundle isEqualToString:NSBundle.mainBundle.bundleIdentifier]) [out addObject:a]; }
    } @catch (id e) { rl_log(@"[APPS] list of apps: %@", e); }
    return [out sortedArrayUsingComparator:^NSComparisonResult(TargetApp *x, TargetApp *y) { return [x.name localizedCaseInsensitiveCompare:y.name]; }];
}
static int pid_of(NSString *bundle) {
    @try { id state = [[[(id)rl_getClass("SBApplicationController") sharedInstance] applicationWithBundleIdentifier:bundle] processState]; return state ? [state pid] : 0; } @catch (id e) { return 0; }
}
void app_each_running(void (^each)(NSString *bundle, int pid)) { for (int i = 0; i < NE; i++) { NSString *b = gE[i].used ? gE[i].bundle : nil; int pid = b && engine_of(b) ? pid_of(b) : 0; if (pid) each(b, pid); } }
static void open_app(NSString *bundle, BOOL behind) {
    @try { [(id)[(id)rl_getClass("UIApplication") sharedApplication] launchApplicationWithIdentifier:bundle suspended:behind]; } @catch (id e) { rl_log(@"[APPS] opening %@: %@", bundle, e); }
}
static int is_arm64e(NSString *file) {      // apps from the App Store are arm64: their pointers carry no signatures
    NSFileHandle *h = [NSFileHandle fileHandleForReadingAtPath:file]; NSData *d = [h readDataUpToLength:4096 error:nil]; if (d.length < 32) return 0;
    const struct mach_header_64 *m = d.bytes; if (m->magic == MH_MAGIC_64) return (m->cpusubtype & ~CPU_SUBTYPE_MASK) == CPU_SUBTYPE_ARM64E;
    const struct fat_header *f = d.bytes; if (OSSwapBigToHostInt32(f->magic) != FAT_MAGIC) return 0;
    const struct fat_arch *a = (const void *)(f + 1); for (uint32_t i = 0; i < OSSwapBigToHostInt32(f->nfat_arch) && i < 8; i++)
        if (OSSwapBigToHostInt32(a[i].cputype) == CPU_TYPE_ARM64 && (OSSwapBigToHostInt32(a[i].cpusubtype) & ~CPU_SUBTYPE_MASK) == CPU_SUBTYPE_ARM64E) return 1;
    return 0;
}

// ---------------- entering an app ----------------
// The keyboard of every app is shown by one process, InputUI (the keys are drawn by the app). It is not opened like an app: it wakes when a keyboard is
// asked for, so this app asks for one.
NSString *const KeyboardApp = @"com.apple.InputUI";
static UITextView *gField;             // (takes pictures too, to try a paste)
void show_keyboard(BOOL on) {
    dispatch_sync(dispatch_get_main_queue(), ^{
        if (!on) { if (gField.text.length) { __block int pictures = 0; [gField.textStorage enumerateAttribute:NSAttachmentAttributeName inRange:NSMakeRange(0, gField.textStorage.length) options:0 usingBlock:^(id a, NSRange r, BOOL *stop) { pictures += a != nil; }]; rl_log(@"[KEYBOARD] typed: %@ (%d pictures)", gField.text, pictures); } [gField resignFirstResponder]; [gField removeFromSuperview]; gField = nil; return; }
        UIWindow *w = nil; for (UIWindowScene *sc in UIApplication.sharedApplication.connectedScenes) if ([sc isKindOfClass:UIWindowScene.class]) w = w ?: sc.keyWindow ?: sc.windows.firstObject;
        gField = gField ?: [[UITextView alloc] initWithFrame:CGRectMake(-50, 0, 10, 10)]; gField.allowsEditingTextAttributes = YES; [w addSubview:gField]; [gField becomeFirstResponder]; });
}
static void kernel_part(void) { int r = gNow->bootstrap(); if (r == 0) *gNow->armed = 1; app_log(r == 2 || r == 0 ? "[APPS] the app's threads are prepared" : "[APPS] the app could not be prepared"); }
static NSString *enter(NSString *bundle) {
    if (!g_rl_ready) return T(@"Tap Inject on the Log tab first.");
    BOOL keyboard = [bundle isEqualToString:KeyboardApp];
    for (int i = 0; i < NE; i++) if (gE[i].used && !gE[i].alive()) {
        rl_log(@"[APPS] reclaiming finished slot %d (%@)", i + 1, gE[i].bundle ?: @"?");
        engine_release(&gE[i]);
    }
    if (engine_of(bundle)) { if (!keyboard) open_app(bundle, NO); return nil; }
    engine *e = NULL; for (int i = 0; i < NE && !e; i++) if (!gE[i].used) e = &gE[i];
    if (!e) return T(@"This run of jinsb has entered as many apps as it can. Close jinsb, open it again and tap Inject.");
    TargetApp *a = nil; @try { a = describe([(id)rl_getClass("LSApplicationProxy") applicationProxyForIdentifier:bundle]); if (a) locations(a); } @catch (id x) { rl_log(@"[APPS] %@: %@", bundle, x); }
    if (!a.path.length) return T(@"This app is not installed.");
    // Only what the list shows (app_list). Messages has a container, too, but iOS ends one of its own apps when another process sets
    // the state of its threads (#162: EXC_GUARD, MACH_EXC_THREAD_SET_STATE).
    NSString *kind = nil; @try { kind = [[(id)rl_getClass("LSApplicationProxy") applicationProxyForIdentifier:bundle] applicationType]; } @catch (id x) { rl_log(@"[APPS] %@: %@", bundle, x); }
    if (!a.container.length || (!keyboard && kind.length && ![kind isEqualToString:@"User"])) return T(@"Apps that come with iOS are not supported.");
    if (keyboard && !pid_of(bundle)) { show_keyboard(YES); for (int i = 0; i < 20 && !pid_of(bundle); i++) usleep(250000); show_keyboard(NO); sleep(1); }
    if (!pid_of(bundle)) {          // it has to run, asleep behind this app
        rl_log(@"[APPS] starting %@ in the background", a.name); open_app(bundle, YES);
        for (int i = 0; i < 40 && !pid_of(bundle); i++) usleep(250000);
        if (!pid_of(bundle)) return T(@"The app could not be started. Open it once, come back and try again.");
        sleep(4);
    }
    int e64 = keyboard ? 2 : is_arm64e([a.path stringByAppendingPathComponent:a.executable]);
    rl_log(@"[APPS] entering %@ (%@, pid %d, %s)", a.name, bundle, pid_of(bundle), e64 ? "arm64e" : "arm64");
    e->used = 1; gNow = e; e->bundle = (__bridge NSString *)CFBridgingRetain([bundle copy]);
    e->set_target(a.executable, bundle, a.container, e64); *e->armed = 0;
    // The app stands still while its threads are looked at: a thread that ends in that time leaves freed memory behind, and
    // reading that is a kernel panic (three of them on 31 Dec 2026, in apps that had just been started).
    int pid = pid_of(bundle);
    if (keyboard) {         // it keeps running, with its keyboard on this screen; asking for another kind of keyboard makes its main thread run
        __block BOOL over = NO; show_keyboard(YES); sleep(2);
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ for (int i = 0; !over && i < 60; i++) { usleep(1500000); if (over) break;
            dispatch_async(dispatch_get_main_queue(), ^{ gField.keyboardType = gField.keyboardType == UIKeyboardTypeNumberPad ? UIKeyboardTypeDefault : UIKeyboardTypeNumberPad; [gField reloadInputViews]; }); } });
        kernel_run(kernel_part); over = YES;
        int bad = !*e->armed || e->channel() || e->start(); show_keyboard(NO);
        if (bad) { engine_release(e); return T(@"The keyboard could not be prepared, see the Log tab. Try once more."); }
        rl_log(@"[APPS] === tweaks run in the keyboard ==="); return nil;
    }
    if (!pid || (int)rl_c("kill", 2, (uint64_t)pid, (uint64_t)SIGSTOP)) { engine_release(e); return T(@"The app could not be prepared, see the Log tab. Close it, open it again and try once more."); }
    usleep(300000); kernel_run(kernel_part);
    if ((int)rl_c("kill", 2, (uint64_t)pid, (uint64_t)SIGCONT)) rl_log(@"[APPS] %@ could not be woken again: close it", a.name);
    if (!*e->armed) { engine_release(e); return T(@"The app could not be prepared, see the Log tab. Close it, open it again and try once more."); }
    open_app(bundle, NO);           // its threads run again and one of them calls in
    if (e->channel() || e->start()) { engine_release(e); return T(@"No connection to the app, see the Log tab. Close the app and try again."); }
    rl_log(@"[APPS] === tweaks run in %@ ===", a.name); keep_app_entered(bundle, pid); return nil;
}
void app_inject(NSString *bundle, void (^done)(NSString *)) {
    if (gBusy) { if (done) done(T(@"Another app is being entered right now.")); return; } gBusy = YES;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ @autoreleasepool {
        NSString *error = enter(bundle); if (error) rl_log(@"[APPS] %@: %@", bundle, error);
        dispatch_async(dispatch_get_main_queue(), ^{ gBusy = NO; if (done) done(error); }); } });
}

// ---------------- the tweaks ----------------
static NSString *app_of(NSDictionary *p) { id a = p[@"app"]; return [a isKindOfClass:NSString.class] && [a length] ? a : nil; }
NSArray<NSDictionary *> *app_tweaks(NSString *bundle) {
    NSMutableArray *a = [NSMutableArray array]; for (NSDictionary *p in sources_installed()) if ([app_of(p) isEqualToString:bundle] && rl_device_fits(p[@"only"])) [a addObject:p]; return a;
}
void tweak_script_set_active(NSString *identifier, BOOL on) {
    NSString *app = app_of(sources_installed_package(identifier)); if (!app) { script_set_active(identifier, on); return; }
    engine *e = engine_of(app); if (e) e->set_active(identifier, on);
}
BOOL tweak_script_is_loaded(NSString *identifier) { return app_of(sources_installed_package(identifier)) ? tweak_script_is_running(identifier) : script_is_loaded(identifier); }
BOOL tweak_script_is_running(NSString *identifier) {
    NSString *app = app_of(sources_installed_package(identifier)); if (!app) return script_is_running(identifier);
    engine *e = engine_of(app); return e && e->is_running(identifier);
}
NSString *app_eval(NSString *code) { return gNow && *gNow->ready ? gNow->eval(code) : @"no app entered"; }
NSString *app_eval_in(NSString *bundle, NSString *code) { engine *e = engine_of(bundle); return e ? e->eval(code) : @"not entered"; }
NSString *app_hook_stats(void) { return gNow && *gNow->ready ? gNow->stats() : @"no app entered"; }
