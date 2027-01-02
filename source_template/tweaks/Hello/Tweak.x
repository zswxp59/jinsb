// Hello - a starting point, in Logos as always. tools/make_source.py turns it into the script that the app loads.
#import <UIKit/UIKit.h>

@interface SBIconView : UIView
- (void)setIconLabelAlpha:(double)alpha;
@end

static BOOL enabled;
static double amount;

// The settings of package.json. Any suite name or plist of your own in .../Library/Preferences means them.
static void loadPrefs(void) {
	NSUserDefaults *prefs = [[NSUserDefaults alloc] initWithSuiteName:@"com.example.hello"];
	enabled = [prefs boolForKey:@"enabled"];
	amount = [prefs doubleForKey:@"amount"];
	NSLog(@"text: %@, mode: %@", [prefs stringForKey:@"text"], [prefs stringForKey:@"mode"]);
}

%hook SBIconView
- (void)setIconLabelAlpha:(double)alpha {
	%orig(enabled ? alpha * amount / 100 : alpha);
}
%end

%ctor {
	loadPrefs();
	// A change in the app's Tweaks tab arrives as the notification of the settings, whatever its name
	CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, (CFNotificationCallback)loadPrefs, CFSTR("com.example.hello/prefs"), NULL, CFNotificationSuspensionBehaviorCoalesce);
	%init;
	NSLog(@"hello from iOS %@", [UIDevice currentDevice].systemVersion);
}
