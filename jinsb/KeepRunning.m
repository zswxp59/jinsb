//  KeepRunning.m - see KeepRunning.h.
//
//  The tweaks run in this app, so they end with it: when it is swiped away, when iOS ends it, and with SpringBoard.
//  Four things keep them going, each for what the one before cannot catch:
//
//  1. The card. Before the app switcher ends an app it asks -[SBDeviceApplicationSceneHandle
//     prefersKillingInSwitcherDisabled] (iOS answers YES for a phone call): hooked, YES for this app. The card
//     goes, but this app is not ended (seen on iOS 27.0.1), and nothing stops.
//  2. SpringBoard. Should this app end after all, SpringBoard starts it again in the background: a message planted next to
//     the dead-man switch (rl_gone_message, Hook.m).
//  3. nsurlsessiond. It outlives SpringBoard, keeps its list over a restart of the iPhone, and starts an app whose
//     background downloads have ended. So there are downloads that end when this app is gone. They come from this app
//     itself, over 127.0.0.1; nothing leaves the device:
//        hold    an answer without an end. The kernel closes the connection together with this process: the download is
//                complete, at once.
//        check   starts five minutes from now and asks "are you there?". This app answers and asks for the next one; a
//                dead app does not, and the download fails within a minute. It is there for what "hold" can miss: SpringBoard
//                is not up yet when the daemon calls it (it calls once), and a restart of the iPhone.
//        soon    the same a few seconds from now, asked for when SpringBoard has just ended or a start did not work out.
//     (nsurlsessiond of iOS 27.0.1: -[NDNWBackgroundSession wakeUpClient:] and its callers. It wakes no app that was quit in
//     the app switcher - see 1 and 2 for that - and none whose Background App Refresh is off.)
//     It takes its time over downloads an app asks for in the background - unless that app is in the middle of a background
//     task just then (currentDiscretionaryStatusWithOptionalTaskInfo:): so every one is asked for inside such a task.
//  4. This app, started in the background, starts the tweaks (inject_in_background) - within limits, KeepRules.h.
#import "KeepRunning.h"
#import "AppInject.h"
#import "Bridge.h"
#import "Inject.h"
#import "KeepRules.h"
#import "Kernel.h"
#import "Prefs.h"
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <signal.h>
#include <stdatomic.h>
#include <sys/socket.h>
#include <sys/sysctl.h>
#include <sys/time.h>

NSString *const kKeepRunning = @"keepRunning", *const kKeepAfterRestart = @"startAfterRestart", *const kKeepApps = @"keepTweakedApps";
enum { CHECK_EVERY = 300, CHECK_FIRST = 90, UP = 5 };      // seconds; UP: what a new SpringBoard needs before anything is done to it
extern void inject_in_background_until(double latest, void (^done)(NSString *why)); extern BOOL inject_is_busy(void); extern void MSHookMessageEx(Class cls, SEL sel, IMP imp, IMP *result);

BOOL keep_is_on(NSString *option) { return [NSUserDefaults.standardUserDefaults boolForKey:option]; }
BOOL keep_can_wake(void) { return UIApplication.sharedApplication.backgroundRefreshStatus == UIBackgroundRefreshStatusAvailable; }
static NSString *boot_id(void) {
    char b[64] = ""; size_t n = sizeof b - 1; if (!sysctlbyname("kern.bootsessionuuid", b, &n, NULL, 0) && b[0]) return @(b);
    struct timeval t = {0}; n = sizeof t; sysctlbyname("kern.boottime", &t, &n, NULL, 0); return [NSString stringWithFormat:@"%ld", (long)t.tv_sec];
}
// What has to survive a crash of the whole iPhone a moment later is forced to disk, in a file of its own (settings are not).
static NSString *record_path(void) { return [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject stringByAppendingPathComponent:@"keep-running.plist"]; }
static keep_record g_rec; static NSString *g_rec_boot; static int g_rec_sb;      // the boot and the SpringBoard of the last injection; -1: SpringBoard is another one by now, and it has had its time to come up
static BOOL record(void (^change)(keep_record *r)) {       // NO: it could not be written
    static NSObject *lock; static BOOL read_; static dispatch_once_t once; dispatch_once(&once, ^{ lock = [NSObject new]; });
    @synchronized (lock) {
        if (!read_) { read_ = YES; NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:record_path()]; g_rec = (keep_record){ [d[@"wanted"] intValue], [d[@"unsettled"] intValue], [d[@"starts"] intValue], [d[@"restarts"] intValue] }; g_rec_boot = [d[@"boot"] description]; g_rec_sb = [d[@"springboard"] intValue]; }
        if (!change) return YES; change(&g_rec);
        NSData *data = [NSPropertyListSerialization dataWithPropertyList:@{ @"wanted": @(g_rec.wanted), @"unsettled": @(g_rec.unsettled), @"starts": @(g_rec.starts), @"restarts": @(g_rec.restarts), @"boot": g_rec_boot ?: @"", @"springboard": @(g_rec_sb) } format:NSPropertyListXMLFormat_v1_0 options:0 error:NULL];
        NSString *path = record_path(), *new = [path stringByAppendingString:@".new"]; [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:NULL];
        int fd = open(new.fileSystemRepresentation, O_CREAT | O_TRUNC | O_WRONLY, 0600); BOOL ok = fd >= 0 && write(fd, data.bytes, data.length) == (ssize_t)data.length && !fcntl(fd, F_FULLFSYNC); if (fd >= 0) close(fd);
        ok = ok && !rename(new.fileSystemRepresentation, path.fileSystemRepresentation); if (ok && (fd = open(path.stringByDeletingLastPathComponent.fileSystemRepresentation, O_RDONLY)) >= 0) { fcntl(fd, F_FULLFSYNC); close(fd); }
        if (!ok) rl_log(@"[KEEP] the record could not be written: %s", strerror(errno)); return ok;
    }
}
static BOOL running(void) { return g_rl_ready && inj_target_alive(); }      // (g_rl_ready stays set when SpringBoard ends)
static BOOL in_front(void) {      // (applicationState says "background" until the window is there)
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) if (s.activationState == UISceneActivationStateForegroundActive || s.activationState == UISceneActivationStateForegroundInactive) return YES;
    return NO;
}

// ---------------- the answers, on 127.0.0.1 ----------------
static uint16_t g_port; static dispatch_source_t g_listen;
static void serve(int c) {
    int one = 1; struct timeval tv = { 5, 0 }; fcntl(c, F_SETFL, 0); setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof one); setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv); setsockopt(c, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof tv);
    char b[4096]; size_t n = 0; ssize_t r; b[0] = 0;
    while (n < sizeof b - 1 && (r = recv(c, b + n, sizeof b - 1 - n, 0)) > 0) { n += (size_t)r; b[n] = 0; if (strstr(b, "\r\n\r\n")) break; }
    int hold = !strncmp(b, "GET /hold", 9);
    const char *a = hold ? "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nCache-Control: no-store\r\nConnection: close\r\n\r\njinsb"      // no length: the body ends with the connection
                         : "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 2\r\nCache-Control: no-store\r\nConnection: close\r\n\r\nok";
    if (send(c, a, strlen(a), 0) < 0 || !hold) { close(c); return; }
    dispatch_source_t s = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)c, 0, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0)); if (!s) { close(c); return; }
    dispatch_source_set_event_handler(s, ^{ char x[256]; ssize_t k = recv(c, x, sizeof x, MSG_DONTWAIT); if (!k || (k < 0 && errno != EAGAIN && errno != EINTR)) dispatch_source_cancel(s); });      // the daemon has let go of it
    dispatch_source_set_cancel_handler(s, ^{ close(c); }); dispatch_resume(s);
}
static BOOL listen_here(void) {
    if (g_listen) return YES; int s = socket(AF_INET, SOCK_STREAM, 0); if (s < 0) return NO;
    struct sockaddr_in a = { .sin_len = sizeof a, .sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK) }; socklen_t n = sizeof a;
    if (bind(s, (struct sockaddr *)&a, sizeof a) || listen(s, 8) || getsockname(s, (struct sockaddr *)&a, &n)) { rl_log(@"[KEEP] no local port: %s", strerror(errno)); close(s); return NO; }
    fcntl(s, F_SETFL, O_NONBLOCK); g_port = ntohs(a.sin_port);
    g_listen = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)s, 0, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
    dispatch_source_set_event_handler(g_listen, ^{ int c; while ((c = accept(s, NULL, NULL)) >= 0) { int k = c; dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ serve(k); }); } });
    dispatch_resume(g_listen); return YES;
}

// ---------------- the downloads that end with this app ----------------
@interface JinsbKeeper : NSObject <NSURLSessionDownloadDelegate>
@end
static NSString *const kHold = @"hold", *const kCheck = @"check", *const kSoon = @"soon";
static BOOL g_kept;                          // the downloads are out, and asked for again when one of them ends
static NSString *g_mark;                     // on the downloads of this run of the app
static dispatch_queue_t keep_queue(void) { static dispatch_queue_t q; static dispatch_once_t once; dispatch_once(&once, ^{ q = dispatch_queue_create("rl.keep", DISPATCH_QUEUE_SERIAL); }); return q; }
static NSMutableDictionary<NSString *, NSNumber *> *g_current;      // the download that counts, by session; keep_queue only
static NSURLSession *session(NSString *name) {
    static NSMutableDictionary<NSString *, NSURLSession *> *all; static JinsbKeeper *keeper; static NSOperationQueue *q; static dispatch_once_t once;
    dispatch_once(&once, ^{ all = [NSMutableDictionary dictionary]; keeper = [JinsbKeeper new]; g_mark = NSUUID.UUID.UUIDString; q = [NSOperationQueue new]; q.maxConcurrentOperationCount = 1; });
    @synchronized (all) {
        NSURLSession *s = all[name]; if (s) return s;
        NSURLSessionConfiguration *c = [NSURLSessionConfiguration backgroundSessionConfigurationWithIdentifier:[NSString stringWithFormat:@"%@.keep.%@", NSBundle.mainBundle.bundleIdentifier, name]];
        c.sessionSendsLaunchEvents = YES; c.discretionary = NO; c.connectionProxyDictionary = @{};      // (a proxy set for the Wi-Fi network has no business here)
        // How long nobody has to answer before iOS gives up and starts this app. (Should iOS count from the request and not from
        // the start date, "check" simply comes round once a minute.)
        c.timeoutIntervalForResource = [name isEqualToString:kHold] ? 7 * 86400 : [name isEqualToString:kCheck] ? 60 : 15; c.timeoutIntervalForRequest = c.timeoutIntervalForResource;
        s = [NSURLSession sessionWithConfiguration:c delegate:keeper delegateQueue:q]; s.sessionDescription = name; all[name] = s; return s;
    }
}
static void drop(NSString *name) {           // all but the one that counts, whichever that is by then
    NSURLSession *s = session(name); [s getAllTasksWithCompletionHandler:^(NSArray<NSURLSessionTask *> *t) { dispatch_async(keep_queue(), ^{ NSNumber *n = g_current[name]; for (NSURLSessionTask *o in t) if (!n || o.taskIdentifier != n.unsignedIntegerValue) [o cancel]; }); }];
}
static void forget(NSString *name) { dispatch_async(keep_queue(), ^{ [g_current removeObjectForKey:name]; drop(name); }); }
static void ask(NSString *name, double in) {        // the new one first, then the old ones go: iOS wakes this app for a session that has none left
    UIApplication *app = UIApplication.sharedApplication; __block UIBackgroundTaskIdentifier task = [app beginBackgroundTaskWithName:@"keep.ask" expirationHandler:^{ [app endBackgroundTask:task]; task = UIBackgroundTaskInvalid; }];
    dispatch_sync(keep_queue(), ^{ if (!keep_is_on(kKeepRunning)) return;      // (switched off a moment ago)
        NSURLSession *s = session(name); NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%d/%@", g_port ?: 9, name]]];
        r.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData; r.timeoutInterval = s.configuration.timeoutIntervalForRequest;
        NSURLSessionDownloadTask *t = [s downloadTaskWithRequest:r]; t.taskDescription = g_mark; t.countOfBytesClientExpectsToSend = 300; t.countOfBytesClientExpectsToReceive = 300;
        if (in > 0) t.earliestBeginDate = [NSDate dateWithTimeIntervalSinceNow:in];
        if (!g_current) g_current = [NSMutableDictionary dictionary]; g_current[name] = @(t.taskIdentifier); [t resume]; drop(name); });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ if (task != UIBackgroundTaskInvalid) { [app endBackgroundTask:task]; task = UIBackgroundTaskInvalid; } });      // (the daemon has looked at it by then)
}
@implementation JinsbKeeper
- (void)URLSession:(NSURLSession *)s downloadTask:(NSURLSessionDownloadTask *)t didFinishDownloadingToURL:(NSURL *)file { }
- (void)URLSession:(NSURLSession *)s task:(NSURLSessionTask *)t didCompleteWithError:(NSError *)e {
    if (!g_kept || e.code == NSURLErrorCancelled || ![t.taskDescription isEqualToString:g_mark]) return; NSString *name = s.sessionDescription;      // (one of an earlier run: that is why this app was started)
    if ([name isEqualToString:kCheck]) ask(name, CHECK_EVERY);
    else if ([name isEqualToString:kHold]) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ if (g_kept) ask(name, 0); });      // (the daemon ended a download in which nothing moves)
}
@end

// ---------------- what SpringBoard does ----------------
@interface NSObject (KeepRunningRemote)
- (id)application; - (NSString *)bundleIdentifier; - (void)invalidate;
@end
static BOOL (*orig_protected)(id, SEL);
static BOOL is_protected(id handle, SEL sel) {       // (hooks run one at a time, on the tweak queue)
    static struct { uint64_t card; double at; __unsafe_unretained NSString *app; } seen[8]; static int turn; static NSMutableSet<NSString *> *names;      // whose card it is, for two seconds: the switcher may ask often while it moves
    @try { uint64_t card = rl_as_proxy(handle).remote; double now = CFAbsoluteTimeGetCurrent(); NSString *b = nil; for (int i = 0; i < 8; i++) if (seen[i].card == card && now - seen[i].at < 2) b = seen[i].app;
        if (!b && (b = [[handle application] bundleIdentifier])) { if (!names) names = [NSMutableSet set]; NSString *own = [names member:b]; if (!own) { own = [b copy]; [names addObject:own]; } b = own; seen[turn].card = card; seen[turn].at = now; seen[turn].app = own; turn = (turn + 1) % 8; }
        if (b && keep_is_on(kKeepRunning) && [b isEqualToString:NSBundle.mainBundle.bundleIdentifier]) return YES;
        if (b && keep_is_on(kKeepApps) && app_is_running_tweaks(b)) return YES;
    } @catch (id e) { rl_log(@"[KEEP] a card of the app switcher: %@", e); }
    return orig_protected ? orig_protected(handle, sel) : NO;
}
static void protect_cards(void) {            // (asked when a card is drawn in the switcher and when it is swiped away)
    static dispatch_once_t once; dispatch_once(&once, ^{ MSHookMessageEx(rl_getClass("SBDeviceApplicationSceneHandle"), NSSelectorFromString(@"prefersKillingInSwitcherDisabled"), (IMP)is_protected, (IMP *)&orig_protected); });
}
static void plant_return(void) {
    static NSMutableArray *owned; static uint64_t name; if (!owned) { owned = [NSMutableArray array]; name = rl_export(NSBundle.mainBundle.bundleIdentifier, owned); }      // (kept: SpringBoard needs the string when this app is gone)
    rl_gone_clear(); int r = rl_gone_message(1500000, rl_m(rl_class("UIApplication"), "sharedApplication", 0), "launchApplicationWithIdentifier:suspended:", name, 1);
    rl_log(@"[KEEP] SpringBoard %s", r ? "could not be told to start this app again" : "starts this app again should it end");
}
// SpringBoard's end. What this app holds of the old one is of no use for the new one, and iOS ends or stops it any moment now.
static BOOL g_opened;                        // the user has opened this app since then: it does not vanish under their finger, but once they leave
static void springboard_ended(void) {        // main thread; asked again every second
    static BOOL leaving; if (leaving || g_opened || kernel_busy()) return; leaving = YES;
    rl_log(@"[KEEP] SpringBoard has ended: this app ends too, and iOS starts it again"); ask(kSoon, 12);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{ if (g_opened) { leaving = NO; forget(kSoon); return; } exit(0); });
}
static void watch(void) {
    static dispatch_source_t tick, end; static uint64_t since; static BOOL quiet; if (tick) return; NSNotificationCenter *c = NSNotificationCenter.defaultCenter;
    [c addObserverForName:UIApplicationWillEnterForegroundNotification object:nil queue:nil usingBlock:^(NSNotification *n) { if (!inj_target_alive()) g_opened = YES; }];
    [c addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:nil usingBlock:^(NSNotification *n) { g_opened = NO; }];
    dispatch_queue_t q = dispatch_queue_create("rl.keep.watch", DISPATCH_QUEUE_SERIAL); since = clock_gettime_nsec_np(CLOCK_MONOTONIC);
    void (^look)(void) = ^{ @autoreleasepool {
        if (!inj_target_alive()) { record(NULL); if (g_kept && g_rec.wanted) dispatch_async(dispatch_get_main_queue(), ^{ springboard_ended(); }); return; }
        if (!quiet && clock_gettime_nsec_np(CLOCK_MONOTONIC) - since > KEEP_QUIET * NSEC_PER_SEC) { quiet = YES; if (g_kept) record(^(keep_record *r) { keep_fresh(r); }); } } };
    tick = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, q); dispatch_source_set_timer(tick, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), NSEC_PER_SEC, NSEC_PER_SEC / 3); dispatch_source_set_event_handler(tick, look); dispatch_resume(tick);
    end = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, (uintptr_t)g_inj_sbpid, DISPATCH_PROC_EXIT, q); if (end) { dispatch_source_set_event_handler(end, look); dispatch_resume(end); }      // (at once, where iOS allows it)
}
static NSMutableDictionary<NSString *, id> *g_guards;      // SpringBoard's assertions on apps with tweaks; tweak queue only
static void guard_app(NSString *bundle, int pid) {
    if (!keep_is_on(kKeepApps) || g_guards[bundle]) return; protect_cards(); id a = rl_protect(pid, 40); if (!g_guards) g_guards = [NSMutableDictionary dictionary]; if (a) g_guards[bundle] = a;      // 40: iOS ends it after the ordinary apps in the background, and before anything it needs itself
    rl_log(@"[KEEP] %@ cannot be swiped away while its tweaks run%@", bundle, a ? @", and iOS ends it late when memory runs short" : @"");
}
void keep_app_entered(NSString *bundle, int pid) { dispatch_async(rl_tweak_queue(), ^{ @autoreleasepool { [g_guards removeObjectForKey:bundle]; guard_app(bundle, pid); } }); }
static void keep_going(void) {               // on the tweak queue
    if (!running() || g_inj_local) return; BOOL apps = keep_is_on(kKeepApps), on = keep_is_on(kKeepRunning); if (on || apps) protect_cards();
    if (apps) app_each_running(^(NSString *b, int pid) { guard_app(b, pid); });
    else { NSDictionary *g = g_guards; g_guards = nil; for (NSString *b in g) @try { [g[b] invalidate]; } @catch (id e) { } }
    if (!on) { g_kept = NO; rl_gone_clear(); return; }
    record(^(keep_record *r) { r->wanted = 1; g_rec_boot = boot_id(); g_rec_sb = (int)g_inj_sbpid; });
    plant_return(); g_kept = YES; watch(); if (!listen_here()) return; ask(kHold, 0); ask(kCheck, CHECK_FIRST); forget(kSoon);
}
static void go_on(void) { if (g_rl_ready) dispatch_async(rl_tweak_queue(), ^{ @autoreleasepool { keep_going(); } }); }
void keep_set(NSString *option, BOOL on) {
    [NSUserDefaults.standardUserDefaults setBool:on forKey:option]; CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication);
    if ([option isEqualToString:kKeepRunning]) {
        if (on) { BOOL u = keep_is_on(@"injectUnsettled"); record(^(keep_record *r) { keep_fresh(r); r->unsettled = u; r->wanted = 0; }); }      // (wanted: once keep_going has seen that they run)
        else { g_kept = NO; for (NSString *n in @[kHold, kCheck, kSoon]) forget(n); }
    }
    go_on();
}
void keep_settled(void) { if (keep_is_on(kKeepRunning)) record(^(keep_record *r) { r->unsettled = 0; }); }
void keep_injecting(BOOL asked) { if (keep_is_on(kKeepRunning)) record(^(keep_record *r) { r->unsettled = 1; if (asked) keep_fresh(r); }); }
void keep_injected(void) { go_on(); }
void keep_stopping(void) { if (keep_is_on(kKeepRunning)) record(^(keep_record *r) { r->wanted = 0; }); }
void keep_still_here(void) { if (keep_is_on(kKeepRunning) && g_kept && running()) { record(NULL); if (!g_rec.wanted) record(^(keep_record *r) { r->wanted = 1; }); } }
NSString *keep_restart(void) {
    if (kernel_busy() || app_is_entering()) return T(@"Another app is being entered right now.");
    [NSUserDefaults.standardUserDefaults setBool:NO forKey:@"injectUnsettled"]; CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication);
    record(^(keep_record *r) { keep_fresh(r); r->unsettled = 0; r->wanted = 1; }); rl_log(@"[KEEP] this app ends and starts again with the tweaks");
    [UIApplication.sharedApplication performSelector:NSSelectorFromString(@"suspend")];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ if (inj_target_alive()) rl_hooks_remove_all(); else { ask(kSoon, 3); usleep(700000); } exit(0); }); return nil;
}

// ---------------- started in the background ----------------
static BOOL g_woken, g_deciding; static NSMutableArray *g_events;
static NSString *why_not(void) {
    record(NULL); BOOL same = [boot_id() isEqual:g_rec_boot]; keep_record r = g_rec; r.unsettled |= keep_is_on(@"injectUnsettled");
    const char *no = keep_refusal(&r, keep_is_on(kKeepRunning), keep_is_on(kKeepAfterRestart), same); return no ? @(no) : nil;
}
static void decide(void) {                   // main thread
    if (g_deciding) return; g_deciding = YES; UIApplication *app = UIApplication.sharedApplication;
    __block UIBackgroundTaskIdentifier task = [app beginBackgroundTaskWithName:@"keep" expirationHandler:^{ [app endBackgroundTask:task]; task = UIBackgroundTaskInvalid; }];
    void (^end)(void) = ^{ g_deciding = NO; NSArray *e = g_events; g_events = nil; for (void (^done)(void) in e) done(); if (task != UIBackgroundTaskInvalid) { [app endBackgroundTask:task]; task = UIBackgroundTaskInvalid; } };
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{       // opened by the user: the window is there by now
        if (g_rl_ready && !inj_target_alive() && keep_is_on(kKeepRunning) && g_rec.wanted) { springboard_ended(); end(); return; }      // it slept through SpringBoard's end: only a new process can inject again
        if (g_rl_ready || in_front()) { end(); return; }
        void (^refuse)(NSString *) = ^(NSString *no) { rl_log(@"[KEEP] started in the background, but the tweaks are not: %@. Open jinsb and tap Inject", no); end(); };
        NSString *no = why_not(); if (no) { refuse(no); return; }
        BOOL same = [boot_id() isEqual:g_rec_boot], young = !same || !g_rec_sb || (g_rec_sb > 0 && kill(g_rec_sb, 0) && errno == ESRCH);      // this is another SpringBoard than the one before: it may have come up only just now
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (young ? UP : 0) * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            if (g_rl_ready || in_front() || inject_is_busy()) { end(); return; }      // the user has opened this app in the meantime: it is up to them
            NSString *no = why_not(); if (no) { refuse(no); return; }
            if (!record(^(keep_record *r) { keep_count(r, same); g_rec_boot = boot_id(); if (young) g_rec_sb = -1; })) { refuse(@"this start could not be recorded"); return; }      // (on disk before anything happens: a start that nobody counts could repeat for ever)
            rl_log(@"[KEEP] started in the background by %s: the tweaks start again (start %d, %s SpringBoard)", g_woken ? "iOS" : "SpringBoard", g_rec.starts, young ? "a new" : "the same");
            double left = app.backgroundTimeRemaining, now = CFAbsoluteTimeGetCurrent();      // SpringBoard is not touched unless 14 s are left for the rest, as with the shortcut
            inject_in_background_until(now + MAX(0.1, MIN(16, left - 14)), ^(NSString *why) { if (why) { rl_log(@"[KEEP] that did not work: %@", why); ask(kSoon, 60); } end(); }); });      // (the next try finds more ready than this one did: the slide, the kernelcache)
    });
}
void keep_launched(void) { prefs_keep_copy(); if (keep_is_on(kKeepRunning)) { record(NULL); decide(); } }
void keep_session_events(NSString *identifier, void (^done)(void)) {
    NSString *name = [identifier componentsSeparatedByString:@"."].lastObject; if (![@[kHold, kCheck, kSoon] containsObject:name]) { done(); return; }
    session(name); g_woken = YES; if (!g_events) g_events = [NSMutableArray array]; [g_events addObject:[done copy]]; decide();
}
