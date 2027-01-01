//  what Shortcuts.swift uses
#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN
void prefs_keep_copy(void);                                                      // Prefs.m
NSArray<NSDictionary<NSString *, NSString *> *> *prefs_switches(void);
id _Nullable prefs_get(NSString *tweak, NSString *key);
void prefs_set(NSString *tweak, NSString *key, id _Nullable value);
NS_ASSUME_NONNULL_END
void inject_in_background(void (^ _Nonnull done)(NSString * _Nullable why));     // ViewController.m; why: nil when the tweaks run
