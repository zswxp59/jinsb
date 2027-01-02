# A source for jinsb

A source is a folder on a web server. Build it from this template:

    cp -r source_template my_source          # then edit source.json and tweaks/
    tools/make_source.py my_source -o public
    # put the folder "public" on a web server (GitHub Pages works) and add its address in the app's Sources tab

Each folder in `tweaks/` is one tweak: `package.json` (what the app shows, and the tweak's settings), `Tweak.x`
(the tweak, in Logos) and an optional `icon.png`. A `tweak.js` (a script, see below) can be there instead. `source.json` and `icon.png` describe the source itself.

## Tweak.x

Write the tweak in Logos. iOS loads no unsigned machine code, so what the app gets has to be a script: `make_source.py`
makes it out of your source. That needs a Mac with Xcode, or clang and an iPhoneOS SDK in `$THEOS/sdks`; Theos itself is not needed.

    tools/logos2js.py Tweak.x -o tweak.js                      # one file, to look at the script
    tools/logos2js.py MyTheosProject -o my_source/tweaks/Name  # a whole project: tweak.js, and package.json out of
                                                               # "control", the filter and the Root.plist of its settings

What works: `%hook`, `%orig`, `%new`, `%property` (objects), `%group`, `%init`, `%ctor`, `%c`, `%log`, `MSHookIvar` (objects, numbers, `CGRect` and the
like); classes of your own on `NSObject`, categories, blocks, properties, literals, `@try`, structs, `NSUserDefaults` / `CFPreferences` /
the plist in `Library/Preferences` (they are the settings of `package.json`), associated objects, `NSTimer`, `dispatch_*`, `UIView` animations,
notifications, `NSLog` (the app's log) and the usual functions of Core Graphics and `math.h`. `.m`, `.xm` and several files are fine, too.

What does not is an error with file and line:

* `%hookf`, `MSHookFunction`, `%subclass`, subclasses of `UIView` and other classes of iOS, C functions that are not in the list, `NSMutableString`, C++ objects
* a block for iOS that uses its arguments or returns something (`^(NSData *data, ...)`). Those of `enumerate...`, `sortedArray...`, `UIView`, `NSTimer` and `addObserverForName:` work
* `%orig` in a block that runs later, and `[super ...]` in a hook

Strings, numbers, arrays and dictionaries are copies: changing an `NSMutableArray` that belongs to iOS changes nothing there. Keys of a
dictionary are strings. Background queues do not exist, everything runs on the main thread. `#ifdef JINSB` marks code for here alone; there are also `jinsb_pref(@"key")`, `jinsb_setPref(@"key", value)`,
`jinsb_onPrefs(^{ })`, `jinsb_onSwitch(^(BOOL on) { })` and `jinsb_views(@"ClassName")`. The limits at the end of the next part count here as well.

To try a script before publishing it, launch the app with the arguments `inject cmd` and write a line
`js <code>` into its `Documents/rl_cmd.txt`; the result is in the log.

## tweak.js

A tweak is JavaScript. It runs in SpringBoard and works on its objects: jinsb starts it there, and it goes on when jinsb is
closed, until the next respring. (With "Stay without jinsb" switched off in the settings, or where that does not work,
jinsb runs it itself and passes every call on. A script need not care which of the two it is.)

| | |
|---|---|
| `cls("Name")` | a class of SpringBoard, `null` if there is none |
| `obj.setAlpha_(0.5)` | a message; `_` stands for `:` (`setFrame_`, `insertSubview_atIndex_`), and a name's own underscores are kept (`sbh_removeGlass()`). `obj.call("setAlpha:", 0.5)` is the same |
| `views("Name")` | the views of that class in SpringBoard's windows |
| `hook("Name", "selector:", (self, orig, ...args) => {})` | replaces a method; `"+Name"` for a class method. Return a value if the method has one |
| `after(seconds, fn)`, `every(seconds, fn)` | timers; `every` returns a function that stops it |
| `pref("key")`, `onPrefs(fn)` | the settings of `package.json`, and a call when one changes |
| `setPref("key", value)` | changes a setting, as if the user had done it (`onPrefs` is called too). While jinsb is closed the change holds until the next respring; jinsb keeps it for good once it is opened |
| `onSwitch(on => {})` | the tweak was switched on or off in the app: put back what you changed, or apply it again |
| `whenGone(obj, "setHidden:", 0)` | a message SpringBoard sends by itself if the app goes away (whole-number argument). It matters only while jinsb runs the script: a script that lives in SpringBoard stays |
| `traffic()` | `[received, sent]`: the bytes over Wi-Fi, mobile data and cable since the start of the device |
| `post("name")` | a Darwin notification (`notify_post`) |
| `log(...)` | a line in the app's log |
| `device` | `{ model, system, width, height, scale, duo }` |

Values: strings, numbers, booleans, arrays and dictionaries are copied in both directions. Other objects stay
in SpringBoard and you hold a reference. A struct is a flat array of its numbers: a `CGRect` is
`[x, y, width, height]`, a `CGPoint` `[x, y]`, `UIEdgeInsets` `[top, left, bottom, right]`.

Limits: a hook runs when SpringBoard calls the method on its main thread, and it costs up to a millisecond, so
do not hook methods that run thousands of times a second. An exception that a message raises can be caught with
`try`/`catch` only where the script lives in SpringBoard; everywhere else it ends SpringBoard. Blocks cannot be passed to SpringBoard from a script.
A method can take at most 8 whole-number and 8 floating-point arguments. With the tweak switched off its hooks
stay but only pass the call on.

## A tweak for an app

Put `"app": "<bundle id>"` in `package.json`, for example `"app": "com.facebook.Facebook"`. The tweak then runs in that
app instead of SpringBoard: it is listed in the Apps tab, where the user chooses the app and taps Inject. Everything
above works the same way on the app's objects. It lasts until the app is closed. A complete example is
[FacebookPlusLite](../source/tweaks/FacebookPlusLite).

`always("Name", "selector:", 0)` makes a method do nothing and return 0 / `NO` / `nil`, or 1 / `YES` with `1`. It works
on every thread and costs nothing, so prefer it when no decision is needed. It returns a function: `turn(false)` gives
the original back, `turn(true)` replaces it again. A `hook` is only called for the main thread; on other threads the
original runs.

`filter("Name", "selector:", 0, "condition")` keeps only the items of an array argument (0 = the first one) that meet the
condition, an `NSPredicate` format, before the original runs. It works on every thread and returns `turn(on)` like
`always`. A condition that asks an item for something it does not have ends the app, so check what the item is first:
`NOT (SELF.description BEGINSWITH "<Post:") OR SELF.sponsor == nil`. The argument must be an array.

To look around in an app, launch jinsb with `inject cmd` and write these lines into `Documents/rl_cmd.txt`:
`apps` (the bundle ids), `enter <bundle id>`, `app <code>` (JavaScript in that app), `apphooks` (calls and time per
hook). `cls("Name")._shortMethodDescription()` lists the methods of a class, `obj._ivarDescription()` its variables.

## package.json

`id` (letters, digits, `.`, `-`, `_`; it never changes), `name`, `version`, and optionally `author`,
`description`, `section`, `prefs`, and `only`: `"duo"` for a tweak made for the iPhone Duo, `"bar"` for one made
for every other device (the app offers it only there; without `only` it is for all). In a script, `device.duo`
says which kind it runs on. A setting is `{ "key", "title", "kind", "default" }` with `kind` one of
`switch`, `slider` (`min`, `max`, `step`), `text`, `choice` (`options`), `note` (only `title`).
