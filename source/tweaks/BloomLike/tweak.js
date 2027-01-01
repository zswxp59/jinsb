// Bloom (façon Bloom) - animations de notifications sur l'écran verrouillé, dans l'esprit de
// Bloom (Havoc), pour jinsb. JavaScript pur : objets SpringBoard, pas de Logos.
//
// Principe : quand une notification arrive écran verrouillé, une animation de lumière se joue
// près de la caméra (ou au centre) : disques qui s'étendent ("Bloom rings", "Halo", "Pulse")
// ou pétales ("Blossom petals"). Option "Blackout" : l'écran s'assombrit pendant l'animation.
//
// Limites connues de l'API script (pas de la culpa du tweak) :
//  - Couleur "Auto" : la couleur dominante réelle de l'icône n'est pas extractible (les
//    out-parameters getRed:green:blue: ne sont pas passables depuis un script). Chaque app a
//    donc une couleur stable tirée d'une palette ; si SpringBoard expose averageColor sur
//    l'icône, elle est utilisée (best effort, voir log).
//  - Détection du DND : best effort (scan des NSUserDefaults de SpringBoard).
//  - Le "blackout" est un assombrissement (overlay noir), pas une extinction du backlight.

// ---------- réglages ----------
const P = {
  enabled: () => pref("enabled") !== false,
  style: () => String(pref("style") || "Blossom petals"),
  speed: () => Math.min(3, Math.max(0.4, Number(pref("speed")) || 1.4)),
  repeats: () => Math.min(5, Math.max(1, Math.round(Number(pref("repeats")) || 2))),
  strength: () => Math.min(1, Math.max(0.1, (Number(pref("strength")) || 70) / 100)),
  center: () => String(pref("position")) === "Centre de l'écran",
  fixedColor: () => String(pref("colorMode")) === "Couleur fixe",
  colorText: () => String(pref("colorText") || ""),
  blackout: () => pref("blackout") === true,
  blackoutStay: () => pref("blackoutStay") === true,
  showInDND: () => pref("showInDND") !== false,
  ignoreLock: () => pref("ignoreLock") === true,
  islandCalib: () => pref("islandCalib") === true,
};

// ---------- couleurs ----------
// 1.0.56 : DEBUG=false en usage normal — les logs de diagnostic (fenetres, couleurs,
// arbre de vues) ne partent plus ; une seule ligne par notification.
const DEBUG = false;
// Palette vive : saturation maximale, couleurs néon frances.
const PALETTE = [
  [1.00, 0.16, 0.38], [1.00, 0.58, 0.05], [0.05, 0.78, 1.00], [0.58, 0.22, 1.00],
  [0.15, 1.00, 0.48], [1.00, 0.24, 0.62], [0.82, 0.14, 1.00], [0.05, 1.00, 0.86],
];
function hash(s) { let h = 7; for (let i = 0; i < s.length; i++) h = (h * 31 + s.charCodeAt(i)) | 0; return Math.abs(h); }
function hexRgb(s) {
  const m = /^#?([0-9a-fA-F]{6})$/.exec(String(s).trim());
  if (!m) return null;
  const v = parseInt(m[1], 16);
  return [((v >> 16) & 255) / 255, ((v >> 8) & 255) / 255, (v & 255) / 255];
}
function mkColor(rgb) { return cls("UIColor").colorWithRed_green_blue_alpha_(rgb[0], rgb[1], rgb[2], 1); }
// 1.0.49 : couleurs HSB — saturation et luminosité au max, teinte au choix.
function mkHsv(h, s, b) { return cls("UIColor").colorWithHue_saturation_brightness_alpha_(((h % 1) + 1) % 1, s, b, 1); }
// Best effort : la vraie couleur de l'icône de l'app, si SpringBoard l'expose.
function iconColor(bundle) {
  try {
    const lib = cls("SBSApplicationLibrary").sharedApplicationLibrary();
    if (!lib) return null;
    const app = lib.applicationForBundleIdentifier_(bundle);
    if (!app) return null;
    const img = app.iconImage();
    if (!img) return null;
    for (const sel of ["averageColor", "_averageColor"]) {
      try { const c = img[sel](); if (c) return c; } catch (e) {}
    }
  } catch (e) {}
  return null;
}
function colorFor(bundle) {
  if (P.fixedColor()) { const rgb = hexRgb(P.colorText()); if (rgb) return mkColor(rgb); }
  const real = bundle ? iconColor(bundle) : null;
  if (real) return real;
  return mkColor(PALETTE[hash(bundle || "bloom") % PALETTE.length]);
}

// ---------- état de l'écran ----------
// iOS 27: le bon sélecteur est inconnu -> on essaie plusieurs, on retient celui qui marche.
let lockSel = null; // nom du sélecteur qui fonctionne, mis en cache
function isLocked() {
  try {
    const m = cls("SBLockScreenManager");
    if (!m) return false;
    const s = m.sharedInstance();
    if (!s) return false;
    if (lockSel) {
      try { return s[lockSel]() === true; } catch (e) { lockSel = null; }
    }
    for (const sel of ["isLockScreenVisible", "isLocked", "lockScreenVisible", "_isLocked",
                       "isLockScreenState", "isLockedOrAnimating"]) {
      try {
        const v = s[sel]();
        if (v === true) { lockSel = sel; return true; }
        if (v === false) { lockSel = sel; return false; } // le sélecteur existe et répond false
      } catch (e) {}
    }
  } catch (e) {}
  return false; // inconnu : on considère "pas verrouillé" par prudence
}
let dndCache = null, dndAt = 0;
function dndOn() {
  const now = Date.now();
  if (dndCache !== null && now - dndAt < 5000) return dndCache;
  dndAt = now; dndCache = false;
  try {
    const d = cls("NSUserDefaults").standardUserDefaults().dictionaryRepresentation();
    for (const k in d) if (/dnd|disturb/i.test(k)) {
      const v = d[k];
      if (v === true || v === 1 || v === "1") { dndCache = true; break; }
    }
  } catch (e) {}
  return dndCache;
}

// ---------- superpositions (blackout + effets) ----------
let dim = null, fxView = null, flashV = null, flashT0 = -1;
let dimAlpha = 0, blackoutUntil = 0, stayMode = false;
let fx = [], stopTick = null, lastPlay = 0;

let lastWinInfo = null;
// Fenêtres utilitaires "visibles" mais jamais composées à l'écran.
// Log 15 (1.0.28) : les carrés verts (SSScreenshotsWindow) et bleus (SBRecordingIndicatorWindow)
// sont vus par l'utilisateur ; SSScreenshotsWindow (lvl 1115) est AU-DESSUS du verrou
// (SBCoverSheetWindow lvl 1050) -> c'est la meilleure cible, elle marche verrouillé ET déverrouillé.
const UTILITY_WINS = {
  SBRecordingIndicatorWindow: 1,
  SBStatusBarReusePoolWindow: 1,
  UITextEffectsWindow: 1,
  SBAssistantIslandStagePlaceholderWindow: 1
};
// Fenêtre prioritaire prouvée visible par le test multi-fenêtres (log 15).
function preferredWindow() {
  try {
    const wins = cls("UIApplication").sharedApplication().windows() || [];
    for (const cn of ["SSScreenshotsWindow", "SBRecordingIndicatorWindow"]) {
      for (const w of wins) {
        let wcn = "?"; try { wcn = String(w.class()); } catch (e) {}
        if (wcn !== cn) continue;
        let hidden = false; try { hidden = w.isHidden() === true; } catch (e) {}
        if (hidden) continue;
        let alpha = 1; try { alpha = w.alpha(); } catch (e) {}
        if (alpha < 0.05) continue;
        let b = null; try { b = w.bounds(); } catch (e) {}
        if (!(b && b[2] > 0 && b[3] > 0)) continue;
        return w;
      }
    }
  } catch (e) {}
  return null;
}
function topWindow() {
  // iOS 27 : plein de fenêtres (CoverSheet, alertes, barre d'état...). Il faut la PLUS haute
  // fenêtre VISIBLE ET PLEIN ÉCRAN, sinon l'animation se retrouve derrière le verrou ou dans
  // une petite fenêtre coupée.
  try {
    const wins = cls("UIApplication").sharedApplication().windows();
    if (!wins || !wins.length) return null;
    let screenArea = 1;
    try { screenArea = (device.width || 0) * (device.height || 0) || 1; } catch (e) {}
    let best = null, bestScore = -1, bestInfo = null;
    for (const w of wins) {
      let hidden = false; try { hidden = w.isHidden() === true; } catch (e) {}
      if (hidden) continue;
      let cn = "?"; try { cn = String(w.class()); } catch (e) {}
      if (UTILITY_WINS[cn]) continue;   // utilitaire : visible mais jamais affichée
      let alpha = 1; try { alpha = w.alpha(); } catch (e) {}
      if (alpha < 0.05) continue;
      let area = 0; try { const b = w.bounds(); area = b[2] * b[3]; } catch (e) {}
      if (area <= 0) continue;
      let level = 0; try { level = w.windowLevel(); } catch (e) {}
      const full = area >= screenArea * 0.9;
      const score = full ? 1e18 + level : area;   // d'abord plein écran, puis le plus haut
      if (score > bestScore) {
        bestScore = score; best = w;
        bestInfo = cn + " (lvl " + Math.round(level) + ", " + Math.round(area) + " px" + (full ? ", plein écran" : ", PETITE") + ")";
      }
    }
    if (best && bestInfo !== lastWinInfo) { lastWinInfo = bestInfo; log("Bloom: overlay placé sur la fenêtre " + bestInfo); }
    return best;
  } catch (e) { return null; }
}
let hostWin = null;
function ensureOverlay(hostHint) {
  // Priorité à la fenêtre qui contient déjà une vue visible (la notif détectée) :
  // dessinée dans cette fenêtre, l'animation est obligatoirement à l'écran.
  let win = null;
  if (hostHint) {
    try {
      win = hostHint.window();
      if (win) {
        let hidden = false; try { hidden = win.isHidden() === true; } catch (e) {}
        let b = null; try { b = win.bounds(); } catch (e) {}
        if (hidden || !(b && b[2] > 0)) win = null;
      }
    } catch (e) { win = null; }
  }
  if (!win) win = preferredWindow() || topWindow();
  if (!win) return false;
  hostWin = win;
  if (!dim) {
    dim = cls("UIView").new();
    dim.setFrame_([0, 0, device.width, device.height]);
    dim.setBackgroundColor_(cls("UIColor").blackColor());
    dim.setAlpha_(0);
    dim.setUserInteractionEnabled_(false);
    fxView = cls("UIView").new();
    fxView.setFrame_([0, 0, device.width, device.height]);
    fxView.setBackgroundColor_(cls("UIColor").clearColor());
    fxView.setUserInteractionEnabled_(false);
    fxView.setClipsToBounds_(false);
    flashV = cls("UIView").new();               // flash plein écran : la notif doit être inévitable
    flashV.setFrame_([0, 0, device.width, device.height]);
    flashV.setBackgroundColor_(cls("UIColor").clearColor());
    flashV.setAlpha_(0);
    flashV.setUserInteractionEnabled_(false);
    whenGone(dim, "setHidden:", 1);
    whenGone(fxView, "setHidden:", 1);
    whenGone(flashV, "setHidden:", 1);
  }
  let s = null; try { s = dim.superview(); } catch (e) {}
  if (s !== win) {
    win.addSubview_(dim); win.addSubview_(flashV); win.addSubview_(fxView);
    try { win.bringSubviewToFront_(fxView); } catch (e) {}
    let b = null; try { b = win.bounds(); } catch (e) {}     // caler sur la vraie fenêtre, pas seulement device
    if (b && b[2] > 0) { try { dim.setFrame_(b); flashV.setFrame_(b); fxView.setFrame_(b); } catch (e) {} }
  }
  return true;
}

// Test visuel multi-fenêtres : un carré de couleur différente dans chaque fenêtre candidate.
// L'utilisateur dit lesquels il voit -> on sait enfin QUELLES fenêtres sont réellement
// composées à l'écran sur iOS 27 (celles par-dessus le verrou, celles en dessous).
// Rouge = SBStatusBarWindow, Jaune = SBCoverSheetWindow, Vert = SSScreenshotsWindow,
// Bleu = SBRecordingIndicatorWindow.
function proofMulti() {
  const specs = [
    { cn: "SBStatusBarWindow", col: "redColor", name: "rouge", x: 0.10 },
    { cn: "SBCoverSheetWindow", col: "yellowColor", name: "jaune", x: 0.37 },
    { cn: "SSScreenshotsWindow", col: "greenColor", name: "vert", x: 0.63 },
    { cn: "SBRecordingIndicatorWindow", col: "blueColor", name: "bleu", x: 0.90 }
  ];
  try {
    const wins = cls("UIApplication").sharedApplication().windows() || [];
    const seen = {};
    for (const w of wins) {
      let cn = "?"; try { cn = String(w.class()); } catch (e) {}
      if (!seen[cn]) seen[cn] = w;
    }
    for (const s of specs) {
      const w = seen[s.cn];
      if (!w) { log("Bloom[proof]: " + s.cn + " absente des fenêtres."); continue; }
      let hid = "?"; try { hid = w.isHidden() === true ? "CACHEE" : "VISIBLE"; } catch (e) {}
      let b = null; try { b = w.bounds(); } catch (e) {}
      const bw = (b && b[2] > 0) ? b[2] : device.width;
      const bh = (b && b[3] > 0) ? b[3] : device.height;
      const v = cls("UIView").new();
      v.setFrame_([bw * s.x - 45, bh / 2 - 45, 90, 90]);
      v.setBackgroundColor_(cls("UIColor")[s.col]());
      v.setUserInteractionEnabled_(false);
      w.addSubview_(v);
      log("Bloom[proof]: carré " + s.name + " dans " + s.cn + " (" + hid + ") - visible ?");
      after(5, () => { try { v.removeFromSuperview(); } catch (e) {} });
    }
  } catch (e) { log("Bloom[proof]: erreur:", String(e)); }
}

// ---------- calibrage de l'ile dynamique (1.0.42) ----------
// Option "CALIBRAGE" : dessine le cadre ROUGE de l'ile telle que le code la suppose,
// une croix JAUNE au centre de depart, et les centres de boucles BLEUS. L'utilisateur
// capture l'ecran : on voit d'un coup l'ecart entre le cadre dessine et la vraie ile.
let calib = null;
function calibWatch() {
  try {
    const want = P.islandCalib();
    if (want && !calib) {
      if (!ensureOverlay(null)) return;
      const w = device.width;
      const mkV = (x, y, ww, hh, col) => {
        const v = cls("UIView").new();
        v.setFrame_([x, y, ww, hh]);
        v.setBackgroundColor_(col);
        v.setUserInteractionEnabled_(false);
        (hostWin || fxView).addSubview_(v);
        return v;
      };
      const red = cls("UIColor").redColor(), yel = cls("UIColor").yellowColor(), blu = cls("UIColor").blueColor();
      // 1.0.45 : bas descendu d'1 pt (50) - "tres tres tres legerement" (retour utilisateur).
      const ix = w / 2 - 63, iy = 10, iw = 126, ih = 40, t = 2;
      // 1.0.46 : cadre ARRONDI (bordure d'une seule vue, coins a 18 pt) - forme de l'ile.
      const fr = cls("UIView").new();
      fr.setFrame_([ix, iy, iw, ih]);
      fr.setBackgroundColor_(cls("UIColor").clearColor());
      fr.setUserInteractionEnabled_(false);
      try {
        const l = fr.layer();
        l.setBorderWidth_(t); l.setBorderColor_(red.CGColor()); l.setCornerRadius_(18);
      } catch (e) {}
      (hostWin || fxView).addSubview_(fr);
      const views = [
        fr,
        mkV(w / 2 - 12, 25, 24, 2, yel), mkV(w / 2 - 1, 14, 2, 24, yel)
      ];
      for (const s of [1, -1]) { const lx = w / 2 + s * 58, ly = 38; views.push(mkV(lx - 4, ly - 4, 8, 8, blu)); }
      calib = views;
      log("Bloom[calib]: cadre d'ile dessine en " + Math.round(ix) + "," + iy + " " + iw + "x" + ih +
          " | centre jaune " + Math.round(w / 2) + ",26 | boucles bleues a " + Math.round(w / 2 - 58) + " et " + Math.round(w / 2 + 58) + ",38 (1.0.43, cadre remonte de 4 pt).");
    } else if (!want && calib) {
      for (const v of calib) { try { v.removeFromSuperview(); } catch (e) {} }
      calib = null;
      log("Bloom[calib]: cadre retire.");
    }
  } catch (e) {}
}

// ---------- animations ----------
function center() { return [device.width / 2, P.center() ? device.height / 2 : 84]; }
// Une lueur douce : dégradé radial (centre -> couleur -> transparent).
// profile "ring" = anneau lumineux, "dot" = point de lumière doux.
// Un disque plein et opaque faisait "grosse pastille" ; le dégradé donne l'effet bloom.
function makeGlow(color, profile) {
  const v = cls("UIView").new();
  v.setBackgroundColor_(cls("UIColor").clearColor());
  v.setUserInteractionEnabled_(false);
  v.setAlpha_(0);
  let g = null;
  try {
    g = cls("CAGradientLayer").new();
    g.setType_(1);                                  // 1 = radial
    g.setStartPoint_([0.5, 0.5]);
    g.setEndPoint_([1, 0.5]);
    let cols, locs;
    if (profile === "dot") {
      cols = [color.copyWithAlpha_(1), color.copyWithAlpha_(0.75), color.copyWithAlpha_(0)];
      locs = [0, 0.4, 1];
    } else {
      cols = [color.copyWithAlpha_(0), color.copyWithAlpha_(0.7), color, color.copyWithAlpha_(0)];
      locs = [0, 0.55, 0.74, 1];
    }
    g.setColors_(cols);
    g.setLocations_(locs);
    v.layer().addSublayer_(g);
  } catch (e) {
    g = null;                                       // repli : disque plein
    try { v.setBackgroundColor_(color); v.layer().setCornerRadius_(2000); } catch (e2) {}
  }
  return { v: v, g: g };
}
// Temps courant dans l'unité de CoreAnimation (secondes depuis le démarrage, même horloge que CACurrentMediaTime).
function mediaTime() {
  try { return cls("NSProcessInfo").processInfo().systemUptime(); } catch (e) { return 0; }
}
let caOK = null;   // null = non teste, true = voie native marche, false = repli JS definitif
// Renseignements pris (docs Apple Core Animation + techniques avancees) : Core Animation
// dessine les images cote serveur de rendu, sans passer par le CPU/JS — c'est LA methode
// propre pour des animations fluides. Les tentatives CA precedentes etaient invisibles
//probablement parce que l'animation etait ajoutee au layer AVANT que la vue ne soit mise
// dans la fenetre : un layer absent de l'arbre de rendu peut ignorer son animation.
// Correction 1.0.36 : addSubview d'abord, animation ensuite. Le diagnostic ajoute l'opacite
// "presentation" (valeur reellement affichee par le serveur de rendu) pour le prouver au log.
const USE_CA = true;
// Voie native : CoreAnimation est exécutée par le serveur de rendu, à la vraie fréquence de
// l'écran (120 Hz sur les iPhone Pro). Le JavaScript ne redessine plus image par image.
function animatePetal(v, x0, y0, angle, spread, spreadY, delayMs, durMs, peak) {
  const NSV = cls("NSValue");
  const x1 = x0 + Math.cos(angle) * spread, y1 = y0 + Math.sin(angle) * spreadY;
  const pos = cls("CAKeyframeAnimation").new();
  pos.setKeyPath_("position");
  pos.setValues_([NSV.valueWithCGPoint_([x0, y0]), NSV.valueWithCGPoint_([x1, y1])]);
  // 1.0.39 : apparition/disparition en fondu comme la démo Bloom — le pétale naît petit,
  // grossit en apparaissant (~20 % de la durée), plane, puis rétrécit en s'évanouissant.
  const op = cls("CAKeyframeAnimation").new();
  op.setKeyPath_("opacity");
  op.setValues_([0, Math.min(1, peak), Math.min(1, peak), 0]);
  op.setKeyTimes_([0, 0.2, 0.62, 1]);
  const sc = cls("CAKeyframeAnimation").new();
  sc.setKeyPath_("transform.scale");
  sc.setValues_([0.35, 1, 0.55]);
  sc.setKeyTimes_([0, 0.25, 1]);
  // "both" : pendant le retard initial le petale reste invisible a sa position de depart,
  // et il reste invisible a la fin (sans "pop" avant que le view ne soit retire).
  try { pos.setFillMode_("both"); op.setFillMode_("both"); sc.setFillMode_("both"); } catch (e) {}
  const grp = cls("CAAnimationGroup").new();
  grp.setAnimations_([pos, op, sc]);
  grp.setDuration_(durMs / 1000);
  try { grp.setBeginTime_(mediaTime() + delayMs / 1000); } catch (e) {}
  v.layer().addAnimation_forKey_(grp, "bloom");
}
// 1.0.40 : le petale suit une boucle fermee (idee de l'utilisateur : les points partent du
// milieu de l'ile, montent a gauche et a droite, font le tour en haut puis redescendent).
// pts = points echantillonnes de la boucle ; le deplacement est interpole par le serveur
// de rendu, JS ne fait qu'un tour par petale.
function animateLoop(v, pts, delayMs, durMs, peak) {
  const NSV = cls("NSValue");
  const pos = cls("CAKeyframeAnimation").new();
  pos.setKeyPath_("position");
  pos.setValues_(pts.map(p => NSV.valueWithCGPoint_(p)));
  pos.setKeyTimes_(pts.map((_, j) => j / (pts.length - 1)));
  const op = cls("CAKeyframeAnimation").new();
  op.setKeyPath_("opacity");
  op.setValues_([0, Math.min(1, peak), Math.min(1, peak), 0]);
  op.setKeyTimes_([0, 0.1, 0.75, 1]);
  const sc = cls("CAKeyframeAnimation").new();
  sc.setKeyPath_("transform.scale");
  sc.setValues_([0.35, 1, 0.55]);
  sc.setKeyTimes_([0, 0.2, 1]);
  try { pos.setFillMode_("both"); op.setFillMode_("both"); sc.setFillMode_("both"); } catch (e) {}
  const grp = cls("CAAnimationGroup").new();
  grp.setAnimations_([pos, op, sc]);
  grp.setDuration_(durMs / 1000);
  try { grp.setBeginTime_(mediaTime() + delayMs / 1000); } catch (e) {}
  v.layer().addAnimation_forKey_(grp, "bloom");
}
function spawn(style, color, cx, cy, durMs, strength) {
  style = "Blossom petals";   // seul style : pétales multicolores autour de l'île dynamique
  const a = { t0: Date.now(), kind: style, cx, cy, discs: [], end: 0 };
  const peak = 0.9 * strength;
  // 1.0.43 : ile remontee de 4 pt (retour utilisateur sur la capture de calibrage).
  if (!P.center()) { cx = device.width / 2; cy = 26; }
  const n = 16, rot = Math.random() * Math.PI * 2, base = Math.floor(Math.random() * PALETTE.length);
  // 1.0.49 : teinte aleatoire par animation, saturation+luminosite au max ; les deux
  // cotes ont des teintes differentes (decalage 0.45 ~ 160 degres) pour le contraste.
  const hue0 = Math.random();
  // Voie native d'abord (120 Hz) ; si la première tentative échoue, repli JS sans jamais planter.
  if (USE_CA && caOK !== false) {
    try {
      for (let k = 0; k < n; k++) {
        // 1.0.40 : deux flux (gauche/droite) qui partent du milieu de l'ile dynamique,
        // montent, bouclent en haut et redescendent — comme dessine l'utilisateur.
        // 1.0.47 : choreographie de la video (maquette Claude) : la lumiere sort du
        // bas du MILIEU de l'ile, deux streams gauche/droite longent le CONTOR de
        // l'ile (bord du bas, extremites arrondies, bord du haut) et se rejoignent
        // en haut au centre. Calage = cadre de calibrage verrouille (10..50, r=20).
        const side = (k % 2 === 0) ? 1 : -1;
        const jj = Math.floor(k / 2);
        const delay = jj * durMs * 0.09, dur = durMs * 1.3;   // 1.0.50 : bulles plus espacees
        const x0 = cx, y0 = 52;
        const pts = [];
        pts.push([cx, 52]);                               // depart : bas du milieu de l'ile
        pts.push([cx + side * 24, 52]);                   // le long du bord du bas
        const clx = cx + side * 43, cly = 30, cr = 22;   // extremite arrondie (rayon)
        for (let a = 1; a <= 7; a++) {
          const th = Math.PI / 2 + (side < 0 ? a : -a) * (Math.PI / 8);
          pts.push([clx + cr * Math.cos(th), cly + cr * Math.sin(th)]);
        }
        pts.push([cx + side * 24, 8]);                    // bord du haut vers le centre
        pts.push([cx, 8]);                                // rencontre en haut au centre
        // 1.0.38 : disque PLEIN direct (pas de dégradé en sous-couche).
        // Les logs 23/24 prouvent : animation en marche (op/pos bougent), alpha 1,
        // fenêtre visible — et rien à l'écran. Le seul contenu jamais prouvé visible
        // dans cette fenêtre, c'est un backgroundColor plein (carrés de preuve).
        // Un layer avec sa propre backgroundColor est dessiné par le serveur de rendu
        // sans aucune sous-couche ni redraw JS.
        const dv = cls("UIView").new();
        dv.setBackgroundColor_(mkHsv(Math.random(), 1, 1));  // 1.0.51 : couleur aleatoire par bulle
        dv.setUserInteractionEnabled_(false);
        dv.setFrame_([x0 - 11, y0 - 11, 22, 22]);         // 1.0.48 : boules plus petites (38 -> 22 pt)
        try { dv.layer().setCornerRadius_(11); } catch (e) {}
        dv.setAlpha_(1);
        // 1.0.39 : opacite MODELE a 0 avant l'ajout. Sans ça, chaque disque s'affiche
        // d'abord plein (valeur modèle) puis retombe à 0 quand l'animation démarre :
        // c'est le "pop" brutal au départ. Avec 0, le fondu d'apparition est propre.
        try { dv.layer().setOpacity_(0); } catch (e) {}
        (hostWin || fxView).addSubview_(dv);
        animateLoop(dv, pts, delay, dur, peak);
        if (delay + dur > a.end) a.end = delay + dur;
        a.discs.push({ v: dv, ca: true });
      }
      const caFirst = (caOK === null);            // 1.0.56 : ce log ne partait qu'une fois, plus par notif
      caOK = true;
      if (caFirst) log("Bloom[ca]: voie CoreAnimation native OK (fréquence de l'écran).");
      a.end += 120;
      fx.push(a);
      return;
    } catch (e) {
      caOK = false;
      for (const d of a.discs) { try { d.v.removeFromSuperview(); } catch (e2) {} }
      a.discs = []; a.end = 0;
      log("Bloom[ca]: CoreAnimation indisponible (" + String(e) + ") -> repli JS.");
    }
  }
  // Repli : moteur JS des versions 1.0.23/1.0.25, inchangé et éprouvé.
  const mk = (delay, dur, profile, extra) => {
    const made = makeGlow((extra && extra.col) || color, profile || "dot");
    made.v.setFrame_([cx, cy, 0.01, 0.01]);
    // La fenêtre directement, pas fxView : le carré rouge prouve que la voie "fenêtre" dessine.
    (hostWin || fxView).addSubview_(made.v);
    const d = Object.assign({ v: made.v, g: made.g, delay: delay, dur: dur }, extra || {});
    a.discs.push(d);
    if (delay + dur > a.end) a.end = delay + dur;
  };
  // Blossom petals : collé à l'île dynamique, anneau elliptique qui épouse la pilule.
  a.peak = peak;
  a.cx = cx; a.cy = cy;
  for (let k = 0; k < n; k++) mk(k * durMs * 0.022, durMs * 0.95, "dot",
    { angle: rot + k * 2 * Math.PI / n, spread: 130, spreadY: 64,
      col: mkColor(PALETTE[(base + k) % PALETTE.length]) });
  a.end += 120;
  fx.push(a);
}
function drawAnim(a, now) {
  for (const d of a.discs) {
    if (d.ca) continue;                       // les disques CoreAnimation s'animent tout seuls
    let p = (now - a.t0 - d.delay) / d.dur;
    if (p <= 0) { d.v.setAlpha_(0); continue; }
    if (p > 1) p = 1;
    let size = 0, alpha = 0, x = a.cx, y = a.cy;
    x = a.cx + Math.cos(d.angle) * (64 + p * d.spread);
    y = a.cy + Math.sin(d.angle) * (30 + p * d.spreadY);
    size = 38 * (1 - 0.45 * p);
    alpha = Math.sin(Math.PI * Math.min(1, p * 1.12)) * a.peak;
    if (alpha < 0) alpha = 0;
    d.v.setFrame_([x - size / 2, y - size / 2, size, size]);
    d.v.setAlpha_(alpha);
    // Rendu exact de la 1.0.32 (vue par l'utilisateur) : le degrade suit la taille a
    // chaque image, le disque plein est recoupe en cercle a chaque image aussi.
    if (d.g) { try { d.g.setFrame_([0, 0, size, size]); } catch (e) {} }
    else { try { d.v.layer().setCornerRadius_(size / 2 + 1); } catch (e) {} }
  }
}

// ---------- boucle d'animation ----------
function ensureTicker() { if (!stopTick) stopTick = every(0.033, tick); }   // 30 fps : suffisant pour des petales et 40 % de messages en moins (anti-lag)
function tick() {
  const now = Date.now();
  if (!dim) return;
  try { if (dim.superview() !== hostWin) ensureOverlay(); } catch (e) {}
  if (stayMode && !isLocked()) stayMode = false;
  const want = (P.blackout() && (now < blackoutUntil || stayMode)) ? 0.93 : 0;
  if (dimAlpha !== 0 || want !== 0) {          // hors Blackout : ne pas toucher dim à chaque image
    dimAlpha += (want - dimAlpha) * 0.22;
    if (Math.abs(want - dimAlpha) < 0.008) dimAlpha = want;
    try { dim.setAlpha_(dimAlpha); } catch (e) {}
  }
  const keep = [];
  if (flashT0 > 0 && flashV) {                    // flash blanc plein écran qui s'efface en ~400 ms
    const ft = (now - flashT0) / 400;
    if (ft >= 1) { flashT0 = -1; try { flashV.setAlpha_(0); } catch (e) {} }
    else { try { flashV.setAlpha_(0.16 * (1 - ft)); } catch (e) {} }
  }
  for (const a of fx) {
    if (now - a.t0 > a.end + 200) {
      for (const d of a.discs) { try { d.v.removeFromSuperview(); } catch (e) {} }
      continue;
    }
    try { drawAnim(a, now); } catch (e) {}      // une image ratée ne casse pas la boucle
    keep.push(a);
  }
  fx = keep;
  if (!fx.length && dimAlpha <= 0.005) {
    try { dim.setAlpha_(0); } catch (e) {}
    if (stopTick) { const s = stopTick; stopTick = null; s(); }
  }
}

// Diagnostic : après une animation, décris où en sont vraiment les disques (frame, alpha, fenêtre).
let diagLeft = 3;
let caProbeDone = false;
function reportDiscs() {
  try {
    let s = null; try { s = fxView.superview(); } catch (e) {}
    let wf = null; try { wf = s ? s.bounds() : null; } catch (e) {}
    log("Bloom[diag]: fxView dans", s ? String(s.class()) : "AUCUNE FENETRE",
        "| bounds", wf ? Math.round(wf[2]) + "x" + Math.round(wf[3]) : "?",
        "| disques actifs:", fx.length,
        "| voie:", (USE_CA && caOK === true) ? "CoreAnimation" : "JS");
    for (const a of fx) for (const d of a.discs) {
      let f = null, al = -1;
      try { f = d.v.frame(); } catch (e) {}
      try { al = d.v.alpha(); } catch (e) {}
      let pr = "";
      if (d.ca) {   // voie CA : valeur réellement affichée par le serveur de rendu
        try {
          const pl = d.v.layer().presentationLayer();
          if (pl) {
            let po = -1, pp = "?";
            try { po = pl.opacity(); } catch (e) {}
            try { const q = pl.position(); pp = Math.round(q[0]) + "," + Math.round(q[1]); } catch (e) {}
            pr = " | affiche: op=" + (Math.round(po * 100) / 100) + " pos=" + pp;
          } else pr = " | affiche: PAS de presentationLayer";
        } catch (e) { pr = " | affiche: erreur " + String(e); }
        // 1.0.38 : où le disque est-il VRAIMENT, et que contient son layer ?
        if (!caProbeDone) {
          caProbeDone = true;
          let sv = "?", winHid = "?", bg = "?", nsub = -1, cr = -1, hdn = -1;
          try { const s2 = d.v.superview(); sv = s2 ? String(s2.class()) : "AUCUNE"; } catch (e) {}
          try { const w2 = d.v.window(); winHid = w2 ? String(w2.isHidden()) : "AUCUNE"; } catch (e) {}
          try { const b2 = d.v.layer().backgroundColor(); bg = b2 ? String(b2) : "nil"; } catch (e) {}
          try { nsub = d.v.layer().sublayers().count(); } catch (e) {}
          try { cr = d.v.layer().cornerRadius(); } catch (e) {}
          try { hdn = d.v.isHidden(); } catch (e) {}
          let cw = "?";
          try { cls("UIColor").redColor().copyWithAlpha_(0.5); cw = "OK"; } catch (e) { cw = "ABSENT"; }
          log("Bloom[diag-ca]: disque dans", sv, "| window hidden:", winHid, "| view hidden:", hdn,
              "| bg:", bg, "| cornerRadius:", cr, "| sublayers:", nsub, "| copyWithAlpha:", cw);
        }
      }
      log("Bloom[diag]:   disque frame", f ? f.map(x => Math.round(x)).join(",") : "?", "| alpha", Math.round(al * 100) / 100, pr);
    }
  } catch (e) { log("Bloom[diag]: erreur:", String(e)); }
}

// ---------- déclenchement ----------
// 1.0.56 : play() renvoie true seulement si l'animation a vraiment joué — les
// déclencheurs ne loggent que dans ce cas (une seule ligne par notification).
function play(bundle, hostView) {
  if (!P.enabled()) return false;
  if (!P.ignoreLock() && !isLocked()) return false;     // comme Bloom : seulement écran verrouillé
  if (dndOn() && !P.showInDND()) return false;
  const now = Date.now();
  if (now - lastPlay < 900) return false;              // anti-doublon (plusieurs hooks possibles)
  lastPlay = now;
  if (!ensureOverlay(hostView || null)) { after(0.12, () => play(bundle, hostView)); return false; }
  const style = P.style();
  const color = colorFor(bundle);
  if (DEBUG) { let cdesc = "?"; try { cdesc = String(color); } catch (e) {}
    log("Bloom[couleur]: style", style, "| couleur", cdesc, "| repeats", P.repeats()); }
  const c = center();
  const durMs = 1400 / P.speed();
  const reps = P.repeats();
  const gap = durMs * 0.95;
  for (let r = 0; r < reps; r++) {
    const when = r * gap;
    if (r === 0) spawn(style, color, c[0], c[1], durMs, P.strength());
    else after(when / 1000, () => { if (P.enabled()) spawn(style, color, c[0], c[1], durMs, P.strength()); });
  }
  if (P.blackout()) { stayMode = P.blackoutStay(); blackoutUntil = now + reps * gap + durMs + 400; }
  ensureTicker();
  // (Le flash blanc plein ecran a ete retire : il ressemblait a un flash de capture d'ecran.)
  if (diagLeft > 0) { diagLeft--; after(0.6, reportDiscs); }   // trois diagnostics pour voir où sont les disques
  return true;
}

// ---------- détection des notifications ----------
let hooked = false;
const PROBE_CLASSES = [
  "UINowcastConfigurationRequest", "UINowcastController", "SBNotificationCenter",
  "SBLockScreenNotificationListController", "SBDashBoardNotificationListController",
  "SBLockScreenNotificationListView", "SBDashBoardNotificationListView", "SBNotificationListView",
  "SBLockScreenManager", "SpringBoard", "UNUserNotificationCenter", "SBNowcastController",
  "SBLockScreenViewController", "SBLockScreenView", "SBDashBoardViewController",
  "SpringBoardApplication", "SBApplication", "SBLockScreenPluginContainerView",
  "SBLockScreenPluginHostView", "NotificationCenter", "LockScreenViewController",
];
// Décovery 2 : photographie la hiérarchie de vues de l'écran verrouillé (noms réels iOS 27).
let dumped = false;
function dumpViews() {
  if (dumped) return;
  const names = new Set();
  let count = 0, badClassName = 0;
  function walk(v, depth) {
    if (depth > 6 || count > 350 || names.size > 220) return;
    count++;
    let cn = "?";
    try { cn = String(v.class()); } catch (e) { badClassName++; }
    try { names.add(cn); } catch (e) {}
    let subs = [];
    try { subs = v.subviews() || []; } catch (e) {}
    for (const s of subs) { try { walk(s, depth + 1); } catch (e) {} }
  }
  try {
    const wins = cls("UIApplication").sharedApplication().windows() || [];
    for (const w of wins) { try { walk(w, 0); } catch (e) {} }
  } catch (e) {}
  const list = Array.from(names).sort();
  log("Bloom: " + count + " vues, " + list.length + " classes" + (badClassName ? " (" + badClassName + " sans className)" : "") + ":");
  for (let i = 0; i < list.length; i += 4) log("Bloom[cls]:", list.slice(i, i + 4).join(", "));
  dumped = true;
}
function watchLockedForDump() {
  every(2, () => {
    if (dumped) return true; // arrêt
    if (!isLocked()) return false;
    log("Bloom: écran verrouillé, photo de la hiérarchie de vues...");
    dumpViews();
    return true;
  });
}

// 1.0.42 : surveille l'option CALIBRAGE pour dessiner/retirer le cadre de l'ile.
every(1.5, calibWatch);

// Décovery : écoute tous les noms de notifications internes émis par SpringBoard.
const seenNames = new Set();
let nameCount = 0;
function discoverNotifications() {
  let ok = false;
  try {
    ok = hook("NSNotificationCenter", "postNotificationName:object:", (self, orig, name, obj) => {
      try {
        if (typeof name === "string" && !seenNames.has(name)) {
          seenNames.add(name);
          nameCount++;
          if (nameCount <= 150) log("Bloom[notif]:", name);
        }
      } catch (e) {}
      return orig(name, obj);
    });
  } catch (e) {}
  if (!ok) {
    try {
      ok = hook("NSNotificationCenter", "postNotificationName:", (self, orig, name) => {
        try {
          if (typeof name === "string" && !seenNames.has(name)) {
            seenNames.add(name);
            nameCount++;
            if (nameCount <= 150) log("Bloom[notif]:", name);
          }
        } catch (e) {}
        return orig(name);
      });
    } catch (e) {}
  }
  log(ok ? "Bloom: écoute des événements internes active (envervoie une notif écran verrouillé)."
         : "Bloom: écoute des événements internes impossible.");
}
// Sonde l'appareil : loggue quelles classes existent vraiment (iOS 27 = noms incertains).
function probe() {
  const found = [], missing = [];
  for (const c of PROBE_CLASSES) {
    let ok = false; try { ok = cls(c) != null; } catch (e) {}
    if (ok) found.push(c); else missing.push(c);
  }
  log("Bloom: classes présentes:", found.join(", ") || "aucune");
  log("Bloom: classes absentes:", missing.join(", ") || "aucune");
}
function tryHooks() {
  if (hooked) return;
  // iOS 26/27 : le delegate de UNUserNotificationCenter recoit les notifications.
  if (tryUNHooks()) return;
  try {
    hooked = hook("UINowcastConfigurationRequest", "initWithBundleIdentifier:", (self, orig, bundle) => {
      const r = orig(bundle);
      try { play(typeof bundle === "string" ? bundle : null); } catch (e) {}
      return r;
    });
    if (hooked) log("Bloom: hook UINowcastConfigurationRequest actif.");
  } catch (e) {}
  if (!hooked) {
    try {
      hooked = hook("SpringBoard", "_notifyRequestWithRequest:", (self, orig, req) => {
        const r = orig(req);
        let b = null;
        try { b = req.bundleIdentifier(); } catch (e) {}
        try { play(typeof b === "string" ? b : null); } catch (e) {}
        return r;
      });
      if (hooked) log("Bloom: hook SpringBoard _notifyRequestWithRequest: actif.");
    } catch (e) {}
  }
  if (!hooked) {
    // autres candidats plausibles (iOS 26/27) ; chaque échec est loggué par le runtime
    for (const m of ["handleNowcastConfigurationRequest:", "notifyRequestHandler", "userNotificationCenter:didReceiveNotifications:"]) {
      try {
        hooked = hook("SpringBoard", m, (self, orig, ...rest) => {
          const r = orig.apply(null, rest);
          let b = null;
          try { const a = rest[0]; if (a) b = a.bundleIdentifier(); } catch (e) {}
          try { play(typeof b === "string" ? b : null); } catch (e) {}
          return r;
        });
        if (hooked) { log("Bloom: hook SpringBoard", m, "actif."); break; }
      } catch (e) {}
    }
  }
  if (!hooked) {
    // Log 16 : tous les hooks SpringBoard ont échoué. On élargit la chasse aux classes
    // qui distribuent réellement les notifications sur iOS 27 ; chaque essai est loggué.
    const PAIRS = [
      ["NCNotificationDispatcher", "_handleNotificationRequest:"],
      ["NCNotificationDispatcher", "handleNotificationRequest:"],
      ["NCNotificationDispatcher", "_processRequest:"],
      ["NCNotificationCenter", "_handleNotificationRequest:"],
      ["NCNotificationRequestHandler", "_handleNotificationRequest:"],
      ["NCNotificationRequestHandler", "handleNotificationRequest:"],
      ["SBApplication", "userNotificationCenter:didReceiveNotifications:"],
      ["SpringBoardApplication", "userNotificationCenter:didReceiveNotifications:"],
      ["SBSpringBoardApplication", "userNotificationCenter:didReceiveNotifications:"],
      ["SBUserNotificationCenter", "didReceiveLocalNotification:"],
      ["SBBulletinBannerController", "_handleBulletin:"],
    ];
    for (const p of PAIRS) {
      let exists = false; try { exists = cls(p[0]) != null; } catch (e) {}
      if (!exists) { log("Bloom[hook]: classe", p[0], "absente."); continue; }
      try {
        hooked = hook(p[0], p[1], (self, orig, ...rest) => {
          const r = orig.apply(null, rest);
          try { play(null); } catch (e) {}
          return r;
        });
        if (hooked) { log("Bloom[hook]:", p[0], p[1], "ACTIF -> déclencheur fiable."); break; }
      } catch (e) {}
    }
  }
  if (!hooked) log("Bloom: aucun hook de notification trouvé pour l'instant (nouvelle tentative).");
}
// iOS 26/27 : pas de UINowcast* dans SpringBoard ; le delegate de UNUserNotificationCenter
// (classe réelle, visible dans le log) reçoit les notifications. On le hooke à la source.
function bundleOf(notification) {
  try {
    if (!notification) return null;
    const req = notification.request ? notification.request() : null;
    const content = req && req.content ? req.content() : null;
    const ui = content && content.userInfo ? content.userInfo() : null;
    if (ui) for (const k in ui) if (/bundle/i.test(k)) return String(ui[k]);
  } catch (e) {}
  return null;
}
function tryUNHooks() {
  try {
    const c = cls("UNUserNotificationCenter");
    if (!c) return false;
    const center = c.currentNotificationCenter();
    if (!center) return false;
    let d = null; try { d = center.delegate(); } catch (e) {}
    if (!d) { log("Bloom: UNUserNotificationCenter sans delegate pour l'instant."); return false; }
    let dc = "?"; try { dc = String(d.class()); } catch (e) {}
    log("Bloom: delegate de UNUserNotificationCenter =", dc);
    const sels = [
      "userNotificationCenter:willPresentNotification:withCompletionHandler:",
      "userNotificationCenter:didReceiveNotifications:withCompletionHandler:",
    ];
    for (const s of sels) {
      let ok = false; try { ok = d.respondsToSelector_(s) === true; } catch (e) {}
      log("Bloom: delegate répond à", s, "->", ok ? "OUI" : "non");
    }
    for (const s of sels) {
      try {
        const ok = hook(dc, s, (self, orig, ...args) => {
          const r = orig(...args);
          let b = null;
          try {
            let n = args[1];
            if (n && n.length !== undefined && n.length) n = n[0];   // tableau de notifications
            b = bundleOf(n);
          } catch (e) {}
          try { play(typeof b === "string" ? b : null); } catch (e) {}
          return r;
        });
        if (ok) { log("Bloom: hook", dc, s, "actif."); return true; }
      } catch (e) {}
    }
  } catch (e) {}
  return false;
}
// Repli : photographie la hiérarchie de vues et détecte l'arrivée de vues de notification
// (noms inconnus d'avance sur iOS 27 -> on repère tout ce qui ressemble à une notification).
const NOTIF_RE = /notif|banner|nowcast|alert/i;
function scanNotifViews() {
  const names = [];
  const hits = [];
  // 1) D'abord les fenêtres elles-mêmes (gratuit, jamais manqué : le log 17 montre
  // que SBBannerWindow peut arriver en fin de liste après épuisement du budget de vues).
  let wins = [];
  try { wins = cls("UIApplication").sharedApplication().windows() || []; } catch (e) {}
  function testV(v, deep) {
    let cn = ""; try { cn = String(v.class()); } catch (e) {}
    if (cn && NOTIF_RE.test(cn)) { names.push(cn); if (hits.length < 4) hits.push(v); if (deep) return true; }
    return false;
  }
  for (const w of wins) {
    let hidden = false; try { hidden = w.isHidden() === true; } catch (e) {}
    if (!hidden) testV(w, false);
  }
  // 2) Seulement si rien au niveau des fenêtres : exploration légère des sous-vues.
  if (names.length === 0) {
    let count = 0;
    function walk(v, depth) {
      if (depth > 5 || count > 150) return;
      count++;
      if (testV(v, true)) return;
      let subs = [];
      try { subs = v.subviews() || []; } catch (e) {}
      for (const s of subs) { try { walk(s, depth + 1); } catch (e) {} }
    }
    for (const w of wins) {
      let hidden = false; try { hidden = w.isHidden() === true; } catch (e) {}
      if (hidden) continue;
      walk(w, 0);
    }
  }
  return { names: names, hits: hits };
}
function startPolling() {
  log("Bloom: surveillance de la hiérarchie de vues - détecte l'arrivée de vues de notification.");
  let last = -1, reported = false;
  let lockSeen = -1, bannerSeen = -1;              // suivi des fenêtres du verrou et des bannières
  // 0.35 s : l'animation part quasi instantanément après la notification. Le scan est léger (profondeur 5, 150 vues max).
  every(0.35, () => {
    if (!P.enabled()) return false;
    if (!P.ignoreLock() && !isLocked()) { last = -1; return false; }
    if (hooked) return true;                       // un hook a marché : plus besoin de ça
    // Preuve terrain : tracer chaque changement d'état de SBCoverSheetWindow (verrou)
    // et SBBannerWindow (bannière). Le log 16 n'en montrait aucun pendant la notif.
    try {
      const wins = cls("UIApplication").sharedApplication().windows() || [];
      for (const w of wins) {
        let cn = ""; try { cn = String(w.class()); } catch (e) {}
        if (cn !== "SBCoverSheetWindow" && cn !== "SBBannerWindow") continue;
        let h = 0; try { h = w.isHidden() === true ? 0 : 1; } catch (e) {}
        if (cn === "SBCoverSheetWindow") {
          if (DEBUG && lockSeen >= 0 && h !== lockSeen) log("Bloom[winΔ]: SBCoverSheetWindow", h ? "VISIBLE" : "cachee");
          lockSeen = h;
        } else {
          if (bannerSeen >= 0 && h !== bannerSeen) {
            // Le log 17 prouve que la bannière apparaît bien à chaque notification :
            // c'est LE déclencheur fiable sur iOS 27 (hooks et NC introuvables).
            // 1.0.56 : une seule ligne par notification.
            if (h) { try { if (play(null)) log("Bloom: notification -> animation (bannière)."); } catch (e) {} }
          }
          bannerSeen = h;
        }
      }
    } catch (e) {}
    let res = { names: [], hits: [] };
    try { res = scanNotifViews(); } catch (e) { return false; }
    const n = res.names.length;
    if (!reported) { reported = true; if (DEBUG) log("Bloom: vues de notification à l'écran maintenant:", n, res.names.slice(0, 6).join(", ") || "(aucune)"); }
    if (last >= 0 && n > last) { try { if (play(null, res.hits[0] || null)) log("Bloom: notification -> animation (arbre de vues)."); } catch (e) {} }
    last = n;
    return false;
  });
}
// Déclencheur de secours : le compteur de notifications livrées, lu de façon synchrone.
// Marche même quand aucune bannière ne s'affiche (app au premier plan, notif dans le centre).
let ncInst = null, ncTried = false, lastDelivered = -1;
function ncCount() {
  if (!ncInst) {
    if (ncTried) return -1;
    ncTried = true;
    const c = cls("NCNotificationCenter");
    if (!c) { log("Bloom[nc]: NCNotificationCenter absente."); return -1; }
    for (const acc of ["defaultCenter", "sharedNotificationCenter", "notificationCenter"]) {
      try { const i = c[acc](); if (i) { ncInst = i; log("Bloom[nc]: singleton via", acc + "."); break; } } catch (e) {}
    }
    if (!ncInst) { log("Bloom[nc]: aucun singleton trouvé."); return -1; }
  }
  for (const sel of ["notifications", "allNotificationContents"]) {
    try { const l = ncInst[sel](); if (l) return l.count(); } catch (e) {}
  }
  return -1;
}
function startNCWatch() {
  every(0.75, () => {
    if (!P.enabled()) return false;
    let n = -1; try { n = ncCount(); } catch (e) {}
    if (n < 0) return false;
    if (lastDelivered >= 0 && n > lastDelivered) {
      try { if (play(null)) log("Bloom: notification -> animation (compteur NC)."); } catch (e) {}
    }
    lastDelivered = n;
    return false;
  });
}

// Photo complete des fenetres : classe, niveau, taille, visible ou non, key window.
// Sans ça, on choisit la fenêtre de l'animation a l'aveugle.
function dumpWindows() {
  const lines = [];
  try {
    const wins = cls("UIApplication").sharedApplication().windows() || [];
    for (const w of wins) {
      let cn = "?"; try { cn = String(w.class()); } catch (e) {}
      let b = null; try { b = w.bounds(); } catch (e) {}
      let lvl = 0; try { lvl = w.windowLevel(); } catch (e) {}
      let hid = "?"; try { hid = w.isHidden() === true ? "cachee" : "VISIBLE"; } catch (e) {}
      let al = 1; try { al = w.alpha(); } catch (e) {}
      let key = ""; try { if (w.isKeyWindow() === true) key = " [KEY]"; } catch (e) {}
      lines.push(cn + key + " " + hid + " alpha=" + (Math.round(al * 100) / 100) +
                 " lvl=" + Math.round(lvl) + " " + (b ? Math.round(b[2]) + "x" + Math.round(b[3]) : "?"));
      if (lines.length >= 40) break;
    }
  } catch (e) {}
  log("Bloom[win]: " + lines.length + " fenetres:");
  for (const l of lines) log("Bloom[win]:", l);
}

// ---------- démarrage ----------
log("Bloom (façon Bloom) prêt sur", device.model, "- iOS", device.system);
probe();
after(3, probe);
// Diagnostic : la détection d'écran verrouillé fonctionne-t-elle sur iOS 27 ?
after(10, () => {
  let l = false; try { l = isLocked(); } catch (e) {}
  log("Bloom: diagnostic verrou -> verrouillé:", l, "| sélecteur:", lockSel || "AUCUN TROUVÉ");
});
after(4, watchLockedForDump);
after(6, tryHooks);
after(12, dumpWindows);
after(15, tryHooks);
// Pas d'animation au démarrage : seulement sur les notifications. Le mode TEST
// (réglage "ignorer le verrou") reste : l'activer joue quand même une démo.
after(16, () => { if (!hooked) startPolling(); startNCWatch(); });   // démarre tôt : sans hook sur iOS 27, c'est lui qui déclenche
// Hook postNotificationName désactivé (trop chaud, suspect de respring) :
// after(2, discoverNotifications);

onSwitch(on => {
  if (!on) {
    fx = []; stayMode = false; blackoutUntil = 0; dimAlpha = 0;
    if (stopTick) { const s = stopTick; stopTick = null; s(); }
    if (dim) { try { dim.setAlpha_(0); dim.setHidden_(true); fxView.setHidden_(true); } catch (e) {} }
  } else {
    if (dim) { try { dim.setHidden_(false); fxView.setHidden_(false); } catch (e) {} }
    tryHooks();
  }
});
// Les réglages sont relus à chaque animation. Quand le mode TEST s'active, on joue tout de suite
// une animation : si elle s'affiche, le moteur fonctionne et seul le déclencheur reste à trouver.
onPrefs(() => {
  try {
    if (P.ignoreLock()) { log("Bloom: TEST activé -> démonstration (animation seule, carrés retirés en 1.0.55)."); play(null); }
  } catch (e) {}
});