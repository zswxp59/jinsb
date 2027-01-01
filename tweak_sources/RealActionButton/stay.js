// RealActionButton as a script that lives in SpringBoard and needs jinsb no more (jinsb/Resident.m). Tweak.x is the same tweak
// inside jinsb: it takes over where this one does not start.
const BUTTON = "SBActionHardwareButton", app = () => cls("UIApplication").sharedApplication();
let button = null, down = null, holding = false, replaying = false, counter = null, theirs = 0, presses = 0, turn = 0;
const replay = fn => { replaying = true; try { fn(); } finally { replaying = false; } };
const ACTIONS = {
  "As when held": () => { if (button) replay(() => { button.performActionsForButtonDown_(down); button.performActionsForButtonLongPress_(down); button.performActionsForButtonUp_(down); }); },
  "Flashlight": () => { const c = cls("SBUIFlashlightController").sharedInstance(); c.setLevel_(c.level() ? 0 : 4); },
  "Camera": () => app().launchApplicationWithIdentifier_suspended_("com.apple.camera", false),
  "Silent mode": () => { const r = app().ringerControl(); r.setRingerMuted_withFeedback_reason_clientType_(!r._accessibilityIsRingerMuted(), true, "RealActionButton", 0); },
  "Screenshot": () => app().takeScreenshot(),
  "Lock": () => app()._simulateLockButtonPress(),
  "ClipLog": () => post("com.34306.cliplog.toggle"),                  // (ClipLog itself runs in jinsb)
  "App": what => { if (what) app().launchApplicationWithIdentifier_suspended_(what, false); },
  "Shortcut": what => { if (what) app().openURL_options_completionHandler_(cls("NSURL").URLWithString_("shortcuts://run-shortcut?name=" + encodeURIComponent(what)), {}, null); },
};
function fire(two) { const action = pref(two ? "double" : "single"); log((two ? "two presses: " : "one press: ") + action); if (ACTIONS[action]) ACTIONS[action](String(pref(two ? "doubleTarget" : "singleTarget") || "")); }
function pressed() {
  const mine = ++turn; if (++presses >= 2) { presses = 0; fire(true); return; }
  if (pref("double") === "Nothing") { presses = 0; fire(false); return; }          // nothing to wait for
  const wait = Number(pref("timeout")); after(wait >= 0.15 && wait <= 1.5 ? wait : 0.3, () => { if (mine !== turn) return; presses = 0; fire(false); });
}
const must = (sel, fn) => { if (!hook(BUTTON, sel, (self, orig, event) => { if (replaying) orig(); else fn(self, orig, event); })) throw new Error("no " + sel); };
must("performActionsForButtonDown:", (self, orig, event) => {
  button = self; down = event; holding = false; if (counter) return;
  try { counter = self.valueForKey_("_buttonArbiter"); theirs = counter.maximumRepeatedPressCount(); counter.setMaximumRepeatedPressCount_(0); } catch (e) { counter = counter || {}; log("arbiter: " + e); }      // iOS's own counting of presses would hold every press back
});
must("performActionsForButtonUp:", (self, orig) => { if (holding) { holding = false; orig(); } else after(0, pressed); });       // (not while SpringBoard waits in this call)
must("performActionsForButtonLongPress:", (self, orig, event) => {
  holding = true; presses = 0; turn++; replay(() => { try { self.performActionsForButtonDown_(down || event); } catch (e) { log("down: " + e); } }); orig();       // what iOS missed at the start of the press
});
onSwitch(on => { presses = 0; turn++; holding = false; if (!on && counter && counter.setMaximumRepeatedPressCount_) counter.setMaximumRepeatedPressCount_(theirs); counter = null; });
