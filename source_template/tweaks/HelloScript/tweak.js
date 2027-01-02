// Hello - a starting point. The script runs once when the tweak starts; what it sets up stays.
log("hello from", device.model, "on iOS", device.system);

// A class of SpringBoard, a class method, a property, a struct (a flat array of numbers).
const screen = cls("UIScreen").mainScreen();
log("screen", screen.bounds());                         // [x, y, width, height]

// The views of a class that are on screen now.
for (const dock of views("SBFloatingDockPlatterView")) log("dock at", dock.frame());

// A hook: (self, orig, ...arguments). orig() calls the original with the same arguments, orig(a, b) with others.
// A hooked method must be one SpringBoard calls on its main thread.
hook("SBIconView", "setIconLabelAlpha:", (self, orig, alpha) => {
  orig(pref("enabled") ? alpha * Number(pref("amount")) / 100 : alpha);
});

// Settings changed in the app, the tweak's switch, timers.
onPrefs(() => log("settings changed:", pref("text"), pref("mode")));
onSwitch(on => log("switched", on ? "on" : "off"));
after(2, () => log("two seconds later"));
