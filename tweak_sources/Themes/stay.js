// Themes as a script that lives in SpringBoard and needs jinsb no more (jinsb/Resident.m). SpringBoard reads the pictures from
// jinsb's folder itself. Tweak.x is the same tweak inside jinsb: it takes over where SpringBoard may not read there.
const TAG = 0x54484D, files = cls("NSFileManager").defaultManager(), images = cls("NSCache").alloc().init(); let folder = pref("_documents") + "/Themes";
if (!files.isReadableFileAtPath_(folder) || !files.contentsOfDirectoryAtPath_error_(folder, null)) throw new Error("the folder of the themes cannot be read from here");
let pictures = null, own = false, waiting = null;          // bundle identifier (lower case) -> picture; the pictures bring their own shape

// com.apple.mobilesafari-large@3x~iphone.png -> com.apple.mobilesafari
const nameOf = file => { let n = file.replace(/\.[^.]*$/, "").toLowerCase(); for (const end of ["~iphone", "~ipad", "@3x", "@2x", "-large"]) if (n.endsWith(end)) n = n.slice(0, -end.length); return n; };
const bytes = path => { const a = files.attributesOfItemAtPath_error_(path, null); return a ? Number(a.NSFileSize) : 0; };
function read() {
  pictures = null; own = false; images.removeAllObjects(); const theme = String(pref("theme") || "None").split("/").pop(); if (theme === "None") return;
  const base = folder + "/" + theme, info = cls("NSDictionary").dictionaryWithContentsOfFile_(base + "/Info.plist"), found = new Map(); own = !!info && info["IB-MaskIcons"] !== undefined && !info["IB-MaskIcons"];
  for (const file of files.contentsOfDirectoryAtPath_error_(base + "/IconBundles", null) || []) {
    if (file.startsWith(".") || !/\.png$/i.test(file)) continue; const name = nameOf(file), path = base + "/IconBundles/" + file, other = found.get(name); if (!other || bytes(path) > bytes(other)) found.set(name, path);       // several sizes: the largest file
  }
  pictures = found; log(theme + ": " + found.size + " icons" + (own ? ", in their own shape" : ""));
}
function dress(view, off) {
  const under = view._iconImageView(); if (!under) return; let over = under.viewWithTag_(TAG); const icon = view.icon();
  const bundle = !off && pictures && pictures.size && icon && icon.isApplicationIcon() ? icon.applicationBundleID() : null, path = bundle ? pictures.get(bundle.toLowerCase()) : null;
  if (!path) { if (over) over.removeFromSuperview(); return; }
  let image = images.objectForKey_(path); if (!image) { image = cls("UIImage").imageWithContentsOfFile_(path); if (!image) return; images.setObject_forKey_(image, path); }
  if (!over) {
    const b = under.bounds(); over = cls("UIImageView").alloc().initWithFrame_(b); over.setTag_(TAG); over.setAutoresizingMask_(2 | 16); over.setContentMode_(0);
    if (!own) { const layer = over.layer(); layer.setCornerRadius_(b[2] * 0.2637); layer.setCornerCurve_("continuous"); over.setClipsToBounds_(true); } under.addSubview_(over);
  }
  over.setImage_(image);
}
const each = (list, off) => { for (const view of list) try { dress(view, off); } catch (e) { log("icon: " + e); } }, all = off => each(views("SBIconView"), off);
if (!hook("SBIconView", "setIcon:", (self, orig) => {
  orig(); if (!pictures || !pictures.size) return; if (waiting) { waiting.add(self); return; }
  waiting = new Set([self]); after(0, () => { const list = waiting; waiting = null; each(list); });
})) throw new Error("no icons");
read(); if (pictures) all(); onPrefs(() => { folder = pref("_documents") + "/Themes"; all(true); read();       // (an update of jinsb moves its folder)
  all(); });
onSwitch(on => { waiting = null; all(!on); });
