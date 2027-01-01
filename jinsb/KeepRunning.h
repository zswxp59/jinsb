//  KeepRunning.h - the tweaks last, and come back by themselves (Settings; KeepRunning.m says how).
#import <UIKit/UIKit.h>

extern NSString *const kKeepRunning;         // jinsb cannot be swiped away, and is started again when it ended or after a respring
extern NSString *const kKeepAfterRestart;    // the same after a restart of the iPhone
extern NSString *const kKeepApps;            // apps with running tweaks cannot be swiped away either

BOOL keep_is_on(NSString *option);
void keep_set(NSString *option, BOOL on);
BOOL keep_can_wake(void);                    // NO: Background App Refresh is off for jinsb, iOS does not start it

void keep_launched(void);                    // from didFinishLaunching: starts the tweaks when iOS or SpringBoard started this app for that
void keep_session_events(NSString *identifier, void (^done)(void));     // from the app delegate
void keep_injecting(BOOL asked);             // an injection begins; asked: by the user, not by KeepRunning.m
void keep_settled(void);                     // it is a minute old and SpringBoard still runs, or it failed
void keep_injected(void);                    // the tweaks run
void keep_app_entered(NSString *bundle, int pid);    // tweaks run in that app
void keep_stopping(void);                    // the user is about to respring from here: the tweaks stay off until the next Inject
void keep_still_here(void);                  // that respring did not happen
NSString *keep_restart(void);                // this app ends and comes back with the tweaks (other switches, say); or why that has to wait
