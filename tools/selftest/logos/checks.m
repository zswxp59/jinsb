#import <UIKit/UIKit.h>
#import <JavaScriptCore/JavaScriptCore.h>
#include <notify.h>
@interface TestView : UIView
@property (nonatomic, copy) NSString *text; @property (nonatomic) NSInteger level; @property (nonatomic, getter=isLit) BOOL lit;
- (double)scaled:(double)v by:(int)n; - (CGRect)frameFor:(CGRect)r; - (NSString *)title; - (void)take:(NSDictionary *)d; + (NSString *)kindName; - (int)shifted:(unsigned)x; - (void)fire;
@end
static int good, bad; static TestView *v; static UILabel *l; static UIView *plain;
static void is(NSString *what, id got, id want) { if ([got isEqual:want]) good++; else { bad++; printf("BAD %s: got %s, want %s\n", what.UTF8String, [got description].UTF8String, [want description].UTF8String); } }
#define S(...) [NSString stringWithFormat:__VA_ARGS__]
void checks(UIWindow *w, JSValue *j) {
  v = [[TestView alloc] initWithFrame:CGRectMake(5, 6, 70, 80)]; l = [UILabel new]; plain = [UIView new]; [v addSubview:l]; [v addSubview:plain]; [w addSubview:v];
  is(@"scaled", @([v scaled:3 by:2]), @(6 + 18 * 2.5)); is(@"frameFor", NSStringFromCGRect([v frameFor:CGRectMake(1, 1, 10, 20)]), @"{{1, 4}, {20, 20}}"); is(@"title", [v title], @"title-hey"); [v take:@{@"a": @1, @"gone": @2, @"b": @3}]; is(@"take", v.text, @"took 3");
  v.lit = NO; is(@"lit", @(v.lit), @YES); is(@"shifted", @([v shifted:0xF0000000]), @(0x78000000 + 100)); is(@"kindName", [TestView kindName], @"my kind");
  [v fire]; [v fire]; is(@"frame", NSStringFromCGRect(v.frame), @"{{25, 6}, {70, 80}}"); is(@"alpha", @(v.alpha), @0.5); is(@"hidden", @(v.hidden), @NO); is(@"level", @(v.level), @2); is(@"radius", @(v.layer.cornerRadius), @7); is(@"label", l.text, @"found"); is(@"plain", @(plain.tag), @9); is(@"mark", [v valueForKey:@"mark"], @2);
  l.text = @"xyz"; is(@"Late", l.text, @"changed"); is(@"Other", @([UIStepper new].tag), @1000); is(@"gesture", @(v.gestureRecognizers.count), @2);
  [v performSelector:@selector(tapped:) withObject:nil]; [NSNotificationCenter.defaultCenter postNotificationName:@"Ping" object:nil]; [NSNotificationCenter.defaultCenter postNotificationName:@"Pong" object:nil userInfo:@{@"k": @"v"}];
}
void later(void) {
  is(@"after", @(v.tag), @77); is(@"colour", v.backgroundColor, UIColor.redColor); NSDictionary *r = [NSJSONSerialization JSONObjectWithData:[v.description dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
  NSDictionary *want = @{ @"prefs": @"1 2.50 hey 7 1", @"div": @3, @"mod": @-1, @"fdiv": @3.5, @"trunc": @-2, @"u32": @4294967295, @"u8": @44, @"bits": @"f000f000f0 80000000 1", @"array": @11, @"out": @"4 2 1", @"rect": @"{{1, 2}, {30, 40}} {{9, 8}, {35, 40}} {{3, 5}, {26, 34}} 1", @"capture": @"1 2 12", @"b0": @0, @"b2": @2,
    @"string": @"HELLO WORLD|World|6|HeLLo WorLd|1", @"nil": @"0 (null)", @"zero": @"object", @"empty": @"object", @"elvis": @"y", @"switch": @"bc", @"fall": @1, @"minmax": @"7 1.5 3", @"catch": @"caught", @"finally": @1, @"enum": @1, @"sort": @"1,2,3", @"font": [UIFont systemFontOfSize:12 weight:UIFontWeightBold].fontName, @"kinds": @"1101", @"color": @"other", @"sizeof": @36, @"loops": @5, @"ternary": @"on",
    @"ivar": @"hidden 5.5", @"new": @"3 5 TestView", @"depth": @1, @"worked": @1, @"animated": @1, @"tapped": @"tapped:", @"pong": @"v", @"ticks": @3, @"helper": @"2/2 1.5 one+Ping" };
  for (NSString *k in want) is(k, r[k], want[k]); printf("checks: %d good, %d bad\n", good, bad);
}
