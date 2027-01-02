// resident.js in an ordinary app of the simulator: the same pieces as jinsb/Resident.m, made locally
#import <UIKit/UIKit.h>
#import <JavaScriptCore/JavaScriptCore.h>
#include <objc/runtime.h>
#include <dlfcn.h>
#include <sys/mman.h>
typedef struct { const char *sel, *types, *extended; int instance; } shown;
extern Protocol *objc_allocateProtocol(const char *); 
static void show(const char *cname, const char *pname, const shown *m, int n) {
    Class c = objc_getClass(cname); Protocol *p = objc_allocateProtocol(pname); const char **list = calloc(n + 1, 8);
    for (int i = 0; i < n; i++) { protocol_addMethodDescription(p, sel_registerName(m[i].sel), m[i].types, YES, m[i].instance); list[i] = strdup(m[i].extended ?: m[i].types); }
    protocol_addProtocol(p, objc_getProtocol("JSExport")); objc_registerProtocol(p); *(const char ***)((char *)(__bridge void *)p + 72) = list; class_addProtocol(c, p);
}
static JSContext *machine(NSString *role, JSContext *router, NSString *source) {
    JSContext *ctx = [[JSContext alloc] initWithVirtualMachine:[JSVirtualMachine new]]; void *mem = mmap(0, 0x100000, 3, MAP_PRIVATE | MAP_ANON, -1, 0);
    uint64_t first[3] = { (uint64_t)dlsym(RTLD_DEFAULT, "dlsym"), (uint64_t)sel_registerName("invokeUsingIMP:"), (uint64_t)(__bridge void *)router }; memcpy(mem, first, 24);
    JSObjectRef b = JSObjectMakeArrayBufferWithBytesNoCopy(ctx.JSGlobalContextRef, mem, 0x100000, NULL, NULL, NULL); JSValueProtect(ctx.JSGlobalContextRef, b);
    for (NSString *n in @[@"NSInvocation", @"NSMethodSignature", @"TMLBlock"]) ctx[n] = NSClassFromString(n);
    ctx[@"__memory"] = [JSValue valueWithJSValueRef:b inContext:ctx]; ctx[@"__address"] = @((uint64_t)mem); ctx[@"__role"] = role;
    [ctx evaluateScript:@"globalThis.__device={model:'sim',system:'27.2',width:400,height:800,scale:3,duo:false};globalThis.__build='x';0"];
    JSValue *v = [ctx evaluateScript:source]; printf("%s: %s %s\n", role.UTF8String, v.toString.UTF8String, ctx.exception ? ctx.exception.toString.UTF8String : ""); return ctx;
}
@interface TestView : UIView
@property (nonatomic, copy) NSString *text; @property (nonatomic) NSInteger level; @property (nonatomic, getter=isLit) BOOL lit;
@end
@implementation TestView { NSString *_secret; double _amount; }
- (instancetype)initWithFrame:(CGRect)f { if ((self = [super initWithFrame:f])) { _secret = @"hidden"; _amount = 2.5; } return self; }
- (double)scaled:(double)v by:(int)n { return v * n; }
- (CGRect)frameFor:(CGRect)r { return r; }
- (NSString *)title { return @"title"; }
- (void)take:(NSDictionary *)d { self.text = [NSString stringWithFormat:@"took %lu", (unsigned long)d.count]; }
- (void)work:(void (^)(void))done { done(); }
+ (NSString *)kindName { return @"kind"; }
- (int)shifted:(unsigned)x { return (int)(x >> 1); }
- (void)fire { }
@end
static JSContext *gCtx;
static void run(void) {
    NSString *doc = NSProcessInfo.processInfo.environment[@"DIR"]; NSString *(^file)(NSString *) = ^(NSString *n) { return [NSString stringWithContentsOfFile:[doc stringByAppendingPathComponent:n] encoding:NSUTF8StringEncoding error:nil]; };
    if (getenv("NAMES")) { NSMutableDictionary *d = [NSMutableDictionary dictionary]; for (NSString *l in [file(@"names.txt") componentsSeparatedByString:@"\n"]) { NSString *n = [l substringFromIndex:2]; void *p = dlsym(RTLD_DEFAULT, n.UTF8String); if (!p) continue;
            if ([l hasPrefix:@"d"]) d[n] = @(*(double *)p); else if ([l hasPrefix:@"f"]) d[n] = @(*(float *)p); else { void *raw = *(void **)p; if (!raw) continue; id o = (__bridge id)raw; if ([o isKindOfClass:NSString.class]) d[n] = [o isEqualToString:n] ? @YES : o; } }
        [[NSJSONSerialization dataWithJSONObject:d options:NSJSONWritingSortedKeys | NSJSONWritingWithoutEscapingSlashes error:nil] writeToFile:[doc stringByAppendingPathComponent:@"constants.json"] atomically:YES]; printf("constants %lu\n", (unsigned long)d.count); exit(0); }
    dlopen("/System/Library/PrivateFrameworks/TouchML.framework/TouchML", 2); if (!NSClassFromString(@"TMLBlock")) { dlopen([[NSProcessInfo.processInfo.environment[@"SIMULATOR_ROOT"] ?: @"" stringByAppendingString:@"/System/Library/PrivateFrameworks/TouchML.framework/TouchML"] UTF8String], 2); } printf("TouchML %d\n", NSClassFromString(@"TMLBlock") != nil);
    static const shown invocation[] = {
        { "getArgument:atIndex:", "v32@0:8Q16q24", NULL, 1 }, { "setArgument:atIndex:", "v32@0:8Q16q24", NULL, 1 }, { "getReturnValue:", "v24@0:8Q16", NULL, 1 }, { "setReturnValue:", "v24@0:8Q16", NULL, 1 }, { "setTarget:", "v24@0:8@16", NULL, 1 }, { "target", "@16@0:8", NULL, 1 },
        { "invoke", "v16@0:8", NULL, 1 }, { "retainArguments", "v16@0:8", NULL, 1 }, { "invocationWithMethodSignature:", "@24@0:8@16", NULL, 0 } };
    static const shown signature[] = { { "signatureWithObjCTypes:", "@24@0:8Q16", NULL, 0 } };
    static const shown block[] = { { "createBlockWithValueForJSFunction:argumentsEncoding:", "@32@0:8@16@24", "@32@0:8@\"JSValue\"16@\"NSString\"24", 0 } };
    show("NSInvocation", "JinsbInvocation", invocation, 9); show("NSMethodSignature", "JinsbSignature", signature, 1); show("TMLBlock", "JinsbBlock", block, 1);
    NSString *engine = file(@"resident.js"); JSContext *router = machine(@"router", nil, engine); gCtx = machine(@"scripts", router, engine);
    gCtx.exceptionHandler = ^(JSContext *c, JSValue *e) { printf("JS exception: %s\n", e.toString.UTF8String); };
    JSValue *j = gCtx[@"__jinsb"]; NSString *prefs = file(@"prefs.json") ?: @"{}";
    for (NSString *t in [NSProcessInfo.processInfo.environment[@"TWEAKS"] componentsSeparatedByString:@","]) printf("%s: %s\n", t.UTF8String, [[j invokeMethod:@"start" withArguments:@[t, prefs, file([t stringByAppendingString:@".js"])]] toString].UTF8String);
    void (^flush)(void) = ^{ NSString *l = [[j invokeMethod:@"log" withArguments:@[]] toString]; if (l.length) printf("%s\n", l.UTF8String); }; flush();
    extern void checks(UIWindow *, JSValue *); extern UIWindow *gWindow; checks(gWindow, j); flush();
    dispatch_after(dispatch_time(0, 2.5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ extern void later(void); later(); flush(); printf("DONE\n"); fflush(stdout); exit(0); });
}
@interface D : UIResponder <UIApplicationDelegate> @end
@implementation D
- (BOOL)application:(UIApplication *)a didFinishLaunchingWithOptions:(NSDictionary *)o { setbuf(stdout, NULL); return YES; }
- (UISceneConfiguration *)application:(UIApplication *)a configurationForConnectingSceneSession:(UISceneSession *)s options:(UISceneConnectionOptions *)o { UISceneConfiguration *c = [[UISceneConfiguration alloc] initWithName:nil sessionRole:s.role]; c.delegateClass = NSClassFromString(@"SD"); return c; }
@end
UIWindow *gWindow;
@interface SD : UIResponder <UIWindowSceneDelegate> @end
@implementation SD
- (void)scene:(UIScene *)s willConnectToSession:(UISceneSession *)x options:(UISceneConnectionOptions *)o { gWindow = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)s]; gWindow.rootViewController = [UIViewController new]; [gWindow makeKeyAndVisible]; dispatch_async(dispatch_get_main_queue(), ^{ run(); }); }
@end
int main(int c, char **v) { @autoreleasepool { return UIApplicationMain(c, v, nil, @"D"); } }
