// VideoWallpaper v1.6 - video en boucle derriere l'ecran verrouille et l'accueil, lue depuis une adresse web.
// v1.1 : la vidéo est placée DANS la couche du wallpaper de chaque écran (devant la photo,
// derrière l'heure / les icônes). v1.2 : vérification plus rapide (0.5 s) et démarrage du
// lecteur sans attente de tampon. v1.3 : plein écran. v1.4 : conteneur non rogné. v1.5 : tailles au vrai format du pont. v1.6 : la vidéo est agrandie pour COUVRIR tout l'écran,
// et elle n'est plus réattachée à chaque tour (fin du lag au swipe).
// Elle se met en pause dans les apps, en always-on et écran éteint.

const DEFAULT_URL = "https://raw.githubusercontent.com/zswxp59/bloom-jinsb/main/Au-vent-5s.mp4";

let player = null, looper = null, layer = null, view = null, madeURL = null;
let inApp = false, on = true, lastWhere = "";
let vidW = 0, vidH = 0;

function coverSheetManager() {
  const c = cls("SBCoverSheetPresentationManager");
  if (!c) return null;
  try { return c.sharedInstanceForMainDisplay(); } catch (e) { return null; }
}
function coverSheetVisible() {            // l'écran verrouillé, ou le centre de notifications sur une app
  const p = coverSheetManager();
  if (p) {
    try { if (p.isVisible()) return true; } catch (e) {}
    try { if (p.isPresented()) return true; } catch (e) {}
  }
  for (const w of views("SBCoverSheetWindow")) {
    try { if (!w.isHidden() && w.alpha() > 0.01) return true; } catch (e) {}
  }
  return false;
}
function alwaysOn() {
  const p = coverSheetManager();
  if (!p) return false;
  try { return !!p._isInAlwaysOn(); } catch (e) { return false; }
}
function screenOff() {
  const c = cls("SBBacklightController");
  if (!c) return false;
  try { const bc = c.sharedInstanceForMainDisplay(); return bc ? bc.backlightState() === 0 : false; } catch (e) { return false; }
}

function visibleFirst(list) {
  for (const v of list) { try { if (!v.isHidden() && v.alpha() > 0.01) return v; } catch (e) {} }
  return list.length ? list[0] : null;
}
function fmtR(r) {
  try {
    if (r == null) return "null";
    if (typeof r === "object") {
      if (r.length !== undefined) return r[2] + "x" + r[3];
      const w = (r.width !== undefined) ? r.width : (r.size && r.size.width);
      const h = (r.height !== undefined) ? r.height : (r.size && r.size.height);
      if (w !== undefined) return w + "x" + h;
      return "{" + Object.keys(r).join(",") + "}";
    }
  } catch (e) {}
  return "?";
}

function contName(v) { try { const n = v.className(); if (typeof n === "string" && n) return n; } catch (e) {} return "view"; }

// le conteneur du wallpaper de l'écran affiché : la vidéo va dedans
function containerFor(locked) {
  if (locked) {
    const par = visibleFirst(views("SBCoverSheetParallaxContainerView"));
    if (par) return par;                       // la photo du verrou est dedans
    const cs = visibleFirst(views("CSCoverSheetView"));
    if (cs) return cs;
  } else {
    const w = views("SBHomeScreenWindow");
    if (w.length) return w[0];                 // la fenêtre pleine, sans transform
    const hs = visibleFirst(views("SBHomeScreenView"));
    if (hs) return hs;
  }
  const hosts = views("PBUIPosterSceneLayerHostView");
  if (hosts.length) return hosts[0].superview();
  return null;
}

function makePlayer(urlString) {
  const url = cls("NSURL").URLWithString_(urlString);
  if (!url) return false;
  const q = cls("AVQueuePlayer").alloc().initWithURL_(url);
  if (!q) return false;
  q.setMuted_(!!pref("muted"));
  const item = cls("AVPlayerItem").playerItemWithURL_(url);
  try { looper = cls("AVPlayerLooper").playerLooperWithPlayer_templateItem_(q, item); } catch (e) { looper = null; }
  try {
    const asset = item.asset();
    const trs = asset.tracksWithMediaType_("vide");
    const t = trs.length ? trs[0] : asset.tracks()[0];
    const ns = t ? t.naturalSize() : null;
    if (ns) {
      vidW = (ns[0] !== undefined) ? ns[0] : ns.width;
      vidH = (ns[1] !== undefined) ? ns[1] : ns.height;
      log("VideoWallpaper: vidéo " + vidW + "x" + vidH);
    }
  } catch (e) {}
  try { q.setAutomaticallyWaitsToMinimizeStalling_(false); } catch (e) {}
  player = q; madeURL = urlString;
  return true;
}

function dropPlayer() {
  if (layer) { try { layer.removeFromSuperlayer(); } catch (e) {} layer = null; }
  player = null; looper = null; madeURL = null;
}

function screenBounds() {
  for (const cn of ["SBHomeScreenWindow", "SBCoverSheetWindow"]) {
    for (const w of views(cn)) {
      try { const b = w.bounds(); if (b && b[2] > 300) return b; } catch (e) {}
    }
  }
  try { if (typeof device !== "undefined" && device.width) return [0, 0, device.width, device.height]; } catch (e) {}
  return null;
}

function fillLayer(b) {
  if (!layer) return;
  const vw = b[2], vh = b[3];
  if (vidW && vidH && vw && vh) {
    const s = Math.max(vw / vidW, vh / vidH);
    const w = Math.ceil(vidW * s), h = Math.ceil(vidH * s);
    layer.setFrame_([(vw - w) / 2, (vh - h) / 2, w, h]);
  } else { try { layer.setFrame_([0, 0, vw, vh]); } catch (e) {} }
}

function attach(container, locked) {
  const b = screenBounds() || container.bounds();   // plein écran, pas la taille du conteneur
  if (!view) {
    view = cls("UIView").alloc().initWithFrame_(b);
    view.setUserInteractionEnabled_(false);
    view.setClipsToBounds_(true);
    view.setAutoresizingMask_(2 | 16);
    whenGone(view, "setHidden:", 1);
    if (player) whenGone(player, "pause", 0);
  }
  if (!layer && player) {
    layer = cls("AVPlayerLayer").playerLayerWithPlayer_(player);
    layer.setVideoGravity_("resizeAspectFill");
    layer.setFrame_(view.bounds());
    view.layer().addSublayer_(layer);
  }
  if (locked) {
    container.addSubview_(view);               // au-dessus de la photo du verrou
  } else {
    try { container.insertSubview_atIndex_(view, 0); } catch (e) { container.addSubview_(view); }
  }
  try { container.setClipsToBounds_(false); } catch (e) {}
  view.setFrame_(b);
  fillLayer(b);
  view.setHidden_(false);
}

const HAS_APP_VIDEO = !!cls("VWSheetLauncher");

function tick() {
  if (HAS_APP_VIDEO) return;
  if (!on || !pref("enabled")) { if (view) view.setHidden_(true); if (player) player.pause(); return; }
  const want = String(pref("url") || DEFAULT_URL);
  if (player && madeURL !== want) dropPlayer();
  const locked = coverSheetVisible();
  const container = containerFor(locked);
  if (!container) return;
  if (!player && !makePlayer(want)) return;
  const where = (locked ? "verrou" : "accueil") + ":" + contName(container);
  const changed = (where !== lastWhere);
  if (changed || !view || view.isHidden()) attach(container, locked);
  if (changed) {
    lastWhere = where;
    log("VideoWallpaper: vidéo sur " + where + " | écran=" + fmtR(screenBounds()) +
        " | conteneur=" + fmtR(container.bounds()) + " | vue=" + fmtR(view.frame()));
  }
  const show = locked ? !!pref("showLock") : !!pref("showHome");
  if (view.isHidden() === show) view.setHidden_(!show);
  const pause = !show || alwaysOn() || screenOff() || (inApp && !locked && !!pref("pauseInApps"));
  if (pause) { if (player.rate() !== 0) player.pause(); }
  else { if (player.rate() === 0) player.play(); }
}

hook("SpringBoard", "frontDisplayDidChange:", (self, orig, display) => {
  orig();
  inApp = !!display;
});

onPrefs(() => { tick(); });
onSwitch(state => {
  on = state;
  if (!on) { if (view) view.setHidden_(true); if (player) player.pause(); } else tick();
});

function onAction(key) {
  if (key !== "sheet") return false;
  const launcher = cls("VWSheetLauncher");
  if (!launcher) { log("cette app n'a pas de feuille de wallpaper (il faut la version jinsb avec VideoWallpaper intégrée)"); return false; }
  launcher.open();
  return true;
}

if (HAS_APP_VIDEO) log("cette app a VideoWallpaper intégrée - ce script n'ouvre que sa feuille (pas de second vidéo)");
else { every(0.5, tick); tick(); }