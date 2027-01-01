//  Prefs.h - preferences of the tweaks (Prefs.m) and the tab that edits them (PrefsUI.m).
#import <UIKit/UIKit.h>

#define T(s) NSLocalizedString(s, nil)        // <language>.lproj/Localizable.strings; the English text is the key

typedef NS_ENUM(NSInteger, PrefKind) { PrefSwitch, PrefSlider, PrefText, PrefChoice, PrefNote };

// rows of a tweak: @{ key, title, kind, default, min, max, step, options }; nil = the tweak has no settings
NSArray<NSDictionary *> *prefs_schema(NSString *tweak);
id   prefs_get(NSString *tweak, NSString *key);
void prefs_set(NSString *tweak, NSString *key, id value);    // nil = back to the default
void prefs_reset(NSString *tweak);
NSArray<NSDictionary *> *prefs_switches(void);              // for Shortcuts.swift: the switches of all tweaks that are on, @{ tweak, name, key, title }
void prefs_keep_copy(void);                                 // once, before anything reads a setting

// for the tweaks (declared again in RLTweak.h)
id   rl_pref(const char *tweak, const char *key);
BOOL rl_pref_bool(const char *tweak, const char *key);
double rl_pref_double(const char *tweak, const char *key);
NSString *rl_pref_string(const char *tweak, const char *key);
int  rl_pref_choice(const char *tweak, const char *key);
void rl_pref_changed(const char *tweak, void (^handler)(void));   // runs on the tweak queue after a value of that tweak changed

@interface TweaksViewController : UITableViewController      // the "Tweaks" tab
@end
@interface TweakPrefsViewController : UITableViewController   // one tweak's settings
- (instancetype)initWithTweak:(NSString *)tweak;
@end
