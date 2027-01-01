// NetHUD's line at the top as a script that lives in SpringBoard and needs jinsb no more (jinsb/Resident.m). Tweak.x is the
// same tweak inside jinsb, with the form beside the bell (iPhone Duo) as well; it takes over where this one does not start.
const beside = () => { const form = pref("form"); return form === "Beside the bell" || form !== "One line at the top" && device.duo; }, WHY = "the form beside the bell runs in jinsb";
if (beside()) throw new Error(WHY);
const VIEW = "STUIStatusBarStringView", number = (key, least, other) => { const n = Number(pref(key)); return n >= least ? n : other; };
const text = n => (n < 1024 ? n.toFixed(0) + " B/s" : n < 1048576 ? (n / 1024).toFixed(1) + " KB/s" : (n / 1048576).toFixed(2) + " MB/s");

// SpringBoard has more scenes than that of its interface: the line belongs into one with the role of an application.
function scene() {
  let best = null, most = -1;
  for (const s of cls("UIApplication").sharedApplication().connectedScenes().allObjects()) {
    if (!s.isKindOfClass_(cls("UIWindowScene"))) continue; const n = (s.activationState() === 0 ? 1 : 0) + (s.session().role() === "UIWindowSceneSessionRoleApplication" ? 2 : 0); if (n > most) { most = n; best = s; }
  }
  return best;
}
const screen = cls("UIScreen").mainScreen().bounds(), clear = cls("UIColor").clearColor(), first = scene(), empty = cls("UIWindow").alloc();
const window = first ? empty.initWithWindowScene_(first) : empty.initWithFrame_(screen), page = cls("UIViewController").alloc().init(), label = cls("UILabel").alloc().init();
let colour = null, last = traffic(), at = Date.now(), wide = 0, host = -1, ticks = 0, words = "", latest = null, coloured = 0;
window.setFrame_(screen); window.setWindowLevel_(100000000); window.setBackgroundColor_(clear); window.setUserInteractionEnabled_(false);
page.view().setBackgroundColor_(clear); page.view().setUserInteractionEnabled_(false); window.setRootViewController_(page);
label.setTextAlignment_(1); label.setTextColor_(cls("UIColor").whiteColor()); label.setNumberOfLines_(1); label.setAutoresizingMask_(1 | 4); page.view().addSubview_(label);

function layout(again) {                          // centred in the root view, which turns with the interface
  const room = page.view().bounds()[2]; if (!again && room === host) return; if (again) { label.sizeToFit(); wide = label.bounds()[2] + 6; }
  host = room; label.setFrame_([(room - wide) / 2, number("topOffset", 0, 2), wide, label.bounds()[3]]);
}
const write = (up, down) => { const now = "↑ " + text(up) + "  ↓ " + text(down), other = now !== words; if (other) { words = now; label.setText_(now); } layout(other); };
const looks = () => { label.setFont_(cls("UIFont").systemFontOfSize_(number("fontSize", 5, 9))); layout(true); };
function paint(attributes) { coloured = Date.now(); const c = attributes.valueForKey_("textColor"); if (!c || !c.isKindOfClass_(cls("UIColor")) || colour && c.isEqual_(colour)) return; colour = c; label.setTextColor_(c); }

// The colour is the one the system computes for the status bar. Style updates come in bursts: one counts for all, the last one too.
if (!hook(VIEW, "applyStyleAttributes:", (self, orig, attributes) => {
  orig(); if (!attributes) return; if (Date.now() - coloured > 200) { if (latest) latest = attributes; paint(attributes); return; }
  const waiting = latest; latest = attributes; if (!waiting) after(0.25, () => { const a = latest; latest = null; if (a) paint(a); });
})) throw new Error("no status bar");

every(1, () => {
  if (!(++ticks & 1)) {                           // after the phone was locked the window can be hidden, or in a scene that is gone
    const s = window.windowScene(), lost = !s || s.activationState() === -1, hidden = window.isHidden();
    if (lost || hidden) { const other = lost ? scene() : null; if (other) window.setWindowScene_(other); window.setHidden_(false); layout(true); }
  }
  const now = traffic(), t = Date.now(), seconds = Math.max(0.5, (t - at) / 1000), down = Math.max(0, now[0] - last[0]) / seconds, up = Math.max(0, now[1] - last[1]) / seconds; last = now; at = t; write(up, down);
});
write(0, 0); looks(); window.setHidden_(false); onPrefs(() => { if (beside()) quit(WHY); else looks(); });
onSwitch(on => { if (on) { last = traffic(); at = Date.now(); } window.setHidden_(!on); });
