// Inject.h - bootstrap of the SpringBoard call channel (Inject.m)
#import <Foundation/Foundation.h>
#include <mach/mach.h>
#include "Pump.h"

int inject_bootstrap(void);                 // run inside kernel_run (kernel read/write alive); 0 = pumps ready, 2 = target threads armed
int inject_local(void);                     // loopback: the same channel inside this app (no kernel), for self tests
extern int g_inj_local;
uint64_t inj_sign(int op, uint64_t value, uint64_t modifier);   // 1 = pacia, 2 = pacib, 3 = pacda with SpringBoard's keys

extern Pump g_pumpA, g_pumpB;               // calls on SpringBoard's main thread / on a background queue
extern mach_port_t g_inj_excport;           // receives EXC_BAD_ACCESS of SpringBoard's main thread (EXCEPTION_DEFAULT)
extern uint64_t g_inj_excname;              // name, inside SpringBoard, of its own exception port for the main thread
extern uint64_t g_inj_main_thread_port;     // name of the main thread's port inside SpringBoard
extern uint64_t g_inj_sbpid; extern int g_inj_ready;
uint32_t inj_state_flags(uint32_t flags);   // flags of a thread state that goes back to the target

// An ordinary app as the target (AppEngine/): called before inject_bootstrap(). `executable` is the name of its process.
void inject_set_target(NSString *executable, NSString *bundle, NSString *container, int arm64e);
int inject_app_channel(void);               // after the kernel session, once the app is opened: 0 = channel and exception port stand
int inj_target_alive(void);                 // 0 = the app's process has ended
NSString *inj_target_bundle(void);          // nil = SpringBoard
extern volatile int g_inj_stopping;
void inject_reset(void);                    // tears down this engine's channels and target state for slot reuse
