//  KeepRules.h - may this app start the tweaks without being asked? (KeepRunning.m)
//
//  A tweak that brings SpringBoard or the iPhone down must not do so for ever. A crash during an injection or in the
//  minute after it ends the automatic starts at once (`unsettled`). One that comes later is caught by counting: only an
//  hour in which nothing happened, or a tap on Inject, starts the count again. Plain C, so that it runs on any computer.
#pragma once
#include <stddef.h>
enum { KEEP_STARTS = 4, KEEP_RESTARTS = 1, KEEP_QUIET = 3600 };
typedef struct { int wanted, unsettled, starts, restarts; } keep_record;      // starts, restarts of the iPhone since the last quiet hour

static inline const char *keep_refusal(const keep_record *r, int on, int on_after_restart, int same_boot) {      // NULL = go ahead
    if (!on) return "the option is off";
    if (!r->wanted) return "they were not running";
    if (r->unsettled) return "SpringBoard or this app ended during an injection or just after it";
    if (!same_boot && !on_after_restart) return "the iPhone was restarted, and the option for that is off";
    if (!same_boot && r->restarts >= KEEP_RESTARTS) return "the iPhone was restarted within an hour of the last automatic start";
    if (r->starts >= KEEP_STARTS) return "they had to be started again too often without a quiet hour in between";
    return NULL;
}
static inline void keep_count(keep_record *r, int same_boot) { r->starts++; if (!same_boot) r->restarts++; }
static inline void keep_fresh(keep_record *r) { r->starts = r->restarts = 0; }
