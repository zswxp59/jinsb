//  Script.h - tweaks written in JavaScript (Script.m). They come from sources (Sources.m): this app cannot load
//  native code it was not signed with, so a tweak that is installed at run time is a script. It works on SpringBoard
//  through the same bridge as the compiled tweaks: messages to objects, method hooks, timers, settings.
#import <Foundation/Foundation.h>

// Takes over the tweaks an earlier run of this app left in the target, and ends those that are switched off by now.
void script_adopt(void);
// Starts every installed script tweak that is switched on. Called once the bridge is ready (after the compiled
// tweaks' constructors).
void script_start_all(void);
// Starts one tweak now (after an install or when its switch goes on). NO = the bridge is not ready, or it failed.
BOOL script_start(NSString *identifier);
// A tweak that is off keeps its hooks, but they only pass the call on; its timers stop.
void script_set_active(NSString *identifier, BOOL active);
BOOL script_is_running(NSString *identifier);
BOOL script_is_loaded(NSString *identifier);          // started in this run, on or off: its code stays until jinsb is closed
// Runs a line of JavaScript in a scratch tweak named "console" (dev command "js") and returns the result as text.
NSString *script_eval(NSString *code);
// Stops all script tweaks and timers and releases their JSContexts (AppEngine slot reuse).
void script_reset(void);
