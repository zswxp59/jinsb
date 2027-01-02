// ClipLog: a history of what was copied, text and images, in a panel over any app. After ClipLog by the same author,
// where a daemon watches the touches; here a long swipe up that starts on the keyboard is seen by a gesture recognizer in
// SpringBoard's window for system gestures, which gets the touches over every app. Also: a strip at the side of the
// screen, or the Action button (RealActionButton). iOS can ask before SpringBoard reads
// what was copied (#119, #121): with "late" on it is only read when the list opens.
// The history stays in this app's Library/ClipLog (not shown in the Files app): history.plist and one file per image.
#import <UIKit/UIKit.h>
#import <CommonCrypto/CommonDigest.h>
#import <notify.h>
#include <sys/stat.h>
#include <unistd.h>
#define CL "ClipLog"
#define CL_TAG 0x434C47
uint64_t rl_c(const char *function, int count, ...);       // a C function called in SpringBoard

@interface NSObject (ClipLogSystem)
- (id)systemUIScenesCoordinator; - (id)inputUISceneController; - (id)systemGestureManager; - (UIWindow *)windowForSystemGestures; - (id)displayIdentity;
- (long)activeInterfaceOrientation; - (id)windowSceneManager; - (id)activeDisplayWindowScene;
+ (id)sharedInstance; - (void)addGestureRecognizer:(UIGestureRecognizer *)g toDisplayWithIdentity:(id)display;
- (BOOL)pointInScreenFixedCoordinateSpace:(CGPoint)point isInsideKeyboardContentOnDisplay:(id)display;
@end

// ---- history ----
// An entry: { text, date } or { file, type, hash, size, date }.
static NSMutableArray<NSDictionary *> *clRecent, *clKept;
static NSString *clFolder(void) { static NSString *f; if (!f) f = [NSSearchPathForDirectoriesInDomains(NSLibraryDirectory, NSUserDomainMask, YES).firstObject stringByAppendingPathComponent:@"ClipLog"]; return f; }
static NSString *clPath(NSDictionary *e) { return [clFolder() stringByAppendingPathComponent:[e[@"file"] lastPathComponent]]; }
static void clSave(void) { [@{ @"recents": clRecent, @"favorites": clKept } writeToFile:[clFolder() stringByAppendingPathComponent:@"history.plist"] atomically:YES]; }
static void clLoad(void) {
    mkdir(clFolder().fileSystemRepresentation, 0755);
    NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:[clFolder() stringByAppendingPathComponent:@"history.plist"]];
    clRecent = [d[@"recents"] mutableCopy] ?: [NSMutableArray array]; clKept = [d[@"favorites"] mutableCopy] ?: [NSMutableArray array];
}
static void clDrop(NSDictionary *e) { if (e[@"file"]) unlink(clPath(e).fileSystemRepresentation); }
static void clTrim(void) {
    NSInteger most = (NSInteger)rl_pref_double(CL, "items"), images = 0; if (most < 10) most = 100;
    for (NSInteger i = 0; i < (NSInteger)clRecent.count; i++) {
        BOOL image = clRecent[i][@"file"] != nil; if (image) images++;
        if (i >= most || (image && images > 40)) { clDrop(clRecent[i]); [clRecent removeObjectAtIndex:i--]; }
    }
}
static void clAdd(NSMutableDictionary *e) {
    NSString *key = e[@"file"] ? @"hash" : @"text";
    for (NSDictionary *k in clKept) if ([k[key] isEqual:e[key]]) { clDrop(e); return; }
    for (NSDictionary *k in [clRecent copy]) if ([k[key] isEqual:e[key]]) { clDrop(k); [clRecent removeObject:k]; }
    e[@"date"] = [NSDate date]; [clRecent insertObject:e atIndex:0]; clTrim(); clSave();
}

// ---- the pasteboard ----
static NSInteger clSeen = -1;
static NSString *clHash(NSString *path, unsigned long long *size) {
    NSData *d = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:nil]; *size = d.length; if (!d.length) return nil;
    unsigned char h[CC_SHA256_DIGEST_LENGTH]; CC_SHA256(d.bytes, (CC_LONG)d.length, h); NSMutableString *s = [NSMutableString string]; for (int i = 0; i < 16; i++) [s appendFormat:@"%02x", h[i]]; return s;
}
// What was copied may only be promised: SpringBoard then waits for the app that copied it, for as long as that takes (30 s
// and more, 31 Dec 2026: the keyboard stood still and SpringBoard was restarted). So nothing of it is read on the main
// thread: an operation queue in SpringBoard does it, and its result is looked for from time to time.
@interface NSObject (ClipLogOperation)
- (id)initWithTarget:(id)target selector:(SEL)selector object:(id)object; - (void)addOperation:(id)operation; - (id)result; - (BOOL)isFinished; - (void)setMaxConcurrentOperationCount:(NSInteger)count;
@end
static void clArrived(void);
static void clWait(id op, NSInteger change, int left, void (^take)(id)) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        @try {
            if (change != clSeen) return;                                   // something else was copied since
            if (![op isFinished]) { if (left > 0) clWait(op, change, left - 1, take); else NSLog(@"[ClipLog] the app that copied did not hand it over"); return; }
            take([op result]); clArrived();
        } @catch (NSException *e) { NSLog(@"[ClipLog] pasteboard: %@", e); }
    });
}
static CFAbsoluteTime clAsked;                 // when something was last read: see the hook below
static void clFetch(id target, SEL sel, id arg, void (^take)(id)) {
    static id queue; if (!queue) { queue = [objc_getClass("NSOperationQueue") new]; [queue setMaxConcurrentOperationCount:3]; }
    id op = [[objc_getClass("NSInvocationOperation") alloc] initWithTarget:target selector:sel object:arg]; if (!op) return;
    clAsked = CFAbsoluteTimeGetCurrent(); [queue addOperation:op]; clWait(op, clSeen, 80, take);
}
static void clTakeText(UIPasteboard *pb) { clFetch(pb, @selector(string), nil, ^(id s) { if ([s length] && [s length] < 100000) clAdd([@{ @"text": [s copy] } mutableCopy]); }); }
static BOOL clTakeImage(UIPasteboard *pb, NSArray *types) {
    NSArray *known = @[ @[@"com.compuserve.gif", @"gif"], @[@"public.png", @"png"], @[@"public.jpeg", @"jpg"], @[@"public.heic", @"heic"], @[@"org.webmproject.webp", @"webp"], @[@"public.tiff", @"tiff"] ];
    for (NSArray *k in known) {
        if (![types containsObject:k[0]]) continue;
        clFetch(pb, @selector(dataForPasteboardType:), k[0], ^(id data) {
            NSString *file = [NSString stringWithFormat:@"%.0f.%@", [[NSDate date] timeIntervalSince1970] * 1000, k[1]], *path = [clFolder() stringByAppendingPathComponent:file];
            if (![data length] || ![data writeToFile:path atomically:YES]) { NSLog(@"[ClipLog] no image data"); return; }       // (written by SpringBoard: the bytes do not come through here)
            unsigned long long size = 0; NSString *hash = clHash(path, &size);
            if (!hash || size > 30000000) { unlink(path.fileSystemRepresentation); NSLog(@"[ClipLog] image left out (%llu bytes)", size); return; }
            clAdd([@{ @"file": file, @"type": k[0], @"hash": hash, @"size": @(size) } mutableCopy]); NSLog(@"[ClipLog] image, %llu KB", size / 1024);
        });
        return YES;
    }
    return NO;
}
static void clLook(void) {
    @try {
        UIPasteboard *pb = [UIPasteboard generalPasteboard]; NSInteger n = pb.changeCount; if (n == clSeen) return; clSeen = n;
        NSArray *types = pb.pasteboardTypes; if (!types.count) return;
        for (NSString *t in types) if ([t hasSuffix:@"ConcealedType"] || [t hasSuffix:@"TransientType"]) return;           // a password manager asks not to keep it
        if (rl_pref_bool(CL, "images") && clTakeImage(pb, types)) return;
        clTakeText(pb);
    } @catch (NSException *e) { NSLog(@"[ClipLog] pasteboard: %@", e); }
}

// The word of a change can come before SpringBoard's pasteboard knows of it (the count is still the old one).
static void clLookAgain(NSInteger seen, int turn) {
    static const double after[3] = { 0.3, 0.7, 2 }; if (turn >= 3) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(after[turn] * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ if (clSeen != seen) return; clLook(); if (clSeen == seen) clLookAgain(seen, turn + 1); });
}

// ---- the panel ----
@interface CLPanel : UIView <UITableViewDataSource, UITableViewDelegate, UIGestureRecognizerDelegate>
@property (nonatomic, strong) UITableView *table;
@end
static UIWindow *clWindow, *clStrip; static CLPanel *clPanel; static BOOL clOpen;
static NSCache *clThumbs;
static void clArrived(void) { if (clOpen) [clPanel.table reloadData]; }

static UIWindowScene *clScene(void) {       // SpringBoard's scene on the display in use (the iPhone Duo has two)
    @try { id m = [(id)[UIApplication sharedApplication] windowSceneManager]; id s = [m activeDisplayWindowScene]; if (s) return s; } @catch (NSException *e) {}
    UIWindowScene *any = nil;
    for (UIView *v in rl_find_views("SBRootFolderView")) { UIWindowScene *s = v.window.windowScene; if (!s) continue; if (!any) any = s; if (s.activationState == UISceneActivationStateForegroundActive) return s; }
    return any;
}
static long clOrientation(void) { long o = 1; @try { o = [(id)[UIApplication sharedApplication] activeInterfaceOrientation]; } @catch (NSException *e) {} return o >= 1 && o <= 4 ? o : 1; }
static CGFloat clAngle(long o) { return o == 2 ? M_PI : o == 3 ? M_PI_2 : o == 4 ? -M_PI_2 : 0; }
// A window made here does not turn with the interface: its frame is always that of the upright display. A rectangle of
// the interface (whose size is `screen`) as such a frame:
static CGRect clFixed(CGRect r, CGSize screen, long o) {
    CGFloat dx = CGRectGetMidX(r) - screen.width / 2, dy = CGRectGetMidY(r) - screen.height / 2, w = r.size.width, h = r.size.height, W = screen.width, H = screen.height, x = dx, y = dy, t;
    if (o == 2) { x = -dx; y = -dy; } else if (o == 3) { x = -dy; y = dx; } else if (o == 4) { x = dy; y = -dx; }
    if (o >= 3) { t = w; w = h; h = t; t = W; W = H; H = t; }
    return CGRectMake(W / 2 + x - w / 2, H / 2 + y - h / 2, w, h);
}
static CGSize clScreen; static long clTurned; static unsigned clTurn;
static CGRect clPlace(BOOL shown) {
    CGFloat W = MIN(clScreen.width, 480), H = round(clScreen.height * 0.55);
    return clFixed(CGRectMake((clScreen.width - W) / 2, clScreen.height - (shown ? H : 0), W, H), clScreen, clTurned);
}
static void clLayPanel(void) {              // the panel in its window, turned as the interface is
    CGFloat W = MIN(clScreen.width, 480), H = round(clScreen.height * 0.55); BOOL side = clTurned >= 3;
    clPanel.transform = CGAffineTransformIdentity; clPanel.bounds = CGRectMake(0, 0, W, H); clPanel.center = side ? CGPointMake(H / 2, W / 2) : CGPointMake(W / 2, H / 2);
    clPanel.transform = CGAffineTransformMakeRotation(clAngle(clTurned));
}
static void clClose(void) {
    if (!clOpen) return; clOpen = NO; UIWindow *w = clWindow; CGRect f = clPlace(NO);
    [UIView animateWithDuration:0.25 animations:^{ w.frame = f; } completion:^(BOOL done) { if (!clOpen) w.hidden = YES; }];
}
// While the panel is open: the phone may be turned, or folded and opened.
static void clWatch(unsigned turn) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (!clOpen || turn != clTurn) return;
        @try {
            UIWindowScene *s = clScene(); CGSize now = s.screen.bounds.size; long o = clOrientation();
            if (![s isEqual:clWindow.windowScene]) { clOpen = NO; clWindow.hidden = YES; return; }           // the other display is in use now
            if (o != clTurned || !CGSizeEqualToSize(now, clScreen)) { clScreen = now; clTurned = o; clWindow.frame = clPlace(YES); clLayPanel(); }
        } @catch (NSException *e) { NSLog(@"[ClipLog] turn: %@", e); }
        clWatch(turn);
    });
}
static void clShow(void) {
    if (clOpen) { clClose(); return; }
    clLook(); UIWindowScene *scene = clScene(); if (!scene) return; clScreen = scene.screen.bounds.size; clTurned = clOrientation(); CGRect to = clPlace(YES), from = clPlace(NO);
    if (!clWindow) {
        clWindow = [[UIWindow alloc] initWithWindowScene:scene]; clWindow.windowLevel = 1101; clWindow.tag = CL_TAG; clWindow.backgroundColor = [UIColor clearColor]; clWindow.clipsToBounds = YES; clWindow.layer.cornerRadius = 22;
        clWindow.frame = from; clPanel = [[CLPanel alloc] initWithFrame:CGRectMake(0, 0, MIN(clScreen.width, 480), round(clScreen.height * 0.55))]; [clWindow addSubview:clPanel];
        rl_when_app_gone(clWindow, @selector(setHidden:), YES);
    }
    if (clWindow.windowScene != scene) clWindow.windowScene = scene;
    clWindow.frame = from; clLayPanel(); [clPanel.table reloadData]; clWindow.hidden = NO; clOpen = YES; clWatch(++clTurn);
    UIWindow *w = clWindow; [UIView animateWithDuration:0.35 delay:0 usingSpringWithDamping:0.88 initialSpringVelocity:0 options:0 animations:^{ w.frame = to; } completion:nil];
    NSLog(@"[ClipLog] panel: screen %.0fx%.0f, orientation %ld, window %.0f,%.0f %.0fx%.0f", clScreen.width, clScreen.height, clTurned, to.origin.x, to.origin.y, to.size.width, to.size.height);
}
// Command-V from SpringBoard into the field that still has the keyboard.
static void clKey(int usage, int down) {
    static uint64_t client; if (!client) client = rl_c("IOHIDEventSystemClientCreate", 1, 0ull); if (!client) return;       // (kept: one that is let go takes its events along)
    uint64_t e = rl_c("IOHIDEventCreateKeyboardEvent", 6, 0ull, rl_c("mach_absolute_time", 0), 7ull, (uint64_t)usage, (uint64_t)down, 0ull); if (!e) { NSLog(@"[ClipLog] no key event"); return; }
    rl_c("IOHIDEventSetSenderID", 2, e, 0x8000000817319375ull); rl_c("IOHIDEventSystemClientDispatchEvent", 2, client, e); rl_c("CFRelease", 1, e);
}
static CFAbsoluteTime clPasted;
static void clPaste(void) {
    clPasted = CFAbsoluteTimeGetCurrent();
    static const int keys[4][2] = { { 0xE3, 1 }, { 0x19, 1 }, { 0x19, 0 }, { 0xE3, 0 } };
    for (int i = 0; i < 4; i++) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, i * 40 * (int64_t)NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ clKey(keys[i][0], keys[i][1]); });
}
static NSDictionary *clEntry(NSIndexPath *ip) { NSArray *a = ip.section ? clRecent : clKept; return ip.row < (NSInteger)a.count ? a[ip.row] : nil; }
static void clPick(NSDictionary *e) {
    UIPasteboard *pb = [UIPasteboard generalPasteboard];
    if (e[@"file"]) {
        id url = [NSURL fileURLWithPath:clPath(e)], provider = [[NSItemProvider alloc] initWithContentsOfURL:url]; id data = nil;
        data = [NSData dataWithContentsOfFile:clPath(e)];
        if ([data length] && [data length] <= 0x40000) [pb setData:data forPasteboardType:e[@"type"]];
        else if (![e[@"type"] isEqual:@"com.compuserve.gif"]) { UIImage *image = [UIImage imageWithContentsOfFile:clPath(e)]; if (image) pb.image = image; }     // (a provider would add the file's address, and some apps paste that)
        else if (provider) pb.itemProviders = @[provider];
    } else pb.string = e[@"text"];
    clSeen = pb.changeCount; NSLog(@"[ClipLog] %@ is on the pasteboard", e[@"file"] ? @"image" : @"text");
}

static NSMutableArray<UISwipeGestureRecognizer *> *clSwipes;      // four per display (up, down, left, right): the iPhone Duo has two

@implementation CLPanel
- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    CGFloat W = frame.size.width, H = frame.size.height;
    UIVisualEffectView *back = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterial]]; back.frame = CGRectMake(0, 0, W, H); back.autoresizingMask = 18; [self addSubview:back];
    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, W, 54)]; header.autoresizingMask = 2; [self addSubview:header];
    UIView *grip = [[UIView alloc] initWithFrame:CGRectMake(W / 2 - 20, 7, 40, 5)]; grip.backgroundColor = [UIColor tertiaryLabelColor]; grip.layer.cornerRadius = 2.5; grip.autoresizingMask = 5; [header addSubview:grip];
    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(18, 18, 200, 28)]; title.text = @"ClipLog"; title.font = [UIFont boldSystemFontOfSize:20]; [header addSubview:title];
    UIButton *close = [UIButton buttonWithType:UIButtonTypeClose]; close.frame = CGRectMake(W - 46, 16, 30, 30); close.autoresizingMask = 1; [close addTarget:self action:@selector(cl_close:) forControlEvents:UIControlEventTouchUpInside]; [header addSubview:close];
    UISwipeGestureRecognizer *down = [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(cl_close:)]; down.direction = UISwipeGestureRecognizerDirectionDown; [header addGestureRecognizer:down];
    self.table = [[UITableView alloc] initWithFrame:CGRectMake(0, 54, W, H - 54) style:UITableViewStylePlain];
    self.table.autoresizingMask = 18; self.table.backgroundColor = [UIColor clearColor]; self.table.rowHeight = 64; self.table.layoutMargins = UIEdgeInsetsMake(0, 18, 0, 18); self.table.dataSource = self; self.table.delegate = self; [self addSubview:self.table];
    return self;
}
- (void)cl_close:(id)sender { clClose(); }
// A long swipe anywhere asks here first: only one that began on the keyboard and goes up, as the interface is turned, is
// taken. The keyboard then loses that touch (it would write a word otherwise); every other touch is left alone.
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)g {
    @try {
        NSUInteger i = [clSwipes indexOfObjectIdenticalTo:(UISwipeGestureRecognizer *)g]; if (i == NSNotFound) return YES;
        // The window of the system gestures does not turn with the interface: "up" is one of its four sides.
        static const int up[5] = { 0, 0, 1, 3, 2 }; long o = clOrientation(); if (clOpen || (int)(i % 4) != up[o]) return NO;
        NSArray *screens = [UIScreen screens]; UIScreen *screen = i / 4 < screens.count ? screens[i / 4] : [UIScreen mainScreen];
        UIView *v = g.view; CGPoint p = [v convertPoint:[g locationInView:v] toCoordinateSpace:screen.fixedCoordinateSpace];
        id keyboard = [[[UIApplication sharedApplication] systemUIScenesCoordinator] inputUISceneController];
        BOOL on = [keyboard pointInScreenFixedCoordinateSpace:p isInsideKeyboardContentOnDisplay:[screen displayIdentity]];
        if (on) NSLog(@"[ClipLog] swipe up on the keyboard from %.0f,%.0f, orientation %ld", p.x, p.y, o); return on;
    } @catch (NSException *e) { NSLog(@"[ClipLog] keyboard swipe: %@", e); return NO; }
}
- (void)cl_keyboard:(UISwipeGestureRecognizer *)g { @try { if (!clOpen) clShow(); } @catch (NSException *e) { NSLog(@"[ClipLog] keyboard swipe: %@", e); } }
- (void)cl_swiped:(id)sender { @try { clShow(); } @catch (NSException *e) { NSLog(@"[ClipLog] panel: %@", e); } }
- (NSInteger)numberOfSectionsInTableView:(UITableView *)t { return 2; }
- (NSInteger)tableView:(UITableView *)t numberOfRowsInSection:(NSInteger)s { return s ? clRecent.count : clKept.count; }
- (NSString *)tableView:(UITableView *)t titleForHeaderInSection:(NSInteger)s { return s ? (clRecent.count ? @"Recent" : @"Nothing copied yet") : clKept.count ? @"★ Favourites" : nil; }
- (UITableViewCell *)tableView:(UITableView *)t cellForRowAtIndexPath:(NSIndexPath *)ip {
    NSDictionary *e = clEntry(ip); NSString *kind = e[@"file"] ? @"image" : @"text";
    UITableViewCell *c = [t dequeueReusableCellWithIdentifier:kind] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:kind];
    c.backgroundColor = [UIColor clearColor]; UILabel *line = c.textLabel, *sub = c.detailTextLabel; line.numberOfLines = 2; line.font = [UIFont systemFontOfSize:15]; sub.textColor = [UIColor secondaryLabelColor];
    NSString *when = [NSDateFormatter localizedStringFromDate:e[@"date"] ?: [NSDate date] dateStyle:NSDateFormatterShortStyle timeStyle:NSDateFormatterShortStyle];
    @try { if (e[@"file"]) {
        id thumb = [clThumbs objectForKey:e[@"file"]];
        if (!thumb) { UIImage *full = [UIImage imageWithContentsOfFile:clPath(e)]; CGSize s = full.size; CGFloat k = s.width > 0 && s.height > 0 ? MIN(1, 52 / MAX(s.width, s.height)) : 1; thumb = full ? [full imageByPreparingThumbnailOfSize:CGSizeMake(s.width * k, s.height * k)] ?: full : nil; if (thumb) [clThumbs setObject:thumb forKey:e[@"file"]]; }
        c.imageView.image = thumb; line.text = @"Image"; sub.text = [NSString stringWithFormat:@"%@, %@", [NSByteCountFormatter stringFromByteCount:[e[@"size"] longLongValue] countStyle:NSByteCountFormatterCountStyleFile], when];
    } else { NSString *s = e[@"text"]; line.text = s.length > 300 ? [s substringToIndex:300] : s; sub.text = when; }
    } @catch (NSException *x) { NSLog(@"[ClipLog] row: %@", x); }
    return c;
}
- (void)tableView:(UITableView *)t didSelectRowAtIndexPath:(NSIndexPath *)ip {
    NSDictionary *e = clEntry(ip); if (!e) return;
    @try { [t deselectRowAtIndexPath:ip animated:YES]; clPick(e); clClose(); if (rl_pref_bool(CL, "paste")) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ clPaste(); }); } @catch (NSException *x) { NSLog(@"[ClipLog] pick: %@", x); }
}
- (UISwipeActionsConfiguration *)tableView:(UITableView *)t trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)ip {
    NSDictionary *e = clEntry(ip); if (!e) return nil; BOOL kept = !ip.section;
    UIContextualAction *del = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive title:@"Delete" handler:^(UIContextualAction *a, UIView *v, void (^done)(BOOL)) { clDrop(e); [kept ? clKept : clRecent removeObject:e]; clSave(); [t reloadData]; done(YES); }];
    UIContextualAction *star = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleNormal title:kept ? @"☆" : @"★" handler:^(UIContextualAction *a, UIView *v, void (^done)(BOOL)) { [kept ? clKept : clRecent removeObject:e]; [kept ? clRecent : clKept insertObject:e atIndex:0]; clSave(); [t reloadData]; done(YES); }];
    return [UISwipeActionsConfiguration configurationWithActions:@[del, star]];
}
@end

// ---- what opens it ----
static void clPlaceSwipe(void) {
    @try {
        BOOL want = rl_pref_choice(CL, "open") == 0; if (!want) { for (UISwipeGestureRecognizer *g in clSwipes) g.enabled = NO; return; }
        if (!clPanel) { clShow(); clOpen = NO; clWindow.hidden = YES; }                                  // (makes the panel: it is the gesture's target)
        if (!clPanel) { NSLog(@"[ClipLog] no panel yet"); return; }
        if (!clSwipes) {
            clSwipes = [NSMutableArray array]; id manager = [objc_getClass("_UISystemGestureManager") sharedInstance];
            for (UIScreen *screen in [UIScreen screens]) for (int k = 0; k < 4; k++) {      // (one with several directions never fires)
                UISwipeGestureRecognizer *g = [[UISwipeGestureRecognizer alloc] initWithTarget:clPanel action:@selector(cl_keyboard:)]; g.direction = k == 0 ? UISwipeGestureRecognizerDirectionUp : k == 1 ? UISwipeGestureRecognizerDirectionDown : k == 2 ? UISwipeGestureRecognizerDirectionLeft : UISwipeGestureRecognizerDirectionRight;
                g.delegate = clPanel; g.delaysTouchesEnded = NO;
                [g setValue:@110.0 forKey:@"minimumPrimaryMovement"]; [g setValue:@90.0 forKey:@"maximumSecondaryMovement"]; [g setValue:@0.8 forKey:@"maximumDuration"];     // long: typing does not do it
                [manager addGestureRecognizer:g toDisplayWithIdentity:[screen displayIdentity]]; rl_when_app_gone(g, @selector(setEnabled:), NO); [clSwipes addObject:g];
            }
        }
        for (UISwipeGestureRecognizer *g in clSwipes) g.enabled = YES;
        NSLog(@"[ClipLog] swipe up on the keyboard is on (%lu displays)", (unsigned long)clSwipes.count / 4);
    } @catch (NSException *e) { NSLog(@"[ClipLog] keyboard swipe: %@", e); }
}
static void clPlaceStrip(void) {
    @try {
        int side = rl_pref_choice(CL, "open") - 1; UIWindowScene *scene = side == 0 || side == 1 ? clScene() : nil;      // keyboard, right, left, off
        if (!scene) { clStrip.hidden = YES; return; }
        if (!clPanel) { clShow(); clOpen = NO; clWindow.hidden = YES; }                                  // (makes the panel: it is the gesture's target)
        CGRect s = scene.screen.bounds; CGFloat w = 14;
        if (!clStrip) {
            clStrip = [[UIWindow alloc] initWithWindowScene:scene]; clStrip.windowLevel = 1100; clStrip.tag = CL_TAG; clStrip.backgroundColor = [UIColor clearColor];
            UISwipeGestureRecognizer *up = [[UISwipeGestureRecognizer alloc] initWithTarget:clPanel action:@selector(cl_swiped:)]; up.direction = UISwipeGestureRecognizerDirectionUp; [clStrip addGestureRecognizer:up];
            rl_when_app_gone(clStrip, @selector(setHidden:), YES);
        }
        clStrip.frame = clFixed(CGRectMake(side ? 0 : s.size.width - w, round(s.size.height * 0.55), w, round(s.size.height * 0.35)), s.size, clOrientation()); clStrip.hidden = NO;
    } @catch (NSException *e) { NSLog(@"[ClipLog] strip: %@", e); }
}

// iOS's question comes from the process "pasted" as an alert of SpringBoard. With the setting "allow" it is answered here and not
// shown - only the one for a read of ours, or of the app that an entry of the list is pasted into (clPaste): one answer each,
// within 5 seconds. What other apps ask is always shown.
@interface NSObject (ClipLogQuestion) - (void)_sendResponseAndCleanUp:(int)response; @end
%hook SBAlertItemsController
- (void)activateAlertItem:(id)item {
    int how = rl_pref_choice(CL, "allow"); BOOL ours = NO, chosen = how == 1 && CFAbsoluteTimeGetCurrent() - clPasted < 5;
    @try { ours = how > 0 && (chosen || CFAbsoluteTimeGetCurrent() - clAsked < 5) && [item isKindOfClass:objc_getClass("SBUserNotificationAlert")] && [[item valueForKey:@"alertSource"] isEqual:@"pasted"]; } @catch (NSException *e) { NSLog(@"[ClipLog] question: %@", e); }
    if (!ours) { %orig; return; } if (chosen) clPasted = 0; else clAsked = 0;
    dispatch_async(dispatch_get_main_queue(), ^{ @try { [item _sendResponseAndCleanUp:how == 1 ? 1 : 0]; NSLog(@"[ClipLog] the paste was %@", how == 1 ? @"allowed" : @"not allowed"); } @catch (NSException *e) { NSLog(@"[ClipLog] question: %@", e); } });
}
%end

%ctor {
    clLoad(); clThumbs = [NSCache new]; clThumbs.countLimit = 60;
    static int t1, t2;
    notify_register_dispatch("com.apple.pasteboard.notify.changed", &t1, dispatch_get_main_queue(), ^(int t) { if (rl_pref_bool(CL, "late")) return; clLook(); clLookAgain(clSeen, 0); });       // told of a change: nothing asks all the time
    notify_register_dispatch("com.34306.cliplog.toggle", &t2, dispatch_get_main_queue(), ^(int t) { @try { clShow(); } @catch (NSException *e) { NSLog(@"[ClipLog] panel: %@", e); } });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ @try { clSeen = [UIPasteboard generalPasteboard].changeCount; } @catch (NSException *e) {} clPlaceSwipe(); clPlaceStrip(); });
    rl_pref_changed(CL, ^{ clPlaceSwipe(); clPlaceStrip(); });
}
