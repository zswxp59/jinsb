//  Resident.m - the script engine that stays: see Resident.h.
//
//  Script.m runs a script in this app and reaches the target through the pumps. When this app ends, so do its hooks. Here
//  the script runs in the target: its own JavaScriptCore carries it out, on its main thread. No code of this app is there,
//  and none is needed: everything that takes part is iOS's own, signed code. This file only puts the pieces together,
//  through the bridge, once:
//   * NSInvocation, NSMethodSignature and TMLBlock are shown to JavaScript. JavaScriptCore shows the methods of a protocol
//     that inherits JSExport, so three such protocols are made at run time. They say of a pointer that it is a number.
//     The types JavaScriptCore reads are a field that only the compiler fills in (_extendedMethodTypes): set by hand.
//   * TMLBlock is in TouchML, a private framework of iOS: it makes a block out of a JavaScript function. That is how
//     Objective-C comes back into the script (hooks, timers).
//   * A piece of memory both sides read and write: a pointer of 64 bits does not fit into a number of JavaScript.
//   * resident.js, which makes the functions a script tweak knows (cls, hook, always, views, ...) out of these. It runs twice,
//     in two virtual machines: one for the scripts, one that is asked for each call of a hooked method.
//  The context hangs on a class of the target. A later run of this app finds it there and goes on with it, tweaks and all.
//  It ends with the target: after a respring or a restart the tweaks have to be started again.
#import "Resident.h"
#import "Bridge.h"
#import "Inject.h"
#import "Pump.h"
#import "Prefs.h"
#import "LastCall.h"
#import <UIKit/UIKit.h>
#include <sys/utsname.h>
#include <sys/mman.h>
#include <fcntl.h>

#define MEMORY 0x100000u                      // resident.js: slots, guards, cells, names
#define LARGEST 0x30000u                      // a script beyond that does not fit through the bridge at once: it goes in parts, ...
#define PART 0x8000u                          // ... of so many UTF-16 units. As JSON one takes 6 bytes at most: half of what rl_scratch() holds
#define MOST 0x200000u                        // as large as a package may be (Sources.m). Script.m's engine takes what is beyond that
static uint64_t g_ctx; static int g_failed;   // the JSContext in the target. Everything here happens on the tweak queue, ...
static void on_queue(void (^block)(void)) { if (rl_on_tweak_thread()) block(); else dispatch_sync(rl_tweak_queue(), block); }
static void later(void (^block)(void)) { if (rl_on_tweak_thread()) block(); else dispatch_async(rl_tweak_queue(), block); }      // an app that sleeps does not answer: whoever switches one of its tweaks must not wait for that
static NSMutableDictionary<NSString *, NSNumber *> *tweaks(void) { static NSMutableDictionary *d; static dispatch_once_t once; dispatch_once(&once, ^{ d = [NSMutableDictionary dictionary]; }); return d; }
static NSNumber *state(NSString *identifier) { NSMutableDictionary *d = tweaks(); @synchronized (d) { return d[identifier]; } }        // ... but this is asked from anywhere: nil = not there, else on or off
static void set_state(NSString *identifier, NSNumber *on) { NSMutableDictionary *d = tweaks(); @synchronized (d) { if (on) d[identifier] = on; else [d removeObjectForKey:identifier]; } }

BOOL rl_resident_wanted(void) {
#ifdef RL_APP_ENGINE                          // Not in the keyboard (no exception port there, see Inject.m): iOS refuses thread_get_state() in it (KERN_DENIED), and the
    extern uint64_t g_inj_excname; if (!g_inj_excname) return NO;       // garbage collector of JavaScriptCore ends the process then, some seconds after the first script (#167)
#endif
    return ![[NSUserDefaults.standardUserDefaults objectForKey:kResident] isEqual:@NO];
}

// ---------------- JavaScript there ----------------
static NSString *js(NSString *code) {         // the result as text; nil = an exception (logged) or no answer
    if (!(rl_c("pthread_main_np", 0) & 1)) { rl_log(@"[STAY] not asked: a call from another thread of the target is being answered"); return nil; }       // (only the main thread may enter the scripts, see resident.js)
    NSMutableArray *owned = [NSMutableArray array]; uint64_t c = rl_export(code, owned), v = c ? rl_m_retained(g_ctx, "evaluateScript:", 1, c) : 0, e = rl_m_retained(g_ctx, "exception", 0), s = rl_m_retained(e ? e : v, "toString", 0);
    id text = s ? rl_import(s, 0, 1) : nil; if (![text isKindOfClass:NSString.class]) text = nil;
    if (e) { rl_log(@"[STAY] JavaScript: %@", text); text = nil; rl_m(g_ctx, "setException:", 1, 0ull); rl_release_later(e); }
    if (v) rl_release_later(v); rl_release_owned(owned); return text;
}
static NSString *call(NSString *function, NSArray<NSString *> *arguments) {      // __jinsb.function("...", "...")
    NSData *d = [NSJSONSerialization dataWithJSONObject:arguments options:0 error:nil]; return d ? js([NSString stringWithFormat:@"String(__jinsb.%@(...%@))", function, [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding]]) : nil;
}
static void drain(void) {
    NSString *l = js(@"__jinsb.log()"); if (l.length) for (NSString *line in [l componentsSeparatedByString:@"\n"]) rl_log(@"%@", line);
    NSString *c = js(@"__jinsb.changes ? __jinsb.changes() : ''"); NSArray *all = c.length ? [NSJSONSerialization JSONObjectWithData:[c dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil] : nil;       // settings that tweaks have changed (setPref)
    if ([all isKindOfClass:NSArray.class]) for (NSArray *x in all) { for (NSDictionary *r in prefs_schema(x[0])) if ([r[@"key"] isEqual:x[1]]) { prefs_set(x[0], x[1], x[2]); rl_log(@"[JS %@] set %@ to %@", x[0], x[1], x[2]); break; } }
}
static void drain_from_now_on(void) {         // what the tweaks log later on is fetched now and then
#ifndef RL_APP_ENGINE                        // (not from an app: it may sleep, and the queue would stand still until it wakes)
    static dispatch_source_t t; if (t) return; t = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, rl_tweak_queue());
    dispatch_source_set_timer(t, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC), 10 * NSEC_PER_SEC, 2 * NSEC_PER_SEC); dispatch_block_t turn = ^{ @autoreleasepool { if (g_ctx && g_rl_ready && inj_target_alive()) drain(); } };
    extern dispatch_block_t jinsb_resting(dispatch_source_t source, dispatch_block_t block); turn = jinsb_resting(t, turn);        // (rests while the display is off)
    dispatch_source_set_event_handler(t, turn); dispatch_resume(t);
#endif
}

// ---------------- the pieces ----------------
static void put(uint64_t at, const void *bytes, size_t n) { uint64_t t; memcpy(rl_scratch(n, &t), bytes, n); rl_c("memcpy", 3, at, t, (uint64_t)n); }
static void get(void *bytes, uint64_t at, size_t n) { uint64_t t; void *l = rl_scratch(n, &t); rl_c("memcpy", 3, t, at, (uint64_t)n); memcpy(bytes, l, n); }
typedef struct { const char *sel, *types, *extended; int instance; } shown;       // extended NULL: the same as types
static const char *show(const char *cname, const char *pname, const shown *m, int n) {        // NULL = done, else what went wrong
    uint64_t c = rl_class(cname), js_export = rl_c("objc_getProtocol", 1, rl_cstr("JSExport")); if (!c || !js_export) return "a class or JSExport is missing";
    if (rl_c("objc_getProtocol", 1, rl_cstr(pname))) return NULL;                  // a start before this one came as far as that
    for (int i = 0; i < n; i++) if (!rl_c(m[i].instance ? "class_getInstanceMethod" : "class_getClassMethod", 2, c, rl_sel(m[i].sel))) return m[i].sel;
    uint64_t p = rl_c("objc_allocateProtocol", 1, rl_cstr(pname)), list = rl_c("calloc", 2, (uint64_t)n + 1, 8ull), text[16] = {0}; if (!p || !list || n > 15) return "no protocol";
    for (int i = 0; i < n; i++) {       // the instance methods come first in `m`: that is the order of _extendedMethodTypes
        rl_c("protocol_addMethodDescription", 5, p, rl_sel(m[i].sel), rl_cstr(m[i].types), 1ull, (uint64_t)m[i].instance);
        if (!(text[i] = rl_c("strdup", 1, rl_cstr(m[i].extended ?: m[i].types)))) return "no memory"; }
    put(list, text, 8 * (size_t)n); rl_c("protocol_addProtocol", 2, p, js_export); rl_c("objc_registerProtocol", 1, p);
    // protocol_t: isa, name, protocols, four method lists, properties (8 bytes each), uint32 size, uint32 flags, _extendedMethodTypes
    struct { uint32_t size, flags; uint64_t extended; } tail; get(&tail, p + 64, sizeof tail); if (tail.size < 80 || tail.size > 0x200 || tail.extended) return "a protocol looks different on this version of iOS";
    put(p + 72, &list, 8); return rl_c("class_addProtocol", 2, c, p) & 0xff ? NULL : "the protocol does not go to the class";
}
static NSString *device_json(void) {
    struct utsname u; uname(&u); CGRect b = UIScreen.mainScreen.bounds;
    NSDictionary *d = @{ @"model": @(u.machine), @"system": UIDevice.currentDevice.systemVersion ?: @"", @"width": @(b.size.width), @"height": @(b.size.height), @"scale": @(UIScreen.mainScreen.scale), @"duo": rl_device_is_duo() ? @YES : @NO };
    return [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:d options:0 error:nil] encoding:NSUTF8StringEncoding];
}
static uint64_t key(void) { return rl_sel("jinsbResidentEngine"); }       // (a selector is the same pointer in every run of this app)
static NSString *build_id(void);
static NSDictionary *shipped(void) {          // stay.json (tools/make_stay.py): resident.js, and the tweaks of this app that are there as a script
    static NSDictionary *d; static dispatch_once_t once; dispatch_once(&once, ^{ NSData *j = [NSData dataWithContentsOfFile:[NSBundle.mainBundle pathForResource:@"stay" ofType:@"json"] ?: @""]; id o = j ? [NSJSONSerialization JSONObjectWithData:j options:0 error:nil] : nil; d = [o isKindOfClass:NSDictionary.class] ? o : @{}; }); return d;
}
static NSString *engine_source(void) { return shipped()[@"engine"]; }
NSString *rl_resident_builtin(NSString *name) { return rl_resident_wanted() ? shipped()[@"tweaks"][name] : nil; }

static NSString *build_id(void) { uint64_t h = 0xcbf29ce484222325ull; for (const char *c = engine_source().UTF8String; c && *c; c++) h = (h ^ (uint8_t)*c) * 0x100000001b3ull; return [NSString stringWithFormat:@"%016llx", h]; }      // which resident.js it is

// A virtual machine of JavaScriptCore with resident.js in it. There are two, see there: the router and the scripts.
static const char *machine(NSString *role, uint64_t router, uint64_t *out) {       // NULL = done, else what went wrong
    uint64_t vm = rl_m(rl_m(rl_class("JSVirtualMachine"), "alloc", 0), "init", 0), ctx = vm ? rl_m(rl_m(rl_class("JSContext"), "alloc", 0), "initWithVirtualMachine:", 1, vm) : 0; if (vm) rl_release_later(vm); if (!ctx) return "no JavaScript context";
    uint64_t mem = rl_c("mmap", 6, 0ull, (uint64_t)MEMORY, (uint64_t)(PROT_READ | PROT_WRITE), (uint64_t)(MAP_PRIVATE | MAP_ANON), 0xffffffffull, 0ull); if (!mem || (mem & 0xfff)) { rl_release_later(ctx); return "no memory"; }
#ifndef RL_APP_ENGINE
    extern uint64_t g_inj_sbpid; const char *file = router ? last_call_stay_path((int)g_inj_sbpid) : NULL;       // the last page is a file this app can read after a crash; where that fails it is memory like the rest
    int fd = file ? (int)rl_c("open", 2, rl_cstr(file), (uint64_t)O_RDWR) : -1;
    if (fd >= 0) { uint64_t at = mem + MEMORY - LAST_CALL_PAGE; if (rl_c("mmap", 6, at, (uint64_t)LAST_CALL_PAGE, (uint64_t)(PROT_READ | PROT_WRITE), (uint64_t)(MAP_SHARED | MAP_FIXED), (uint64_t)fd, 0ull) != at) rl_c("mmap", 6, at, (uint64_t)LAST_CALL_PAGE, (uint64_t)(PROT_READ | PROT_WRITE), (uint64_t)(MAP_PRIVATE | MAP_ANON | MAP_FIXED), 0xffffffffull, 0ull);
        rl_c("close", 1, (uint64_t)fd); }
    if (router && fd < 0) rl_log(@"[STAY] no record of the last call: a crash will not name the tweak");
#endif
    uint64_t first[3] = { rl_fn("dlsym"), rl_sel("invokeUsingIMP:"), router }; put(mem, first, sizeof first);       // (all 64 bits: an object of SpringBoard has a tag in the upper ones)
    uint64_t ref = rl_m(ctx, "JSGlobalContextRef", 0), buf = rl_c("JSObjectMakeArrayBufferWithBytesNoCopy", 6, ref, mem, (uint64_t)MEMORY, 0ull, 0ull, 0ull); if (!buf) { rl_release_later(ctx); return "no buffer"; }
    rl_c("JSValueProtect", 2, ref, buf); uint64_t value = rl_m_retained(rl_class("JSValue"), "valueWithJSValueRef:inContext:", 2, buf, ctx);
    NSMutableArray *owned = [NSMutableArray array]; void (^global)(NSString *, uint64_t) = ^(NSString *name, uint64_t object) { rl_m(ctx, "setObject:forKeyedSubscript:", 2, object, rl_export(name, owned)); };
    for (NSString *n in @[@"NSInvocation", @"NSMethodSignature", @"TMLBlock"]) global(n, rl_class(n.UTF8String));
    global(@"__memory", value); global(@"__address", rl_export(@(mem), owned)); global(@"__role", rl_export(role, owned)); rl_release_later(value); rl_release_owned(owned);
    uint64_t was = g_ctx; g_ctx = ctx; js([NSString stringWithFormat:@"globalThis.__device = %@; globalThis.__build = '%@'; 0", device_json(), build_id()]); NSString *how = js(engine_source()); g_ctx = was;
    if (![how isEqualToString:@"ready"]) { rl_log(@"[STAY] %@: %@", role, how); rl_release_later(ctx); return "resident.js did not start"; } *out = ctx; return NULL;
}

static const char *build(void) {              // NULL = g_ctx is ready
    if (!engine_source().length) return "stay.json is missing in this app";
    // TouchML brings categories along that replace four methods of UIKit and Foundation: what was there comes back
    static const char *const kept[4][2] = { { "UITextField", "canPerformAction:withSender:" }, { "UIView", "setGestureRecognizers:" }, { "UIAccessibilityCustomAction", "init" }, { "NSURL", "queryParameters" } };
    uint64_t cls[4], sel[4], imp[4], types[4]; for (int i = 0; i < 4; i++) { cls[i] = rl_class(kept[i][0]); sel[i] = rl_sel(kept[i][1]); uint64_t m = cls[i] ? rl_c("class_getInstanceMethod", 2, cls[i], sel[i]) : 0; imp[i] = m ? rl_c("method_getImplementation", 1, m) : 0; types[i] = m ? rl_c("method_getTypeEncoding", 1, m) : 0; }
    if (!rl_c("dlopen", 2, rl_cstr("/System/Library/Frameworks/JavaScriptCore.framework/JavaScriptCore"), 2ull)) return "no JavaScriptCore";
    int loaded = rl_c("dlopen", 2, rl_cstr("/System/Library/PrivateFrameworks/TouchML.framework/TouchML"), 2ull) != 0;
    for (int i = 0; i < 4; i++) if (imp[i] && rl_c("class_getMethodImplementation", 2, cls[i], sel[i]) != imp[i]) rl_c("class_replaceMethod", 4, cls[i], sel[i], imp[i], types[i]);
    if (!loaded) return "no TouchML";
    static const shown invocation[] = {
        { "getArgument:atIndex:", "v32@0:8Q16q24", NULL, 1 }, { "setArgument:atIndex:", "v32@0:8Q16q24", NULL, 1 }, { "getReturnValue:", "v24@0:8Q16", NULL, 1 }, { "setReturnValue:", "v24@0:8Q16", NULL, 1 }, { "setTarget:", "v24@0:8@16", NULL, 1 }, { "target", "@16@0:8", NULL, 1 },
        { "invoke", "v16@0:8", NULL, 1 }, { "retainArguments", "v16@0:8", NULL, 1 }, { "invocationWithMethodSignature:", "@24@0:8@16", NULL, 0 } };
    static const shown signature[] = { { "signatureWithObjCTypes:", "@24@0:8Q16", NULL, 0 } };
    static const shown block[] = { { "createBlockWithValueForJSFunction:argumentsEncoding:", "@32@0:8@16@24", "@32@0:8@\"JSValue\"16@\"NSString\"24", 0 } };
    const char *bad = show("NSInvocation", "JinsbInvocation", invocation, 9) ?: show("NSMethodSignature", "JinsbSignature", signature, 1) ?: show("TMLBlock", "JinsbBlock", block, 1); if (bad) return bad;
    uint64_t router = 0, scripts = 0; bad = machine(@"router", 0, &router); if (bad) return bad; if ((bad = machine(@"scripts", router, &scripts))) { rl_release_later(router); return bad; }
    g_ctx = scripts;                             // (the router belongs to it from here on: nothing gives it back)
    rl_c("objc_setAssociatedObject", 4, rl_class("NSInvocation"), key(), scripts, 1ull /* retained */); return NULL;
}
static BOOL ready(BOOL make) {
    if (g_ctx) return YES; if (!g_rl_ready || g_inj_local || g_failed) return NO;
    uint64_t there = rl_class("NSInvocation") ? rl_c("objc_getAssociatedObject", 2, rl_class("NSInvocation"), key()) : 0;
    if (there) {
        g_ctx = there; NSString *v = js(@"String(__jinsb.build)"), *l = js(@"__jinsb.list()"); NSArray *list = l ? [NSJSONSerialization JSONObjectWithData:[l dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil] : nil;
        if (![list isKindOfClass:NSArray.class]) { g_ctx = 0; g_failed = 1; rl_log(@"[STAY] the engine an earlier run left here does not answer: script tweaks run in jinsb until the next respring"); return NO; }
        for (NSDictionary *t in list) set_state(t[@"id"], t[@"active"]);
        rl_log(@"[STAY] the script engine is here already, with %lu tweak(s)", (unsigned long)list.count);
        if (![build_id() isEqualToString:v ?: @""]) rl_log(@"[STAY] it is of another version of jinsb and stays until the next respring");
        drain(); drain_from_now_on(); return YES;
    }
    if (!make) return NO; double t = CFAbsoluteTimeGetCurrent(); const char *bad = build();
    if (bad) { g_failed = 1; rl_log(@"[STAY] script tweaks cannot live there without jinsb: %s. They run in jinsb, as before", bad); return NO; }
    rl_log(@"[STAY] the script engine is in place (%.0f ms): script tweaks need jinsb no more, until the next respring", (CFAbsoluteTimeGetCurrent() - t) * 1000); drain(); drain_from_now_on(); return YES;
}

// ---------------- tweaks ----------------
static NSString *settings_of(NSString *identifier) {        // all settings with their values, as JSON
    NSMutableDictionary *d = [NSMutableDictionary dictionary]; for (NSDictionary *r in prefs_schema(identifier)) { NSString *k = r[@"key"]; if (![k isKindOfClass:NSString.class] || !k.length) continue; id v = prefs_get(identifier, k); if (v && [NSJSONSerialization isValidJSONObject:@[v]]) d[k] = v; }
    if (rl_resident_builtin(identifier)) d[@"_documents"] = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;        // (for Themes)
    return [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:d options:NSJSONWritingSortedKeys error:nil] encoding:NSUTF8StringEncoding];
}
static void follow_settings(NSString *identifier) {
    static NSMutableSet *known; if (!known) known = [NSMutableSet set]; if ([known containsObject:identifier]) return; [known addObject:identifier];
    rl_pref_changed(identifier.UTF8String, ^{ later(^{ @autoreleasepool { if (g_ctx && g_rl_ready && state(identifier)) { call(@"setPrefs", @[identifier, settings_of(identifier)]); drain(); } } }); });
}
static NSString *hand_over(NSString *identifier, NSString *script) {       // what start() says; nil = the script did not get there
    NSUInteger size = [script lengthOfBytesUsingEncoding:NSUTF8StringEncoding], n = script.length, k = 0; if (size > MOST) return nil;
    if (size <= LARGEST) return call(@"start", @[identifier, settings_of(identifier), script]);
    if (![js(@"typeof __jinsb.part") isEqualToString:@"function"]) return nil;       // (an engine of an older version is still there)
    for (NSUInteger at = 0, to; at < n; at = to, k++) @autoreleasepool {
        to = MIN(at + PART, n); if (to < n && CFStringIsSurrogateHighCharacter([script characterAtIndex:to - 1])) to--;      // (half a character is no JSON)
        if (![call(@"part", @[identifier, @(k).stringValue, [script substringWithRange:NSMakeRange(at, to - at)]]) isEqualToString:@"ok"]) return nil; }
    return call(@"start", @[identifier, settings_of(identifier), @"", @(n).stringValue]);
}
BOOL rl_resident_start(NSString *identifier, NSString *script) {
    __block BOOL done = NO; on_queue(^{ @autoreleasepool {
        if (!ready([script lengthOfBytesUsingEncoding:NSUTF8StringEncoding] <= MOST)) return; follow_settings(identifier);
        NSString *r = hand_over(identifier, script); drain(); done = [r isEqualToString:@"started"] || [r isEqualToString:@"here already"];
        if (done) { set_state(identifier, @YES); rl_log(@"[JS %@] %@; it stays without jinsb", identifier, r); }
        else if (rl_resident_stop(identifier)) rl_log(@"[STAY] %@ did not start there: it runs in jinsb", identifier); else done = YES; } });
    return done;
}
BOOL rl_resident_has(NSString *identifier) { return state(identifier) != nil; }
BOOL rl_resident_is_active(NSString *identifier) { return state(identifier).boolValue; }
void rl_resident_set_active(NSString *identifier, BOOL active) {
    NSNumber *was = state(identifier); if (!was || was.boolValue == active) return; set_state(identifier, @(active));
    later(^{ @autoreleasepool { if (!g_ctx || !g_rl_ready) return; if (active) call(@"setPrefs", @[identifier, settings_of(identifier)]); call(active ? @"switchOn" : @"switchOff", @[identifier]); rl_log(@"[JS %@] %@", identifier, active ? @"on" : @"off"); drain(); } });
}
BOOL rl_resident_stop(NSString *identifier) {
    __block BOOL ended = YES; on_queue(^{ @autoreleasepool { if (!g_ctx || !g_rl_ready) return;
        ended = call(@"stop", @[identifier]) != nil || !state(identifier); drain(); if (ended) { set_state(identifier, nil); return; }
        if (!rl_resident_is_active(identifier) && call(@"switchOn", @[identifier])) set_state(identifier, @YES);
        rl_log(@"[STAY] %@: the version that is there did not end. It stays until the next start", identifier); } });
    return ended;
}
void rl_resident_adopt(NSArray<NSString *> *identifiers) {
    on_queue(^{ @autoreleasepool { if (!ready(NO)) return; NSData *d = [NSJSONSerialization dataWithJSONObject:identifiers options:0 error:nil];
        NSString *gone = call(@"stopOthers", @[[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding]]); if (gone.length) rl_log(@"[STAY] ended, as they are switched off or removed: %@", gone);
        for (NSString *i in [gone componentsSeparatedByString:@", "]) set_state(i, nil); drain(); } });
}
NSString *rl_resident_eval(NSString *code) { __block NSString *r; on_queue(^{ if (!ready(YES)) { r = @"not possible here, see the log"; return; } r = call(@"evaluate", @[code]) ?: @"exception, see the log"; drain(); }); return r; }
void rl_resident_reset(void) {
    on_queue(^{ g_ctx = 0; g_failed = 0; NSMutableDictionary *d = tweaks(); @synchronized (d) { [d removeAllObjects]; } });
}
