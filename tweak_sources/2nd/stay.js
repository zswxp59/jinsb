// 2nd as a script that lives in SpringBoard and needs jinsb no more (jinsb/Resident.m). Tweak.x is the same tweak inside
// jinsb: it takes over where this one does not start. Settings: Prefs.m.
const VIEW = "STUIStatusBarStringView", WEIGHTS = { Regular: 0, Medium: 0.23, Semibold: 0.3, Bold: 0.4 };
// The short time as the status bar writes it: "17:48", "5:48 PM", "17.48", in any digits. Nothing else may be in the text.
const CLOCK = /^[\p{L}.\p{Z}]{0,8}\p{Nd}{1,2}[:.]\p{Nd}{2}([:.]\p{Nd}{2})?[\p{L}.\p{Z}]{0,8}$/u;
const isClock = text => typeof text === "string" && text.length >= 4 && text.length <= 20 && CLOCK.test(text);
const time = cls("NSDateFormatter").alloc().init(), day = cls("NSDateFormatter").alloc().init(), clocks = cls("NSHashTable").weakObjectsHashTable();
day.setLocale_(cls("NSLocale").autoupdatingCurrentLocale());
let theirs = "", style = null, shown = "", minute = -1;      // what the status bar wrote last, and how it looks there

const size = (key, other) => { const n = Number(pref(key)); return n >= 4 ? n : other; };
const line = (text, points, weight) => cls("NSAttributedString").alloc().initWithString_attributes_(text, { NSFont: cls("UIFont").systemFontOfSize_weight_(points, weight) });
function build() {
  const now = cls("NSDate").date(), both = cls("NSMutableAttributedString").alloc().init(), weight = WEIGHTS[pref("timeWeight")];
  time.setDateFormat_(pref("timeFormat") || "HH:mm"); day.setDateFormat_(pref("dateFormat") || "E dd/MM/yyyy");
  both.appendAttributedString_(line(time.stringFromDate_(now), size("timeSize", 15), weight === undefined ? 0.3 : weight));
  both.appendAttributedString_(cls("NSAttributedString").alloc().initWithString_("\n"));
  both.appendAttributedString_(line(day.stringFromDate_(now), size("dateSize", 8), 0)); return both;
}
function show(view, text) { view.setTextAlignment_(1); view.setNumberOfLines_(2); view.setAttributedText_(text || build()); clocks.addObject_(view); }
function adopt() { for (const view of views(VIEW)) { const text = view.text(); if (isClock(text)) { theirs = text; show(view); } } }        // the clocks on screen
function tick(always) {
  const now = Math.floor(Date.now() / 60000); if (!always && now === minute && !/[sSA]/.test(pref("timeFormat") + pref("dateFormat"))) return; minute = now;
  const text = build(), plain = text.string(); if (!always && plain === shown) return; shown = plain;
  for (const view of clocks.allObjects()) if (view.window() || view.superview()) show(view, text);
}

const must = (sel, fn) => { if (!hook(VIEW, sel, fn)) throw new Error("no " + sel); };
// The style would give both lines the status bar's large font.
must("applyStyleAttributes:", (self, orig, attributes) => { const text = self.text(); if (!clocks.containsObject_(self) && !isClock(text) && !(text && text.includes("\n"))) orig(); else if (attributes) style = attributes; });
must("setText:", (self, orig, text) => { if (isClock(text)) { theirs = text; show(self); } else orig(); });
// The clock of the iPhone Duo is an attributed string. Our own two lines come through here too, and pass.
must("setAttributedText:", (self, orig, text) => { const plain = text ? text.string() : null; if (isClock(plain)) { theirs = plain; show(self); } else orig(); });
must("didMoveToWindow", (self, orig) => { orig(); if (self.window() && self.numberOfLines() === 2) self.setAttributedText_(build()); });
adopt(); every(1, () => tick(false)); onPrefs(() => tick(true));
onSwitch(on => {
  if (on) { adopt(); tick(true); return; }
  for (const view of clocks.allObjects()) { view.setNumberOfLines_(1); view.setText_(theirs); if (style) view.applyStyleAttributes_(style); } clocks.removeAllObjects();
});
