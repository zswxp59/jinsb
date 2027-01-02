#import <UIKit/UIKit.h>
#import "substrate.h"
#define PREFS @"/var/mobile/Library/Preferences/com.test.plist"
#define kBig 4

@interface TestView : UIView
@property (nonatomic, copy) NSString *text;
@property (nonatomic) NSInteger level;
@property (nonatomic, getter=isLit) BOOL lit;
@property (nonatomic, strong) NSNumber *mark;
- (double)scaled:(double)v by:(int)n; - (CGRect)frameFor:(CGRect)r; - (NSString *)title; - (void)take:(NSDictionary *)d; - (void)work:(void (^)(void))done; - (int)shifted:(unsigned)x; - (void)fire;
+ (NSString *)kindName;
- (NSString *)added:(int)n rect:(CGRect)r;
- (void)tapped:(id)sender;
@end

@interface Helper : NSObject { int _hits; }
@property (nonatomic, strong) NSMutableArray<NSString *> *lines;
@property (nonatomic) CGFloat ratio;
+ (instancetype)shared;
- (void)add:(NSString *)line;
- (NSString *)report;
- (void)note:(NSNotification *)n;
@end
@implementation Helper
+ (instancetype)shared { static Helper *h; static dispatch_once_t once; dispatch_once(&once, ^{ h = [[self alloc] init]; }); return h; }
- (instancetype)init { if ((self = [super init])) { _lines = [NSMutableArray array]; self.ratio = 0.5; } return self; }
- (void)add:(NSString *)line { _hits++; [self.lines addObject:line]; }
- (NSString *)report { return [NSString stringWithFormat:@"%d/%lu %.1f %@", _hits, (unsigned long)self.lines.count, self.ratio, [self.lines componentsJoinedByString:@"+"]]; }
- (void)note:(NSNotification *)n { [self add:n.name]; }
@end

static NSMutableDictionary *results; static BOOL enabled; static CGFloat factor = 1; static NSString *label; static int order[] = {3, 1, 2};
typedef NS_ENUM(NSInteger, Mode) { ModeA, ModeB = 5, ModeC };
static void put(NSString *k, id v) { if (!results) results = [NSMutableDictionary dictionary]; results[k] = v ?: @"nil"; }
static void load(void) {
  NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:PREFS];
  enabled = d[@"enabled"] ? [d[@"enabled"] boolValue] : NO; factor = d[@"factor"] ? [d[@"factor"] floatValue] : 9; label = d[@"label"] ?: @"none";
  NSUserDefaults *u = [[NSUserDefaults alloc] initWithSuiteName:@"com.test"]; [u registerDefaults:@{ @"missing": @7 }];
  put(@"prefs", [NSString stringWithFormat:@"%d %.2f %@ %ld %d", enabled, factor, label, (long)[u integerForKey:@"missing"], [u boolForKey:@"enabled"]]);
}
static void changed(CFNotificationCenterRef c, void *o, CFStringRef n, const void *ob, CFDictionaryRef i) { load(); }
static BOOL split(int v, int *high, CGPoint *p) { *high = v / 10; p->x = v % 10; return v > 0 && high; }

static void language(void) {
  int a = 7, b = 2; put(@"div", @(a / b)); put(@"mod", @(-a % b)); put(@"fdiv", @(a / 2.0)); put(@"trunc", @((int)-2.7)); put(@"u32", @((unsigned)-1)); put(@"u8", @((uint8_t)300));
  put(@"bits", [NSString stringWithFormat:@"%llx %x %d", 0xF0F0F0F0F0ULL & 0xFF00FF00FFULL, 1u << 31, (UIViewAnimationOptionCurveEaseOut | UIViewAutoresizingFlexibleWidth) == 131074]);
  int sum = 0; for (int i = 0; i < 3; i++) sum += order[i] * (i + 1); put(@"array", @(sum));
  int high = 0; CGPoint p = CGPointZero; BOOL ok = split(42, &high, &p); put(@"out", [NSString stringWithFormat:@"%d %.0f %d", high, p.x, ok]);
  CGRect r = CGRectMake(1, 2, 30, 40), q = r; q.size.width += 5; q.origin = CGPointMake(9, 8); CGRect in = CGRectInset(r, 2, 3); put(@"rect", [NSString stringWithFormat:@"%@ %@ %@ %d", NSStringFromCGRect(r), NSStringFromCGRect(q), NSStringFromCGRect(in), CGRectContainsPoint(r, CGPointMake(5, 5))]);
  int x = 1; int (^early)(void) = ^{ return x; }; x = 2; __block int y = 1; void (^later)(void) = ^{ y = x + 10; }; later(); put(@"capture", [NSString stringWithFormat:@"%d %d %d", early(), x, y]);
  NSMutableArray *blocks = [NSMutableArray array]; for (int i = 0; i < 3; i++) [blocks addObject:^{ put([NSString stringWithFormat:@"b%d", i], @(i)); }]; for (void (^f)(void) in blocks) f();
  NSString *s = @"Hello World"; put(@"string", [NSString stringWithFormat:@"%@|%@|%lu|%@|%d", [s uppercaseString], [s substringWithRange:NSMakeRange(6, 5)], (unsigned long)[s rangeOfString:@"World"].location, [s stringByReplacingOccurrencesOfString:@"l" withString:@"L"], [s rangeOfString:@"zz"].location == NSNotFound]);
  put(@"nil", [NSString stringWithFormat:@"%d %@", (int)[(NSString *)nil length], (NSString *)nil]); NSNumber *zero = @0; put(@"zero", zero ? @"object" : @"nothing"); NSString *empty = @""; put(@"empty", !empty ? @"nothing" : @"object"); put(@"elvis", ([@"" length] ?: 5) ? @"y" : @"n");
  Mode m = ModeC; switch (m) { case ModeA: put(@"switch", @"a"); break; case ModeB: case ModeC: put(@"switch", @"bc"); default: put(@"fall", @YES); }
  put(@"minmax", [NSString stringWithFormat:@"%d %.1f %d", MAX(a, b), MIN(1.5, factor + 1), (int)fabs(-3.0)]);
  @try { [@[] objectAtIndex:3]; } @catch (NSException *e) { put(@"catch", @"caught"); } @finally { put(@"finally", @1); }
  __block int found = -1; [@[@"a", @"b", @"c"] enumerateObjectsUsingBlock:^(NSString *o, NSUInteger i, BOOL *stop) { if ([o isEqualToString:@"b"]) { found = (int)i; *stop = YES; } }]; put(@"enum", @(found));
  NSArray *sorted = [@[@3, @1, @2] sortedArrayUsingComparator:^NSComparisonResult(NSNumber *l, NSNumber *r) { return [l compare:r]; }]; put(@"sort", [sorted componentsJoinedByString:@","]); put(@"font", [UIFont systemFontOfSize:12 weight:UIFontWeightBold].fontName);
  put(@"kinds", [NSString stringWithFormat:@"%d%d%d%d", [@"x" isKindOfClass:[NSString class]], [@1 isKindOfClass:NSClassFromString(@"NSNumber")], [@[] isKindOfClass:[NSDictionary class]], [[Helper shared] isKindOfClass:[Helper class]]]);
  UIColor *c = [UIColor colorWithRed:1 green:0 blue:0 alpha:.5]; put(@"color", c == [UIColor colorWithRed:1 green:0 blue:0 alpha:.5] || [c isEqual:[UIColor redColor]] ? @"same" : @"other"); put(@"sizeof", @(sizeof(CGRect) + sizeof(int)));
  while (YES) { if (++a > 9) break; else continue; } do a--; while (a > 5); put(@"loops", @(a)); put(@"ternary", enabled && factor > 1 ? @"on" : @"off");
}

@interface UIView (Cat)
- (NSInteger)l2j_depth;
@end
@implementation UIView (Cat)
- (NSInteger)l2j_depth { NSInteger n = 0; UIView *v = self; while ((v = v.superview)) n++; return n; }
@end

%hook TestView
%property (nonatomic, strong) NSNumber *mark;
- (double)scaled:(double)v by:(int)n { double r = %orig; return enabled ? r + %orig(v * 2, n + 1) * factor : r; }
- (CGRect)frameFor:(CGRect)r { r.size.width *= 2; r.origin.y = kBig; return %orig; }
- (NSString *)title { return [%orig stringByAppendingFormat:@"-%@", label]; }
- (void)take:(NSDictionary *)d { NSMutableDictionary *m = [d mutableCopy]; m[@"more"] = @1; [m removeObjectForKey:@"gone"]; %orig(m); }
- (void)setLit:(BOOL)lit { %orig(!lit); }
- (int)shifted:(unsigned)x { return %orig + (self.isLit ? 100 : 200); }
- (void)fire {
  %orig; self.mark = @([self.mark intValue] + 1); NSString *secret = MSHookIvar<NSString *>(self, "_secret"); MSHookIvar<double>(self, "_amount") += 1.5; put(@"ivar", [NSString stringWithFormat:@"%@ %.1f", secret, MSHookIvar<double>(self, "_amount")]);
  CGRect f = self.frame; f.origin.x += 10; self.frame = f; self.alpha -= 0.25; self.hidden = !self.hidden; self.level++; self.layer.cornerRadius = 7;
  for (UIView *v in self.subviews) if ([v isKindOfClass:[UILabel class]]) ((UILabel *)v).text = @"found"; else v.tag = 9;
  put(@"new", [self added:3 rect:CGRectMake(0, 0, 4, 5)]); put(@"depth", @([self l2j_depth])); [self work:^{ put(@"worked", @YES); }];
  UITapGestureRecognizer *t = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tapped:)]; [self addGestureRecognizer:t];
  [UIView animateWithDuration:0.2 animations:^{ self.backgroundColor = [UIColor redColor]; } completion:^(BOOL done) { put(@"animated", @(done)); }];
  __weak typeof(self) weak = self; dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ __strong typeof(weak) me = weak; me.tag = 77; });
}
%new
- (NSString *)added:(int)n rect:(CGRect)r { return [NSString stringWithFormat:@"%d %.0f %@", n, r.size.height, NSStringFromClass([self class])]; }
%new(v@:@)
- (void)tapped:(id)sender { put(@"tapped", NSStringFromSelector(_cmd)); }
+ (NSString *)kindName { return [@"my " stringByAppendingString:%orig]; }
- (NSString *)description { NSMutableDictionary *d = [results mutableCopy]; d[@"helper"] = [[Helper shared] report]; NSData *j = [NSJSONSerialization dataWithJSONObject:d options:0 error:nil]; return [[NSString alloc] initWithData:j encoding:NSUTF8StringEncoding]; }
%end

%group Late
%hook UILabel
- (void)setText:(NSString *)t { %orig([t hasPrefix:@"x"] ? @"changed" : t); }
%end
%end
%group Other
%hook Placeholder
- (NSInteger)tag { return %orig + 1000; }
%end
%end

static int ticks;
%ctor {
  load(); language(); %init; %init(Late);
  if (%c(UIStepper)) %init(Other, Placeholder = %c(UIStepper));
  CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, changed, CFSTR("com.test/prefs"), NULL, CFNotificationSuspensionBehaviorCoalesce);
  Helper *h = [Helper shared]; [h add:@"one"]; h.ratio *= 3; [[NSNotificationCenter defaultCenter] addObserver:h selector:@selector(note:) name:@"Ping" object:nil];
  [[NSNotificationCenter defaultCenter] addObserverForName:@"Pong" object:nil queue:nil usingBlock:^(NSNotification *n) { put(@"pong", n.userInfo[@"k"]); }];
  [NSTimer scheduledTimerWithTimeInterval:0.1 repeats:YES block:^(NSTimer *t) { if (++ticks == 3) { [t invalidate]; put(@"ticks", @(ticks)); } }];
}
