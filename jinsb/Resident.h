//  Resident.h - script tweaks that live in the target itself and need this app no more once they have started (Resident.m).
#import <Foundation/Foundation.h>

#define kResident @"scriptsResident"          // Settings: script tweaks stay without jinsb (on unless switched off)

BOOL rl_resident_wanted(void);
// Starts a script in the target. NO = this engine is not possible here or the script failed: Script.m's own engine takes it.
BOOL rl_resident_start(NSString *identifier, NSString *script);
// The script of a tweak that is part of this app and can live in SpringBoard (tweak_sources/<name>/stay.js); nil = it has none,
// or scripts are to run in this app.
NSString *rl_resident_builtin(NSString *name);
BOOL rl_resident_has(NSString *identifier);
BOOL rl_resident_is_active(NSString *identifier);
void rl_resident_set_active(NSString *identifier, BOOL active);
// Before Script.m's engine starts a script: what there is of it in the target ends. NO = it did not answer and may go on.
BOOL rl_resident_stop(NSString *identifier);
// An engine an earlier run of this app left in the target is taken over; tweaks that are not among `identifiers` are ended.
void rl_resident_adopt(NSArray<NSString *> *identifiers);
NSString *rl_resident_eval(NSString *code);   // a line of JavaScript in that engine (dev command "js @...")
void rl_resident_reset(void);
