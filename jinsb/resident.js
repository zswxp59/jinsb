// resident.js - the script engine that lives inside the target (SpringBoard, or an app), see Resident.m.
//
// It gives a script tweak the same functions as Script.m (cls, hook, always, filter, views, after, every, pref, ...), but no
// code of jinsb takes part: the JavaScriptCore of the target runs it, and it reaches Objective-C through objects of iOS alone.
//   JavaScript -> Objective-C   NSInvocation, shown to JavaScript by Resident.m. Arguments and results pass through a piece of
//                               memory that both sides see (mem), so that all 64 bits of a value arrive. An address is never
//                               a number of JavaScript: in SpringBoard it has a tag in its upper bits (memory tagging, iPhone 17
//                               and later), and a number is exact for 53 bits only.
//   JavaScript -> C             dlsym() and -[NSInvocation invokeUsingIMP:].
//   Objective-C -> JavaScript   TMLBlock (TouchML, a private framework of iOS) makes a block out of a JavaScript function.
//                               A hooked method gets code that packs its call into an NSInvocation and hands that to such a
//                               block. There are two ways to it, see "the router" below.
//
// This file runs twice, in two virtual machines of JavaScriptCore:
//   the router    is asked for each call of a hooked method, on whatever thread it comes. It only decides, and returns a
//                 prepared list of calls; iOS carries that out after JavaScript has been left. Nothing foreign runs inside.
//   the scripts   are the tweaks. Their hooks, timers and settings run on the main thread, and no other thread ever enters.
// Why two: JavaScriptCore lets go of its lock while JavaScript calls something native, and takes it back in the reverse order
// alone. In one machine a thread that is just coming back would wait for a script of the main thread to finish - and that
// script may be waiting for this very thread.
//
// Two rules of JavaScriptCore shape the rest:
//  * It puts an autorelease pool around every call out of JavaScript. An object that comes back would be gone before the script
//    has seen it: an invocation that was told to retainArguments keeps its result too.
//  * An Objective-C exception must not reach its frames: that would end the target.
(function (G) {
'use strict';
const { NSInvocation: Inv, NSMethodSignature: Sig, TMLBlock: Blk } = G, ROUTER = G.__role === 'router', mem = G.__memory, BASE = G.__address, NOTE = mem.byteLength - 0x4000, SIZE = NOTE;      // (the last page is the record of the last call, see note())
const u64 = new BigUint64Array(mem), bytes = new Uint8Array(mem), view = new DataView(mem), DLSYM = u64[0], INVOKE = u64[1], OTHER = u64[2], A = at => BigInt(BASE + at), BLOCKS = new Set();
const lines = [], say = (who, s) => { lines.push('[JS ' + who + '] ' + s); if (lines.length > 400) lines.shift(); };

// ---------------- memory: a slot of 1 KB for each call, what belongs to it, and names that stay ----------------
const SLOT = 1024, SLOTS = ROUTER ? 64 : 256, GUARDS = 64 + SLOT * SLOTS, GUARD = 1024, CELLS = GUARDS + (ROUTER ? 0 : GUARD * SLOTS), CELL = 3072, ENTRIES = ROUTER ? 256 : 0, STRINGS = CELLS + CELL * ENTRIES;
const free = [], guards = []; let slots = 0, growing = false, guarded = false, top = STRINGS;
function grow() {                                // 32 more slots; they are made while a few are left
  if (growing || slots >= SLOTS) return; growing = true; try { for (let i = 0; i < 32 && slots < SLOTS; i++) { if (guarded) guards[slots] = makeGuard(slots); free.push(64 + slots++ * SLOT); } } finally { growing = false; }
}
const take = () => { if (free.length < 8) grow(); if (!free.length) throw new Error('too many calls at once'); return free.pop(); }, give = s => { free.push(s); };
const interned = new Map();
function intern(text) {                          // the address of a C string that stays
  let a = interned.get(text); if (a) return a;
  const utf8 = unescape(encodeURIComponent(text)), n = utf8.length + 1; if (top + n > SIZE) throw new Error('no memory for more names');
  for (let i = 0; i < n - 1; i++) bytes[top + i] = utf8.charCodeAt(i); bytes[top + n - 1] = 0; a = A(top); top += n; interned.set(text, a); return a;
}

// ---------------- C functions ----------------
const signatures = new Map(), signature = types => { let s = signatures.get(types); if (!s) signatures.set(types, s = Sig.signatureWithObjCTypes(Number(intern(types)))); return s; };
const RAW = signature('QQQQQQQQQ'), RAWOBJ = signature('@QQQQQQQQ'), SEND = signature('v@:^v'), PLAIN = signature('v@:');
let INV = 0, RAISED = 0;                         // offsets of _inv and _exception in NSInvocationOperation
function raised(at) {                            // what was caught becomes an error of JavaScript
  const e = u64[(at + RAISED) >> 3]; if (!e) return; u64[(at + RAISED) >> 3] = 0n; let what = 'an exception';
  try { what = objectOf(mo(e, 'name')) + ': ' + objectOf(mo(e, 'reason')); } catch (x) { } C('objc_release', e); throw new Error(what);
}
function invoke(inv, s) {                        // [inv invoke]; the caller holds slot s
  const g = guards[(s - 64) / SLOT]; if (!g) { inv.invoke(); return; } g.get.setTarget(inv); g.get.getArgumentAtIndex(BASE + g.at + INV, 0); g.run.invoke(); raised(g.at);
}
function invokeIMP(inv, imp, s, object) {        // imp with the arguments of inv, the result goes into inv; uses the last 16 bytes of the slot. object: the result is an object, and comes back retained
  const g = guards[(s - 64) / SLOT], at = s + SLOT - 16; u64[(at >> 3) + 1] = imp;
  if (g) { g.how.setTarget(inv); g.how.setArgumentAtIndex(BASE + at + 8, 2); const out = (g.at + OUT) >> 3; if (!object) { g.runIMP.invoke(); raised(g.at + 512); return 0n; }
    u64[out] = 0n; g.fetch.setTarget(inv); g.runObject.invoke(); const r = u64[out]; try { raised(g.at + 512); } catch (e) { if (r) C('objc_release', r); throw e; } return r; }
  const o = Inv.invocationWithMethodSignature(SEND); o.setTarget(inv); u64[at >> 3] = INVOKE; o.setArgumentAtIndex(BASE + at, 1); o.setArgumentAtIndex(BASE + at + 8, 2); o.invoke(); return 0n;
}
// An invocation without a target is not carried out: a first argument of 0 is not possible here.
function call(fn, args, keepsObject) {           // up to 8 whole-number arguments -> BigInt, or the invocation that keeps the object
  const s = take(); try {
    const inv = Inv.invocationWithMethodSignature(keepsObject ? RAWOBJ : RAW), w = s >> 3; if (!args.length) args = [1n]; if (!args[0]) throw new Error('first argument 0');
    for (let i = 0; i < args.length; i++) { u64[w + i] = args[i]; inv.setArgumentAtIndex(BASE + s + 8 * i, i); }
    if (keepsObject) inv.retainArguments(); invokeIMP(inv, fn, s); inv.getReturnValue(BASE + s + 64); return keepsObject ? { inv, p: u64[w + 8] } : u64[w + 8];
  } finally { give(s); }
}
const functions = new Map(), F = name => { let f = functions.get(name); if (f === undefined) functions.set(name, f = call(DLSYM, [0xfffffffffffffffen, intern(name)])); if (!f) throw new Error('no function ' + name); return f; };
const C = (name, ...args) => call(F(name), args);
const selectors = new Map(), names = new Map();
const SEL = name => { let s = selectors.get(name); if (!s) { selectors.set(name, s = C('sel_registerName', intern(name))); names.set(s, name); } return s; };
const m = (p, sel, ...args) => call(F('objc_msgSend'), [p, SEL(sel), ...args]);            // a message with plain values
const mo = (p, sel, ...args) => call(F('objc_msgSend'), [p, SEL(sel), ...args], true);     // the same for an object: { p, inv }, alive as long as that is held

// ---------------- prepared calls: iOS carries out a list of them without coming back here in between ----------------
const uses = new WeakMap();                      // an invocation does not keep what it is given: this does
function prepared(types, ...values) {            // an invocation with these arguments: a BigInt, an object, or null = comes later
  const inv = Inv.invocationWithMethodSignature(signature(types)), s = take(); try { values.forEach((v, i) => { if (v === null) return; u64[s >> 3] = typeof v === 'bigint' ? v : keep(v).p; inv.setArgumentAtIndex(BASE + s, i); }); } finally { give(s); }
  uses.set(inv, values.filter(v => typeof v === 'object' && v)); return inv;
}
function list(items) { const k = keep(items), r = prepared('v@::', k.p, SEL('makeObjectsPerformSelector:'), SEL('invoke')); uses.set(r, [k, items]); return r; }
function cfunction(fn, ...args) { const raw = prepared('QQQQQQQQQ', ...args); return { raw, run: prepared('v@:^v', raw, INVOKE, fn) }; }
const SETARG = 'v@:^vq', setter = (inv, from, index) => prepared(SETARG, inv, SEL('setArgument:atIndex:'), A(from), BigInt(index)), result = (inv, to) => prepared('v@:^v', inv, SEL('getReturnValue:'), A(to));

// -[NSInvocationOperation main] invokes its invocation inside a @try and keeps what was raised. Each slot has two such objects:
// for a prepared invocation, and for a function with the arguments of one. They lie in our memory, so their fields are read
// and set from here.
const OUT = 480; let OPERATION = 0n, PERFORM = 0n;                // PERFORM: -[NSInvocation invokeUsingIMP:] itself (the class of captured calls has switched it off for itself)
function operationAt(at, inner) {                // such an object at mem[at], for this invocation
  bytes.fill(0, at, at + 512); if (C('objc_constructInstance', OPERATION, A(at)) !== A(at)) throw new Error('no operation');
  const main = prepared('v@:', A(at), SEL('main')); if (inner) { const get = Inv.invocationWithMethodSignature(PLAIN); get.setTarget(inner); get.getArgumentAtIndex(BASE + at + INV, 0); uses.set(main, [inner]); } return main;
}
function makeGuard(n) {
  const at = GUARDS + n * GUARD, how = prepared('QQQQQQQQQ', null, INVOKE, null), imp = prepared('v@:^v', how, INVOKE, PERFORM), run = operationAt(at, null), runIMP = operationAt(at + 512, imp);
  const fetch = prepared('v@:^v', null, SEL('getReturnValue:'), A(at + OUT)), retain = cfunction(F('objc_retain'), null), runObject = list([runIMP, fetch, setter(retain.raw, at + OUT, 0), retain.run]);       // (the autorelease pool around the call would take the result away)
  return { at, how, get: Inv.invocationWithMethodSignature(PLAIN), run, runIMP, fetch, runObject };
}
function operations() {
  const c = CLASS('NSInvocationOperation'), field = n => { const v = C('class_getInstanceVariable', c, intern(n)); return v ? Number(C('ivar_getOffset', v)) : 0; }, i = field('_inv'), e = field('_exception');
  if (!i || !e || Number(C('class_getInstanceSize', c)) > 512 || (i | e) & 7) throw new Error('NSInvocationOperation is not as expected');
  INV = i; RAISED = e; OPERATION = c; PERFORM = C('class_getMethodImplementation', CLASS('NSInvocation'), INVOKE);
}
function guardSetup() { operations(); const all = []; for (let n = 0; n < slots; n++) all.push(makeGuard(n)); guards.push(...all); guarded = true; }

// ---------------- objects ----------------
// Three forms: the address (BigInt), what JavaScriptCore makes of an object ("native": strings, numbers, arrays and
// dictionaries are copied, the rest is a handle), and what a script holds (a Proxy around the handle).
const HANDLE = Symbol('handle'), REF = Symbol('reference'), wrapped = new WeakMap();
function nativeAt(p) { if (!p) return null; const s = take(); try { const t = Inv.invocationWithMethodSignature(PLAIN); u64[s >> 3] = p; t.setArgumentAtIndex(BASE + s, 0); return t.target(); } finally { give(s); } }
function objectOf(k) { const o = nativeAt(k.p); if (k.inv === null) throw new Error(); return o; }       // (k is held until o is there)
function keep(native) {                          // { p, inv }: the object of a native value, alive as long as inv
  if (native === null || native === undefined) return { p: 0n }; const s = take();
  try { const t = Inv.invocationWithMethodSignature(PLAIN); t.retainArguments(); t.setTarget(native); t.getArgumentAtIndex(BASE + s, 0); return { p: u64[s >> 3], inv: t }; } finally { give(s); }
}
class Pointer { constructor(p) { this.p = p; } toString() { return '0x' + this.p.toString(16); } }      // no object (CGColor, ...): JavaScript's numbers have 53 bits
const plain = v => v === null || v === undefined || typeof v === 'string' || typeof v === 'number' || typeof v === 'boolean';
const proxy = (own, send, title) => new Proxy({}, { set() { return false; }, has(t, k) { return k in own; }, get(t, k) {
  if (k in own) return own[k]; if (k === 'call') return (s, ...a) => send(s, a); if (k === 'toString' || k === Symbol.toPrimitive) return title; if (typeof k !== 'string' || k === 'then' || k === 'toJSON') return undefined; return (...a) => send(k, a); } });
const kindOf = x => x && (x[HANDLE] !== undefined || x[REF] || x instanceof Pointer);       // an object of Objective-C, as a script holds it
function wrap(v) {                               // native -> script
  if (plain(v)) return v === undefined ? null : v; if (Array.isArray(v)) return v.map(wrap); if (v instanceof Date) return v;
  let w = wrapped.get(v); if (w) return w;
  if (typeof v === 'object' && Object.getPrototypeOf(v) === Object.prototype) {       // a dictionary, copied - or an object: JavaScriptCore shows one of NSObject, or of a class "_..." right below that, with the prototype all objects have
    const keys = Object.keys(v); let copy = keys.length > 0; if (!copy) { const k = keep(v); copy = superclasses(classOf(k.p)).includes(CLASS('NSDictionary')); if (k.inv === null) copy = false; } if (copy) { const d = {}; for (const k of keys) d[k] = wrap(v[k]); return d; }
  }
  wrapped.set(v, w = proxy({ [HANDLE]: v, __h: v }, (s, a) => sendTo(keep(v), s, a), () => String(sendTo(keep(v), 'description', [])))); return w;
}
// Lists and dictionaries are copies: whether a script has changed one shows only in comparison with a copy of the copy
const isRecord = v => typeof v === 'object' && v !== null && !Array.isArray(v) && !kindOf(v) && Object.getPrototypeOf(v) === Object.prototype;
const snapshot = v => Array.isArray(v) ? v.map(snapshot) : isRecord(v) ? Object.fromEntries(Object.entries(v).map(([k, x]) => [k, snapshot(x)])) : v;
const equal = (a, b) => a === b || (Array.isArray(a) ? Array.isArray(b) && a.length === b.length && a.every((x, i) => equal(x, b[i])) : isRecord(a) && isRecord(b) && Object.keys(a).length === Object.keys(b).length && Object.keys(a).every(k => k in b && equal(a[k], b[k])));
const unchanged = (v, was, shot) => v === was && (plain(v) || kindOf(v) || equal(v, shot));        // then what is there stays: with all its bits, and as the object it is
// Two sorts of objects JavaScriptCore must not look at; a script holds { p, inv }: a class (one whose name begins with "_" would
// become the class above it, NSObject JavaScript's own Object), and what +alloc returned (a dictionary that is none yet, for
// example: its keys would be counted).
const reference = (k, title) => proxy({ [REF]: k }, (s, a) => sendTo(k, s, a), title), classHandles = new Map();
const classHandle = p => { let h = classHandles.get(p); if (!h) classHandles.set(p, h = reference({ p }, () => text(C('class_getName', p)))); return h; };
const isClass = p => (C('object_isClass', p) & 0xffn) !== 0n;
function unwrap(v) {                             // script -> native
  if (plain(v)) return v; const h = v[HANDLE]; if (h !== undefined) return h; if (v[REF]) return nativeAt(v[REF].p);
  if (v instanceof Pointer) return nativeAt(v.p); if (Array.isArray(v)) return v.map(unwrap); if (v instanceof Date) return v;
  const d = {}; for (const k of Object.keys(v)) d[k] = unwrap(v[k]); return d;
}
// An object as itself: JavaScriptCore would copy a string, an array or a dictionary, and whoever gets it would have another one
let context = 0n, copied = null; const special = new Map();
function exact(p) {
  if (!p) return undefined; if (!context) return nativeAt(p); const c = classOf(p); let s = special.get(c);
  if (s === undefined) { if (!copied) copied = ['NSString', 'NSNumber', 'NSArray', 'NSDictionary', 'NSDate', 'NSNull', 'NSBlock', 'JSValue', 'JSManagedValue'].map(CLASS).filter(k => k); special.set(c, s = superclasses(c).some(k => copied.includes(k))); }
  return s ? objectOf(mo(context, 'wrapperForObjCObject:', p)) : nativeAt(p);
}

// ---------------- values by Objective-C type ----------------
const SIZES = { c: 1, C: 1, B: 1, s: 2, S: 2, i: 4, I: 4, l: 4, L: 4, f: 4, q: 8, Q: 8, d: 8 }, QUALIFIERS = 'rnNoORVAj';
const skip = (t, i) => { while (i < t.length && QUALIFIERS.includes(t[i])) i++; return i; };
function end(t, i) {                             // the index after the type that starts at i
  i = skip(t, i); const c = t[i++];
  if (c === '{' || c === '(' || c === '[') { const close = { '{': '}', '(': ')', '[': ']' }[c]; let n = 1; while (n && i < t.length) { if (t[i] === '"') i = t.indexOf('"', i + 1); else if (t[i] === c) n++; else if (t[i] === close) n--; i++; } return i; }
  if (c === '^') return end(t, i);
  if (c === '@') { if (t[i] === '?') { i++; if (t[i] === '<') { let n = 1; i++; while (n && i < t.length) { if (t[i] === '<') n++; else if (t[i] === '>') n--; i++; } } } else if (t[i] === '"') i = t.indexOf('"', i + 1) + 1; }
  if (c === 'b') while (t[i] >= '0' && t[i] <= '9') i++;
  return i;
}
const parsed = new Map();
function types(encoding) {                       // "v24@0:8@16" -> ["v", "@", ":", "@"]
  let r = parsed.get(encoding); if (r) return r; r = []; let i = 0;
  while (i < encoding.length) { const from = skip(encoding, i), to = end(encoding, i); r.push(encoding.slice(from, to)); i = to; while (i < encoding.length && (encoding[i] >= '0' && encoding[i] <= '9' || encoding[i] === '-' || encoding[i] === '+')) i++; }
  parsed.set(encoding, r); return r;
}
function fields(t, base, out) {                  // the numbers of a struct, in order: [type, offset]; returns { size, align } or null
  if (t[0] !== '{') { const n = SIZES[t[0]]; if (!n) return null; out.push([t[0], base]); return { size: n, align: n }; }
  let i = t.indexOf('=') + 1, off = 0, align = 1; if (!i) return null;
  while (i < t.length - 1) { if (t[i] === '"') { i = t.indexOf('"', i + 1) + 1; continue; }
    const to = end(t, i), part = t.slice(skip(t, i), to), probe = fields(part, 0, []); if (!probe) return null;
    off = Math.ceil(off / probe.align) * probe.align; fields(part, base + off, out); off += probe.size; align = Math.max(align, probe.align); i = to; }
  return { size: Math.ceil(off / align) * align, align };
}
const read = (t, at) => { switch (t) { case 'c': return view.getInt8(at); case 'C': return bytes[at]; case 'B': return bytes[at] !== 0; case 's': return view.getInt16(at, true); case 'S': return view.getUint16(at, true); case 'i': case 'l': return view.getInt32(at, true);
  case 'I': case 'L': return view.getUint32(at, true); case 'q': return Number(view.getBigInt64(at, true)); case 'Q': return Number(view.getBigUint64(at, true)); case 'f': return view.getFloat32(at, true); case 'd': return view.getFloat64(at, true); } };
// A number of JavaScript is exact up to 2^53. NSNotFound (2^63 - 1) reads as 2^63 and has to go back as what it was.
const LAST = 0x7fffffffffffffffn, whole = (n, unsigned) => { if (Number.isNaN(n)) return 0n; if (n === 2 ** 63) return LAST; if (n >= 2 ** 64) return unsigned ? 0xffffffffffffffffn : LAST; if (n > 2 ** 63) return unsigned ? BigInt(n) : LAST; if (n <= -(2 ** 63)) return -LAST - 1n; return BigInt(Math.trunc(n)); };
const write = (t, at, v) => { const n = Number(v); switch (t) { case 'c': view.setInt8(at, n); break; case 'C': bytes[at] = n; break; case 'B': bytes[at] = v ? 1 : 0; break; case 's': view.setInt16(at, n, true); break; case 'S': view.setUint16(at, n, true); break; case 'i': case 'l': view.setInt32(at, n, true); break;
  case 'I': case 'L': view.setUint32(at, n, true); break; case 'q': view.setBigInt64(at, whole(n, false), true); break; case 'Q': view.setBigUint64(at, BigInt.asUintN(64, whole(n, true)), true); break; case 'f': view.setFloat32(at, n, true); break; case 'd': view.setFloat64(at, n, true); break; } };
function toScript(t, at) {                       // one value of type t at mem[at]
  switch (t[0]) {
    case 'v': return undefined; case '#': { const p = u64[at >> 3]; return p ? classHandle(p) : null; }
    case '@': { const p = u64[at >> 3], v = nativeAt(p); return typeof v === 'function' && isClass(p) ? classHandle(p) : v instanceof Date ? wrap(exact(p)) : wrap(v); }
    case ':': { const p = u64[at >> 3]; return p ? nameOf(p) : null; }
    case '*': return text(u64[at >> 3]);
    case '^': case '?': { const p = u64[at >> 3]; return p < 9007199254740992n ? Number(p) : new Pointer(p); }
    case '{': { const f = []; return fields(t, 0, f) && f.length <= 32 ? f.map(([k, o]) => Number(read(k, at + o))) : null; }
    default: return t[0] in SIZES ? read(t[0], at) : null;
  }
}
function cstring(v, held) {                      // a C string for one call
  const k = keep(String(v)), n = m(k.p, 'lengthOfBytesUsingEncoding:', 4n) + 1n, p = C('malloc', n); m(k.p, 'getCString:maxLength:encoding:', p, n, 4n); held.push({ p, inv: k.inv, free: p }); return p;
}
const letGo = held => { for (const k of held) if (k.free) { C('free', k.free); k.free = 0n; } };
function fromScript(v, t, at, held) {            // script value -> mem[at] (32 bytes are clear); false = it does not fit
  switch (t[0]) {
    case 'v': return true;
    case '#': if (typeof v === 'string') { u64[at >> 3] = CLASS(v); return true; }
    case '@': { if (v instanceof Pointer) { u64[at >> 3] = v.p; return true; } if (!plain(v) && v[REF]) { u64[at >> 3] = v[REF].p; held.push(v[REF]); return true; }
      if (t[1] === '?' && v !== null && v !== undefined && v[HANDLE] === undefined) return false; const k = keep(unwrap(v)); held.push(k); u64[at >> 3] = k.p; return true; }       // (a block cannot come from a script)
    case ':': u64[at >> 3] = typeof v === 'string' ? SEL(v) : 0n; return true;
    case '*': u64[at >> 3] = v === null || v === undefined ? 0n : cstring(v, held); return true;
    case '^': case '?': u64[at >> 3] = v instanceof Pointer ? v.p : typeof v === 'number' ? whole(v, true) : 0n; return true;
    case '{': { const f = []; if (!Array.isArray(v) || !fields(t, 0, f) || f.length > 32) return false; f.forEach(([k, o], i) => write(k, at + o, v[i] || 0)); return true; }
    default: if (!(t[0] in SIZES)) return false; write(t[0], at, v); return true;
  }
}
const clear = (at, n) => bytes.fill(0, at, at + n), room = t => { if (t[0] !== '{') return 16; const f = fields(t, 0, []); return f ? f.size : 0; };

// ---------------- messages ----------------
const text = p => p ? objectOf(mo(CLASS('NSString'), 'stringWithUTF8String:', p)) : null;
const nameOf = sel => { let n = names.get(sel); if (!n) { n = text(C('sel_getName', sel)); names.set(sel, n); selectors.set(n, sel); } return n; };
const classes = new Map(), CLASS = name => { let c = classes.get(name); if (!c) { c = C('objc_getClass', intern(name)); if (c) classes.set(name, c); } return c; };
const classOf = p => C('object_getClass', p), chains = new Map();
const superclasses = c => { let l = chains.get(c); if (!l) { l = []; for (let k = c; k; k = C('class_getSuperclass', k)) l.push(k); chains.set(c, l); } return l; };       // the class itself first
// What sort of result a method name promises (as ARC reads it): 1 = the caller owns it, 2 = init, which also takes its receiver
function family(sel) { const n = sel.replace(/^_+/, ''); for (const [w, f] of [['alloc', 1], ['new', 1], ['copy', 1], ['mutableCopy', 1], ['init', 2]]) if (n.startsWith(w) && !/[a-z]/.test(n[w.length] || '')) return f; return 0; }
const known = new Map();                         // class + selector -> the types of the method (that there is none is not remembered: it can come)
function methodTypes(p, sel) {
  const key = classOf(p) + ':' + sel; let t = known.get(key); if (t) return t; const k = mo(p, 'methodSignatureForSelector:', SEL(sel)); if (!k.p) return null;
  known.set(key, t = { sig: objectOf(k), list: types(objectOf(mo(k.p, '_typeString'))) }); return t;
}
const responds = (p, sel) => methodTypes(p, sel) !== null;
// "_" stands for ":", but names have underscores of their own: exactly as many as there are arguments become colons (Script.m)
function selectorFor(p, name, n) {
  if (name.includes(':') || !n || !name.endsWith('_')) return name;
  const lead = name.length - name.replace(/^_+/, '').length, inner = []; for (let i = lead; i + 1 < name.length; i++) if (name[i] === '_') inner.push(i);
  const work = name.slice(0, -1) + ':'; if (inner.length < n - 1) return work;
  const put = (w, i) => w.slice(0, i) + ':' + w.slice(i + 1), pick = (w, from, left) => { if (!left) return responds(p, w) ? w : null; for (let i = from; i + left <= inner.length; i++) { const hit = pick(put(w, inner[i]), i + 1, left - 1); if (hit) return hit; } return null; };
  return pick(work, 0, n - 1) || work;
}
const chosen = new Map();
// Which tweak sends which message, for the case that SpringBoard ends during it: the last page of the memory is a file that
// jinsb reads later (LastCall.h: busy, pid, boot, who at 16, what at 120).
let running = '', noted = null;                  // the tweak whose code runs; what stands in the record
const write8 = (at, s, n) => { const e = Math.min(s.length, n - 1); for (let i = 0; i < e; i++) bytes[at + i] = s.charCodeAt(i) & 127; bytes[at + e] = 0; };
function note(now) { const was = noted; noted = now; view.setUint32(NOTE, 0, true); if (now) { write8(NOTE + 16, now[0], 104); write8(NOTE + 120, now[1], 136); view.setUint32(NOTE, 1, true); } return was; }
const within = (tweak, fn) => { const was = running; running = tweak.id; try { return fn(); } finally { running = was; } };
function sendTo(self, name, args) {              // self: { p, inv }
  const key = classOf(self.p) + ' ' + args.length + ' ' + name; let sel = chosen.get(key) || selectorFor(self.p, name, args.length);
  const t = methodTypes(self.p, sel); if (!t) throw new Error('no method ' + sel); chosen.set(key, sel); if (t.list.length - 3 !== args.length) throw new Error(sel + ' takes ' + (t.list.length - 3) + ' argument(s), ' + args.length + ' given');
  const s = take(), held = []; try {
    const inv = Inv.invocationWithMethodSignature(t.sig), ret = t.list[0], fam = family(sel); u64[s >> 3] = self.p; inv.setArgumentAtIndex(BASE + s, 0); u64[s >> 3] = SEL(sel); inv.setArgumentAtIndex(BASE + s, 1);
    for (let i = 0; i < args.length; i++) { const at = s + 16, type = t.list[i + 3], n = room(type); if (!n || n > 512) throw new Error(sel + ': type ' + type); clear(at, n); if (!fromScript(args[i], type, at, held)) throw new Error(sel + ': argument ' + (i + 1) + ' (type ' + type + ') cannot be given from a script'); inv.setArgumentAtIndex(BASE + at, i + 2); }
    if (ret[0] === '@' || ret[0] === '#') { if (fam === 2) C('objc_retain', self.p); inv.retainArguments(); }      // (init takes its receiver)
    if (running) { const was = note([running, sel]); try { invoke(inv, s); } finally { note(was); } } else invoke(inv, s);
    if (ret[0] === 'v') return undefined; const n = room(ret); if (!n || n > 512) return null; clear(s, n); inv.getReturnValue(BASE + s);
    const own = fam && ret[0] === '@' ? u64[s >> 3] : 0n, r = own && (sel === 'alloc' || sel === 'allocWithZone:') ? reference({ p: own, inv }, () => '<an object without init>') : toScript(ret, s); if (own) C('objc_release', own); return r;
  } finally { give(s); letGo(held); }
}

// ---------------- both sides of a hook ----------------
const FORWARD = 'forwardInvocation:', block = (fn, encoding) => { const b = Blk.createBlockWithValueForJSFunctionArgumentsEncoding(fn, encoding), k = keep(b); if (!k.p) throw new Error('no block'); const r = { p: k.p, fn, b, k }; BLOCKS.add(r); return r; };       // (JavaScript has to hold the function. TMLBlock knows a few patterns: "@", "@@", "q@", ...)
function constant(one) {                         // a function of iOS that returns 0 or 1: works on every thread, and no script takes part
  const c = one ? classOf(CLASS('NSData')) : CLASS('NSObject'), imp = C('class_getMethodImplementation', c, SEL(one ? 'supportsSecureCoding' : 'isProxy')), s = take();
  try { clear(s, 16); C('memcpy', A(s), imp & 0x7fffffffffn, 12n); let at = s; if (view.getUint32(at, true) === 0xd503245f) at += 4; return view.getUint32(at, true) === (one ? 0x52800020 : 0x52800000) && view.getUint32(at + 4, true) === 0xd65f03c0 ? imp : 0n; } finally { give(s); }
}
grow(); const MAIN = C('pthread_self'), FWD = F('_objc_msgForward');        // (this runs on the main thread)

// ---------------- the router ----------------
// How a call gets here:
//  * capture: CoreFoundation makes a block that takes any call and passes it on as an NSInvocation
//    (__NSMakeSpecialForwardingCaptureBlock, which XPC replies are made of), and imp_implementationWithBlock makes the method's
//    code out of it. Each hooked method has its own. Such a block hands no result back but what the function it calls returns,
//    and TMLBlock returns an object: this is for methods that return nothing or an object, as most hooked ones do.
//  * forward: the method's code becomes _objc_msgForward, and the class's forwardInvocation: is a block of ours. This is for
//    numbers and structs. (If a subclass has a forwardInvocation: of its own and passes that very method on, the hook is not
//    asked for its objects.)
// And how it goes on: the router returns a "tail". TMLBlock autoreleases what it returns, when JavaScript is left. The tail is an
// NSInvocation whose class forwards -autorelease, and its -forwardInvocation: is the code of -[NSInvocation invoke]: that is when
// its list of calls runs. (TMLBlock goes on with what -autorelease returns: a forwarded call whose result nobody sets returns
// nil. iOS signs an invocation together with its class: each entry has a class of its own, which gets the two methods once its
// tails exist.) Where an object has to come back, another object is returned: an NSInvocationOperation around the captured call,
// whose -autorelease is the code of -result. That asks -isCancelled first, a block that returns the tail, and then hands back
// what the call has returned.
function router() {
  const cINV = 0, cSELF = 8, cSEL = 16, cTHREAD = 24, cDYING = 32, cCLASS = 40, cIMP = 48, cDONE = 56, cSCRIPT = 64, cOP = 72, cFIELD = 80, STAGE = 96, OP1 = 512, OP2 = 1024, OP3 = 1536, FILTERS = 3;       // offsets in a cell
  const records = new Map(), forwarding = new Map(), olds = new Map(), entries = [], busy = [], dead = [], results = new WeakMap(), code = (c, s) => C('class_getMethodImplementation', c, SEL(s)); let made = 0, forwardIMP = 0n, spared = 0;
  operations(); const invokeCode = code(CLASS('NSInvocation'), 'invoke'), newClass = (name, above, at) => { const c = C('objc_allocateClassPair', CLASS(above), intern(name + A(at).toString(16)), 0n); if (!c) throw new Error('no class ' + name); C('objc_registerClassPair', c); return c; }, add = (c, s, imp, t) => { if (!C('class_addMethod', c, SEL(s), imp, intern(t))) throw new Error('no method ' + s); };
  const RESULT = newClass('JinsbResult', 'NSInvocationOperation', 0), one = constant(true); if (!one) throw new Error('no constant'); F('__NSMakeSpecialForwardingCaptureBlock');
  add(RESULT, 'autorelease', code(OPERATION, 'result'), '@16@0:8'); add(RESULT, 'isFinished', one, 'B16@0:8'); add(RESULT, 'isCancelled', C('imp_implementationWithBlock', block(w => { const [x, p] = results.get(w); results.delete(w); C('objc_release', p); return x; }, '@').p), 'B16@0:8');       // (whoever sends -autorelease gives up a reference: here it goes)

  function makeEntry() {
    const c = CELLS + made++ * CELL, GET = SEL('getArgument:atIndex:'), SET = SEL('setArgument:atIndex:'), to = inv => setter(inv, c + cINV, 0);       // to: the call becomes the target of inv
    const arg = (what, cell, index) => prepared(SETARG, null, what, A(c + cell), index === null ? null : BigInt(index)), asked = (fn, cell) => { const f = cfunction(F(fn), null); return [setter(f.raw, c + cSELF, 0), f.run, result(f.raw, c + cell)]; };
    // in: who is called, on which thread, is the object going away
    const get = prepared('v@:', null, null), first = prepared(SETARG, get, GET, A(c + cINV), 0n), thread = cfunction(F('pthread_self'), 1n), common = [thread.run, result(thread.raw, c + cTHREAD), ...asked('_objc_rootIsDeallocating', cDYING)];
    const self1 = arg(GET, cSELF, 1), self0 = arg(SET, cSELF, 0), sel1 = arg(SET, cSEL, 1), readSelf = arg(GET, cSELF, 0), readSel = arg(GET, cSEL, 1);
    const e = { c, get, rec: null, passed: [], held: null, captured: list([first, to(self1), self1, to(self0), self0, to(sel1), sel1, ...common]), forwarded: list([first, to(readSelf), readSelf, to(readSel), readSel, ...common, ...asked('object_getClass', cCLASS)]) };
    // out: an exception of the original is kept until all is in order, and raised again then
    const guarded = (at, inner) => { const main = operationAt(at, inner), raise = prepared('v@:', null, SEL('raise')); return [main, setter(raise, at + RAISED, 0), raise]; }, done = cfunction(F('memset'), A(c + cDONE), 1n, 1n).run, kind = newClass('JinsbTail', 'NSInvocation', c);
    const tail = items => { const x = objectOf(mo(kind, 'invocationWithMethodSignature:', keep(signature('v@::')).p)), self = keep(x), k = keep(items), s = take(); C('objc_retain', self.p); try { [k.p, SEL('makeObjectsPerformSelector:'), SEL('invoke')].forEach((v, i) => { u64[s >> 3] = v; x.setArgumentAtIndex(BASE + s, i); }); } finally { give(s); } uses.set(x, [k, items]); return x; };       // (it is never given back)
    const how = cfunction(PERFORM, null, INVOKE, null), run = [setter(how.raw, c + cINV, 0), setter(how.raw, c + cIMP, 2), ...guarded(c + OP1, how.run), done], stages = [], stage = j => {       // an array argument goes through a filter; a condition that raises leaves it as it is
      const cell = STAGE + j * 32, test = cell + 8, index = cell + 16, fetch = arg(GET, cell, null), store = arg(SET, cell, null), sift = prepared('@@:@', null, SEL('filteredArrayUsingPredicate:'), null);       // (its result is autoreleased, in the pool of the thread that calls)
      const op = c + OP3 + j * 512, main = operationAt(op, sift), drop = cfunction(F('objc_release'), null);       // (not with -initWithInvocation:, see below: it would keep every list)
      return [to(fetch), setter(fetch, c + index, 3), fetch, setter(sift, c + cell, 0), setter(sift, c + test, 2), prepared('v@:^v', sift, SEL('setReturnValue:'), A(c + cell)), main, setter(drop.raw, op + RAISED, 0), drop.run, cfunction(F('memset'), A(op + RAISED), 0n, 8n).run, result(sift, c + cell), to(store), setter(store, c + index, 3), store]; };
    const looks = []; e.look = []; for (let j = 0; j < 4; j++) { const cell = STAGE + j * 32, g = arg(GET, cell, null), d = cfunction(F('_objc_rootIsDeallocating'), null); looks.push(to(g), setter(g, c + cell + 16, 3), g, setter(d.raw, c + cell, 0), d.run, result(d.raw, c + cell + 24)); e.look.push(list(looks.slice())); }
    e.tails = [tail(run)]; for (let j = 0; j < FILTERS; j++) { stages.push(...stage(j)); e.tails.push(tail([...stages, ...run])); }
    const call = prepared('v@?@', null, null); e.script = tail([setter(call, c + cSCRIPT, 0), setter(call, c + cINV, 1), call, done]);
    const other = prepared('QQQQQQQQQ', null, SEL(FORWARD), null), pass = prepared('v@:^v', other, INVOKE, null); e.other = tail([setter(other, c + cSELF, 0), setter(other, c + cINV, 2), setter(pass, c + cIMP, 2), ...guarded(c + OP2, pass), done]);
    const make = cfunction(F('class_createInstance'), OPERATION, 0n), empty = prepared('v@:', null, SEL('self')), emptyAt = keep(empty).p, init = prepared('v@:@', null, SEL('initWithInvocation:'), empty), field = cfunction(F('memcpy'), null, A(c + cINV), 8n), hold = cfunction(F('objc_retain'), null), become = cfunction(F('object_setClass'), null, RESULT), release = cfunction(F('objc_release'), null);
    // (-initWithInvocation: tells the invocation to retain its arguments, and the last release of a view must not come from here: it gets an empty one, which then makes room for the call)
    e.wrap = list([make.run, result(make.raw, c + cOP), setter(init, c + cOP, 0), init]); e.finish = list([setter(hold.raw, c + cINV, 0), hold.run, setter(field.raw, c + cFIELD, 0), field.run, cfunction(F('objc_release'), emptyAt).run, setter(become.raw, c + cOP, 0), become.run, setter(release.raw, c + cOP, 0), release.run]);
    add(kind, FORWARD, invokeCode, 'v24@0:8@16'); add(kind, 'autorelease', FWD, '@16@0:8'); return e;       // the very last step: from here on each autorelease runs it
  }
  const failed = e => u64[(e.c + OP1 + RAISED) >> 3] || u64[(e.c + OP2 + RAISED) >> 3];
  function revive(e) { for (const at of [OP1, OP2]) { const x = u64[(e.c + at + RAISED) >> 3]; u64[(e.c + at + RAISED) >> 3] = 0n; if (x) C('objc_release', x); } entries.push(e); }
  const back = thread => { for (let i = dead.length; i--;) if (u64[(dead[i].c + cTHREAD) >> 3] === thread) revive(dead.splice(i, 1)[0]); };
  function takeEntry() {                         // an entry is free again once its list is through; one that has raised something when its thread comes back here, or a while later (until then that may still be on the way out)
    for (let i = busy.length; i--;) { const e = busy[i]; if (bytes[e.c + cDONE]) { busy.splice(i, 1); entries.push(e); } else if (failed(e)) { busy.splice(i, 1); e.since = Date.now(); dead.push(e); } }
    if (dead.length && Date.now() - dead[0].since > 60000) revive(dead.shift());
    if (entries.length < 3 && made < ENTRIES) try { entries.push(makeEntry()); } catch (x) { say('engine', 'entry: ' + x); } return entries.pop();
  }
  function send(e, rec, x, object, passed = []) {
    e.rec = rec; e.passed = passed; bytes[e.c + cDONE] = 0; busy.push(e); if (!object) return x;
    u64[(e.c + cOP) >> 3] = 0n; e.wrap.invoke(); const p = u64[(e.c + cOP) >> 3], w = nativeAt(p); u64[(e.c + cFIELD) >> 3] = p + BigInt(INV); e.finish.invoke(); results.set(w, [x, p]); e.held = w; return w;
  }
  function native(e, rec) {                      // the original, after the filters
    const c = e.c, f = rec.filters; f.forEach(([index, test], j) => { u64[(c + STAGE + j * 32 + 8) >> 3] = test; u64[(c + STAGE + j * 32 + 16) >> 3] = index; }); u64[(c + cIMP) >> 3] = rec.imp; return e.tails[f.length];
  }
  const script = (e, rec) => { u64[(e.c + cSCRIPT) >> 3] = rec.script; return e.script; };
  function forScripts(e, rec) {                  // a script's function runs on the main thread alone, and never with an object that is being deallocated: JavaScript would hold on to it
    const c = e.c, o = rec.objects; if (!rec.script || u64[(c + cTHREAD) >> 3] !== MAIN || bytes[c + cDYING]) return false; if (!o.length) return true;
    o.forEach((index, j) => { u64[(c + STAGE + j * 32 + 16) >> 3] = index; }); e.look[o.length - 1].invoke(); return !o.some((_, j) => u64[(c + STAGE + j * 32) >> 3] && bytes[c + STAGE + j * 32 + 24]);
  }

  function captured(rec, inv) {                  // the call of a method with code of its own: the block's arguments are block, self, ...
    const e = takeEntry(); if (!e) return spare(rec, inv); const c = e.c;
    u64[(c + cSEL) >> 3] = rec.sel; e.get.setTarget(inv); e.captured.invoke();       // from here on inv holds self, _cmd, ...: what the original takes
    const thread = u64[(c + cTHREAD) >> 3]; if (dead.length) back(thread); return send(e, rec, forScripts(e, rec) ? script(e, rec) : native(e, rec), rec.object);
  }
  function spare(rec, inv) {                     // more than 256 calls inside each other: the original, from here
    if (!spared++) say('engine', 'too many calls at once'); const s = take(); try { inv.getArgumentAtIndex(BASE + s, 1); inv.setArgumentAtIndex(BASE + s, 0); u64[s >> 3] = rec.sel; inv.setArgumentAtIndex(BASE + s, 1); if (rec.object) inv.retainArguments();
      const how = cfunction(PERFORM, keep(inv).p, INVOKE, rec.imp); how.run.invoke(); if (!rec.object) return null; inv.getReturnValue(BASE + s); return nativeAt(u64[s >> 3]); } finally { give(s); }
  }
  // Forwarding only tells object and selector. The record that is meant: that of the nearest class with one - or, when that one
  // is running for this very object, the next one up ([super ...]). (A method that calls itself on self while a superclass is
  // hooked too looks the same from here.)
  function find(p, sel, chain, thread) {
    const running = busy.filter(e => !bytes[e.c + cDONE] && !failed(e) && u64[(e.c + cSELF) >> 3] === p && u64[(e.c + cSEL) >> 3] === sel && u64[(e.c + cTHREAD) >> 3] === thread).flatMap(e => [...e.passed, e.rec]);
    for (const c of chain) { const r = forwarding.get(c + ':' + sel); if (r && r.live && !running.includes(r)) return r; } const last = running.pop(); return last && last.imp !== FWD ? last : null;
  }
  const aliased = sel => { const n = /^rl_orig_\d+_(.+)$/.exec(nameOf(sel)); return n ? SEL(n[1]) : 0n; };       // a compiled tweak of jinsb hooked the method later: it calls what was there under a name of its own (Hook.m)
  const before = chain => { for (const c of chain) { const f = olds.get(c); if (f) return f; } return 0n; };       // the forwardInvocation: that was there before
  function forward(self, inv) {                  // -[self forwardInvocation:inv]
    const e = takeEntry(); if (!e) { if (!spared++) say('engine', 'too many calls at once'); return null; }
    const c = e.c; e.get.setTarget(inv); e.forwarded.invoke(); const p = u64[(c + cSELF) >> 3], thread = u64[(c + cTHREAD) >> 3], main = thread === MAIN && !bytes[c + cDYING], chain = superclasses(u64[(c + cCLASS) >> 3]), sel = u64[(c + cSEL) >> 3];
    if (dead.length) back(thread); let rec = find(p, sel, chain, thread); if (!rec) { const real = aliased(sel); if (real && (rec = find(p, real, chain, thread))) { u64[(c + cSEL) >> 3] = real; inv.setArgumentAtIndex(BASE + c + cSEL, 1); } }
    const passed = []; while (rec && !(main && rec.script) && !rec.filters.length && rec.imp === FWD) { passed.push(rec); rec = records.get(rec.parent); }       // (what is passed over counts as running)
    if (rec) return send(e, rec, forScripts(e, rec) ? script(e, rec) : native(e, rec), false, passed);
    const f = before(chain); if (!f) { entries.push(e); return null; } u64[(c + cIMP) >> 3] = f; return send(e, null, e.other, false);       // it is not for us
  }
  const api = {
    make(id, c, sel, t, name) {                  // the new code of a method -> "its address, the way, the old forwardInvocation:"
      const rec = { id, c, sel, name, object: t[0][0] === '@', imp: 0n, script: 0n, filters: [], parent: -1, live: false, objects: t.map((x, i) => i > 2 && x[0] === '@' && x[1] !== '?' ? BigInt(i - 1) : 0n).filter(i => i).slice(0, 4) }; records.set(id, rec); let imp = 0n;
      if ('v@'.includes(t[0][0])) { const b = block(inv => captured(rec, inv), '@'), k = C('__NSMakeSpecialForwardingCaptureBlock', intern([t[0], '^v', '^v', ...t.slice(3)].join('')), b.p); imp = k && C('imp_implementationWithBlock', k); if (imp) return imp + ' capture 0'; }       // self and _cmd are said to be plain pointers: nothing may retain them as the block's first two arguments
      forwarding.set(c + ':' + sel, rec); if (!forwardIMP) forwardIMP = C('imp_implementationWithBlock', block(forward, 'q@').p);
      if (!olds.has(c)) { const old = code(c, FORWARD); olds.set(c, old === forwardIMP ? 0n : old); C('class_replaceMethod', c, SEL(FORWARD), forwardIMP, intern('v24@0:8@16')); } return FWD + ' forward ' + before(superclasses(c));
    },
    set(id, imp, script, filters, parent, live) { const r = records.get(id); r.live = live === 1; r.imp = imp; r.filters = filters; r.script = script; r.parent = parent; return 'ok'; },
    log: () => ['log', ...lines.splice(0)].join('\n'), state: () => JSON.stringify({ entries: made, free: entries.length, busy: busy.length, dead: dead.length, slots, freeSlots: free.length, spared, records: records.size }),
  };
  for (let i = 0; i < 6; i++) entries.push(makeEntry()); if (entries.length < 6) throw new Error('no entries'); G.__jinsb = api; return 'ready';
}
if (ROUTER) return router();

// ---------------- hooks ----------------
// One record per class and selector: what iOS had there (imp), the layers hook() and filter() put over it, the constants of
// always(). Of the layers the last one is asked first, and its orig() goes on to the one below, down to the original.
const hooks = new Map(), other = OTHER, literal = v => typeof v === 'bigint' ? v + 'n' : Array.isArray(v) ? '[' + v.map(literal).join() + ']' : JSON.stringify(v);
function ask(what, ...args) {                    // a question to the router, answered with a text
  const line = keep('__jinsb.' + what + '(' + args.map(literal).join() + ')'), v = mo(other, 'evaluateScript:', line.p), r = v.p ? objectOf(mo(v.p, 'toString')) : null; if (!r || r === 'undefined' || !line.inv) { const e = mo(other, 'exception'); throw new Error('router: ' + what + ': ' + (e.p ? objectOf(mo(e.p, 'toString')) : 'no answer')); } return r;
}
const base = rec => rec.parent ? C('class_getMethodImplementation', rec.parent.c, rec.sel) : rec.imp;         // what runs below all layers: for a method that is only inherited, whatever the class above has now
const applicable = rec => rec.layers.filter(l => l.tweak.active && (l.fn || l.on));
function scripts(rec, inv) {                     // the router sends a call here: inv holds self, _cmd, ..., and takes the result
  const kept = [], s = take(); try { inv.getArgumentAtIndex(BASE + s, 0); const p = u64[s >> 3], layers = applicable(rec); layer(rec, layers, layers.length - 1, p, inv, s, kept); }
  catch (x) { say('engine', rec.name + ': ' + x); const n = rec.types[0][0] === 'v' ? 0 : room(rec.types[0]); if (n && n <= 512) { clear(s, n); inv.setReturnValue(BASE + s); } } finally { give(s); }      // the original has raised an exception that no script caught (or the engine has a bug): the caller gets nil
  return rec.types[0][0] === '@' ? kept : null;  // what is returned here lives until the caller of the method is done with the result
}
function original(rec, p, inv, s, kept) {
  const imp = base(rec); if (imp === FWD && !rec.capture && !rec.parent) { if (rec.other) { const k = keep(inv); call(rec.other, [p, SEL(FORWARD), k.p]); } return; }       // somebody else forwards this method
  if (rec.types[0][0] !== '@') { invokeIMP(inv, imp, s); return; } const r = invokeIMP(inv, imp, s, true); if (!r) return;
  const k = Inv.invocationWithMethodSignature(PLAIN); k.retainArguments(); u64[s >> 3] = r; k.setArgumentAtIndex(BASE + s, 0); C('objc_release', r); kept.push(k);       // (inv itself retains nothing: the router holds it, too, and lets go of it on any thread)
}
function layer(rec, layers, i, p, inv, s, kept) {
  if (i < 0) { original(rec, p, inv, s, kept); return; } const l = layers[i], below = () => layer(rec, layers, i - 1, p, inv, s, kept);
  if (l.fn) { runHook(rec, l, p, inv, s, kept, below); return; }
  inv.getArgumentAtIndex(BASE + s, l.arg + 2); const list = u64[s >> 3]; if (list) try { const k = mo(list, 'filteredArrayUsingPredicate:', l.test.p); kept.push(k.inv); u64[s >> 3] = k.p; inv.setArgumentAtIndex(BASE + s, l.arg + 2); } catch (e) { say(l.tweak.id, 'filter: ' + rec.name + ': ' + e); }
  below();
}
function runHook(rec, l, p, inv, s, kept, below) {
  const t = rec.types, ret = t[0], held = [], tweak = l.tweak, fam = ret[0] === '@' ? family(rec.name) : 0; let called = false, over = false, value, failed = false, gave, gaveShot; const args = [], shots = [], raw = [];
  const owned = () => { if (!fam || !called) return 0n; inv.getReturnValue(BASE + s + 16); return u64[(s + 16) >> 3]; };       // a result the caller will own: whoever replaces it gives it back
  const orig = (...given) => {
    if (over) throw new Error('orig() after the hook has returned');
    if (called) { raw.forEach((b, i) => { bytes.set(b, s + 16); inv.setArgumentAtIndex(BASE + s + 16, i - 1); }); if (fam === 2) C('objc_retain', p); }      // once more, with the arguments that came (init takes its receiver each time)
    for (let i = 0; i < given.length && i + 3 < t.length; i++) { if (unchanged(given[i], args[i], shots[i])) continue; const at = s + 16, n = room(t[i + 3]); if (!n || n > 512) throw new Error('orig: type ' + t[i + 3]); clear(at, n); if (!fromScript(given[i], t[i + 3], at, held)) throw new Error('orig: argument ' + (i + 1) + ' (type ' + t[i + 3] + ') cannot be given from a script'); inv.setArgumentAtIndex(BASE + at, i + 2); }
    const before = owned(); called = true; below(); if (before) C('objc_release', before); if (ret[0] === 'v') return undefined; const n = room(ret); if (!n || n > 512) return null; clear(s + 16, n); inv.getReturnValue(BASE + s + 16); gave = toScript(ret, s + 16); gaveShot = snapshot(gave); return gave;
  };
  try {
    for (let i = 3; i < t.length; i++) { const n = room(t[i]); if (!n || n > 512) { args.push(null); continue; } clear(s + 16, n); inv.getArgumentAtIndex(BASE + s + 16, i - 1); raw[i] = bytes.slice(s + 16, s + 16 + n); args.push(toScript(t[i], s + 16)); shots[i - 3] = snapshot(args[i - 3]); }
    value = within(tweak, () => l.fn(rec.meta ? classHandle(p) : wrap(exact(p)), orig, ...args));
  } catch (e) { say(tweak.id, rec.name + ': ' + e); failed = true; } over = true;
  for (const k of held) if (k.inv) kept.push(k.inv); letGo(held);
  if (called && !failed && unchanged(value, gave, gaveShot)) return; if (failed || ret[0] === 'v' || value === undefined) { if (!called && (failed || ret[0] !== 'v')) below(); return; }
  const n = room(ret), own = [], before = owned(); clear(s + 16, Math.min(n, 512));
  if (ret[0] === '*' && typeof value === 'string') u64[(s + 16) >> 3] = intern(value), inv.setReturnValue(BASE + s + 16);
  else if (n && n <= 512 && fromScript(value, ret, s + 16, own)) { if (fam && u64[(s + 16) >> 3]) C('objc_retain', u64[(s + 16) >> 3]); inv.setReturnValue(BASE + s + 16); if (before) C('objc_release', before); else if (fam === 2) C('objc_release', p); for (const k of own) if (k.inv) kept.push(k.inv); }
  else { say(tweak.id, rec.name + ': the returned value does not fit the type ' + ret); if (!called) below(); }
}

// ---------------- what a method's code is ----------------
function lookUp(cname, sname) {                  // "+Name": class method
  const meta = cname[0] === '+', plainName = /^[+-]/.test(cname) ? cname.slice(1) : cname; let c = CLASS(plainName); if (c && meta) c = classOf(c);
  const method = c ? C('class_getInstanceMethod', c, SEL(sname)) : 0n; return method ? { c, meta, method, sel: SEL(sname), title: (meta ? '+' : '-') + '[' + plainName + ' ' + sname + ']' } : null;
}
function record(f) {
  const key = f.c + ':' + f.sel; let rec = hooks.get(key); if (rec) return rec; const chain = superclasses(f.c), up = chain[1], encoding = C('method_getTypeEncoding', f.method), imp = C('method_getImplementation', f.method);
  rec = { c: f.c, sel: f.sel, meta: f.meta, name: nameOf(f.sel), encoding, types: types(text(encoding)), imp, now: imp, own: false, parent: null, inherited: !!up && C('class_getInstanceMethod', up, f.sel) === f.method, layers: [], fixed: [], code: 0n, capture: false, id: hooks.size, script: null, other: 0n, over: 0n };
  if (rec.inherited) for (const c of chain.slice(1)) { const r = hooks.get(c + ':' + f.sel); if (r) { if (C('class_getInstanceMethod', c, f.sel) === f.method) rec.parent = r; break; } }       // (not if a class in between has a method of its own)
  for (const r of hooks.values()) if (r.inherited && r.sel === f.sel) { const l = superclasses(r.c), i = l.indexOf(f.c); if (i > 0 && (!r.parent || l.indexOf(r.parent.c) > i) && C('class_getInstanceMethod', l[1], f.sel) === f.method) r.parent = rec; }
  hooks.set(key, rec); return rec;
}
function filtersOf(rec) {                        // the filters alone, for the threads that no script sees: [index of the argument, condition], in the order they are asked
  const l = rec.layers.filter(l => l.tweak.active && !l.fn && l.on).reverse().map(l => [BigInt(l.arg + 2), l.test.p, l]);
  while (l.length > 3) {                         // the router takes three: conditions on the same argument become one
    const i = l.findIndex((x, n) => l.findIndex(y => y[0] === x[0]) < n); if (i < 0) { say(l.pop()[2].tweak.id, 'filter: ' + rec.name + ': too many arguments with a filter'); continue; }
    const at = l.findIndex(y => y[0] === l[i][0]), pair = [nativeAt(l[at][1]), nativeAt(l[i][1])], k = keep(pair), both = mo(CLASS('NSCompoundPredicate'), 'andPredicateWithSubpredicates:', k.p); (rec.joined = rec.joined || []).push(both); l[at] = [l[at][0], both.p, l[at][2]]; l.splice(i, 1);
  }
  return l.map(([index, test]) => [index, test]);
}
function inform(rec) { if (rec.code) ask('set', rec.id, base(rec), rec.layers.some(l => l.tweak.active && l.fn) ? rec.script.p : 0n, filtersOf(rec), rec.parent && rec.parent.code && !rec.parent.capture ? rec.parent.id : -1, rec.now === rec.code || rec.layers.some(l => l.tweak.active) && !rec.fixed.some(x => x.tweak.active && x.wanted) ? 1 : 0); }       // the last: does the method have our code
function makeCode(rec) { rec.script = rec.script || block(inv => scripts(rec, inv), '@'); const [imp, way, old] = ask('make', rec.id, rec.c, rec.sel, rec.types, rec.name).split(' '); rec.capture = way === 'capture'; rec.other = BigInt(old); rec.code = BigInt(imp); }
function refresh(rec) {                          // puts in place what belongs there: a constant, the hook, or what iOS had
  const f = rec.fixed.filter(x => x.tweak.active && x.wanted).pop(), hooked = rec.layers.some(l => l.tweak.active); if (!f && !rec.code && hooked) makeCode(rec);
  let target = f ? f.imp : rec.over || (hooked ? rec.code : base(rec)), put = false; const now = C('class_getMethodImplementation', rec.c, rec.sel); if (rec.parent && !rec.own) rec.now = now;
  if (now === target && (rec.own || !f && target !== rec.code)) rec.now = target; else if (now === rec.now) put = true;
  else if (target !== base(rec) && !(rec.code && rec.now === rec.code && target === rec.code)) {       // something else has hooked it since: we go on top
    if (rec.code && rec.now === rec.code) rec.over = now; else { rec.imp = now; rec.parent = null; rec.inherited = false; } put = true; }       // (over: it lies on our code. A constant takes its place for a while, then it comes back)
  if (hooked) inform(rec); if (put) { C('class_replaceMethod', rec.c, rec.sel, target, rec.encoding); rec.own = true; if (!f && rec.over) { rec.now = rec.code; rec.over = 0n; } else rec.now = target; } if (!hooked) inform(rec);
  for (const r of hooks.values()) if (r.parent === rec) refresh(r);
}
// The engine sends these itself, or they run while an object is going away. A script that hooks one of them runs in jinsb.
const NEVER = new Set(['dealloc', '.cxx_destruct', 'retain', 'release', 'autorelease', 'retainCount', '_tryRetain', '_isDeallocating', 'allowsWeakReference', 'retainWeakReference', 'class', 'isKindOfClass:', 'respondsToSelector:', 'conformsToProtocol:', 'isProxy', 'methodSignatureForSelector:', 'forwardInvocation:', 'forwardingTargetForSelector:', 'alloc', 'allocWithZone:', 'makeObjectsPerformSelector:', 'filteredArrayUsingPredicate:']);
function checked(f) {                            // a type NSMethodSignature does not know (a union), or one the encoding leaves out (vectors): such a method runs in jinsb
  const encoding = C('method_getTypeEncoding', f.method), k = mo(CLASS('NSMethodSignature'), 'signatureWithObjCTypes:', encoding), t = types(text(encoding)); if (!k.p || t.length - 3 !== (nameOf(f.sel).match(/:/g) || []).length) throw new Error('hook: ' + f.title + ': its types are not possible here'); return t;
}
const OURS = ['NSInvocation', 'NSInvocationOperation', 'NSMethodSignature', 'TMLBlock', 'JSValue', 'JSContext'];
function install(tweak, f, one) { if (NEVER.has(nameOf(f.sel)) || OURS.some(n => CLASS(n) === f.c)) throw new Error('hook: ' + f.title + ' cannot be hooked from inside'); checked(f); const rec = record(f); one.tweak = tweak; one.rec = rec; rec.layers.push(one); try { refresh(rec); } catch (e) { rec.layers.pop(); throw e; } }

// ---------------- a method that is a constant, views ----------------
function always(tweak, cname, sname, one) {
  const f = lookUp(cname, sname), r = f && text(C('method_getTypeEncoding', f.method))[0], imp = f && constant(one), bad = !f ? 'does not exist' : !imp ? 'is not possible on this version of iOS' : !(one ? 'Bc' : 'vBcCsSiIlLqQ@#*^').includes(r) ? 'returns "' + r + '", which ' + (one ? 1 : 0) + ' does not fit' : null;
  if (bad) { say(tweak.id, 'always: ' + (f ? f.title : cname + ' ' + sname) + ' ' + bad); return () => {}; }
  const rec = record(f), x = { tweak, imp, wanted: true }; rec.fixed.push(x); refresh(rec); return on => { if (x.wanted === !!on) return; x.wanted = !!on; refresh(rec); };
}
function views(cname) {                          // the views of that class in the windows, level by level: iOS does the walking
  const c = CLASS(cname); if (!c) return []; const list = [], arg = mo(CLASS('NSArray'), 'arrayWithObject:', c), format = keep('self isKindOfClass: %@'), test = mo(CLASS('NSPredicate'), 'predicateWithFormat:argumentArray:', format.p, arg.p), path = keep('@unionOfArrays.subviews');
  let level = mo(CLASS('UIWindow'), 'allWindowsIncludingInternalWindows:onlyVisibleWindows:', 1n, 0n);
  for (let depth = 0; depth < 60 && level.p && m(level.p, 'count') && list.length < 512; depth++) { const hit = mo(level.p, 'filteredArrayUsingPredicate:', test.p), n = Number(m(hit.p, 'count')); for (let i = 0; i < n && list.length < 512; i++) list.push(wrap(nativeAt(m(hit.p, 'objectAtIndex:', BigInt(i))))); level = mo(level.p, 'valueForKeyPath:', path.p); if (!hit.inv) break; }
  return list;
}

// Bytes over all links to the outside since the start of the device: [received, sent]. What goes through a tunnel or from phone
// to phone is counted on the link below. The kernel's list has a message for each interface: if_msghdr2, then its name.
let table = 0; const TABLE = 65536;
function traffic() {
  if (!table) { const at = (top + 15) & ~15; if (at + TABLE + 64 > SIZE) throw new Error('no memory for the list of interfaces'); table = at; top = at + TABLE + 64; } const end = table + TABLE;
  [4, 17, 0, 0, 6, 0].forEach((v, i) => view.setInt32(end + 4 * i, v, true)); u64[(end + 24) >> 3] = BigInt(TABLE);        // CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0
  if (C('sysctl', A(end), 6n, A(table), A(end + 24), 0n, 0n) & 0xffffffffn) throw new Error('no list of interfaces'); const all = Number(u64[(end + 24) >> 3]); let got = 0, sent = 0;
  for (let at = table, n; at + 4 <= table + all && (n = view.getUint16(at, true)); at += n) {
    if (bytes[at + 3] !== 0x12 || n < 168) continue; const name = String.fromCharCode(...bytes.slice(at + 168, at + 168 + bytes[at + 165])); if (/^(lo|utun|awdl|llw|ipsec)/.test(name)) continue;
    got += Number(view.getBigUint64(at + 96, true)); sent += Number(view.getBigUint64(at + 104, true)); }
  return [got, sent];
}

// ---------------- tweaks ----------------
const tweaks = new Map(), attempt = (tweak, what, fn, ...args) => { try { return within(tweak, () => fn(...args)); } catch (e) { say(tweak.id, what + ': ' + e); } };
function timer(tweak, seconds, fn, repeats) {
  const t = { stop() { if (!tweak.timers.delete(t)) return; t.handle.invalidate(); BLOCKS.delete(t.block); } }, d = seconds < 0.02 ? 0.02 : seconds;
  t.block = block(() => { if (!repeats) { tweak.timers.delete(t); BLOCKS.delete(t.block); } if (tweak.active) attempt(tweak, repeats ? 'every' : 'after', fn); return undefined; }, '@');
  t.handle = classHandle(CLASS('NSTimer')).timerWithTimeInterval_repeats_block_(d, !!repeats, new Pointer(t.block.p)); if (repeats) t.handle.setTolerance_(d / 10);
  tweak.timers.add(t); classHandle(CLASS('NSRunLoop')).mainRunLoop().addTimer_forMode_(t.handle, 'kCFRunLoopCommonModes'); return () => t.stop();
}
// A class of a tweak's own, for what iOS wants to ask an object: its methods are hooks over one that returns 0. A class cannot be
// taken back, so it is made once; without the tweak its methods return 0.
function ownClass(tweak, name, above, methods) {
  const nothing = constant(0); if (!nothing) throw new Error('newClass: not possible on this version of iOS'); let c = CLASS(name); const fresh = !c;
  if (fresh) { c = C('objc_allocateClassPair', CLASS(above), intern(name), 0n); if (!c) throw new Error('newClass: no class ' + name); }
  for (const sel of Object.keys(methods)) C('class_addMethod', c, SEL(sel), nothing, intern(methods[sel][0])); if (fresh) C('objc_registerClassPair', c);
  for (const sel of Object.keys(methods)) install(tweak, lookUp(name, sel), { fn: methods[sel][1] }); const made = classHandle(c); tweak.own.push(made); return made;
}
// A list keeps the number of its rows, and iOS ends the process when it then gets no cell for one of them (0, from the class of a tweak
// that is off): such a list asks for the number again, and has no rows (#145).
function emptyLists(tweak) {
  if (tweak.own.length) for (const v of [...views('UITableView'), ...views('UICollectionView')]) { const d = v.dataSource(); if (d && tweak.own.some(c => d.isKindOfClass_(c))) v.reloadData(); }
}
function posted(tweak, name, fn) {               // told of a Darwin notification, on the main queue. (The block gets a number, the token: with the pattern "@" it would be taken for an object)
  const s = take(); let token = 0n; try { clear(s, 8);
    const b = block(() => { if (tweak.active && tweaks.get(tweak.id) === tweak) attempt(tweak, 'onPost', fn); return undefined; }, ''), bad = C('notify_register_dispatch', intern(name), A(s), F('_dispatch_main_q'), b.p) & 0xffffffffn;
    if (bad) { BLOCKS.delete(b); throw new Error('onPost: ' + name + ': ' + bad); } token = BigInt(view.getUint32(s, true));
  } finally { give(s); }
  const t = { stop() { if (tweak.timers.delete(t) && token) C('notify_cancel', token); } }; tweak.timers.add(t); return () => t.stop();       // (a first argument of 0 is not possible, and not needed: see the block)
}
function functionsFor(tweak) {
  const id = tweak.id; return {
    cls: name => { const c = CLASS(String(name)); return c ? classHandle(c) : null; },
    hook: (c, sel, fn) => { const f = lookUp(String(c), String(sel)); if (!f || typeof fn !== 'function') { say(id, 'hook: ' + c + ' ' + sel + (f ? ': no function' : ' does not exist')); return false; } install(tweak, f, { fn }); return true; },
    always: (c, sel, v) => always(tweak, String(c), String(sel), !!v),
    filter: (c, sel, n, format) => { const f = lookUp(String(c), String(sel)), one = { arg: Number(n), on: true }; if (!f) { say(id, 'filter: ' + c + ' ' + sel + ' does not exist'); return () => {}; }
      if (!Number.isInteger(one.arg) || one.arg < 0 || (types(text(C('method_getTypeEncoding', f.method)))[one.arg + 3] || '')[0] !== '@') { say(id, 'filter: ' + f.title + ' has no object as argument ' + n); return () => {}; }
      try { const k = keep(String(format)); one.test = mo(CLASS('NSPredicate'), 'predicateWithFormat:', k.p); C('objc_retain', one.test.p); } catch (e) { say(id, 'filter: ' + e); return () => {}; } install(tweak, f, one); return on => { if (one.on === !!on) return; one.on = !!on; if (tweaks.get(id) === tweak) inform(one.rec); }; },
    views: name => views(String(name)), after: (s, fn) => { timer(tweak, Number(s), fn, false); }, every: (s, fn) => timer(tweak, Number(s), fn, true),
    pref: key => { const v = tweak.prefs[key]; return v === undefined ? null : v; }, setPref: (key, v) => { change(tweak, String(key), v); },
    onPrefs: fn => { tweak.onPrefs.push(fn); }, onSwitch: fn => { tweak.onSwitch.push(fn); },
    whenGone: () => {},                          // (nothing goes away: this engine ends with the target)
    traffic, post: name => { C('notify_post', intern(String(name))); },
    quit: why => { say(id, 'ends here: ' + why); stop(id); },      // for the tweaks of jinsb itself: a setting asks for what only the compiled one can do; the next Inject starts that
    // Also only for them: a class { "selector:": ["types", (self, orig, ...args) => {}] }, a notification from another process, and
    // a function for a message that wants a block (it is told no arguments).
    newClass: (name, above, methods) => ownClass(tweak, String(name), String(above), methods), onPost: (name, fn) => posted(tweak, String(name), fn),
    callback: fn => new Pointer(block(() => { if (tweak.active) attempt(tweak, 'callback', fn); return undefined; }, '').p),
    log: (...a) => say(id, a.map(x => typeof x === 'string' ? x : kindOf(x) ? String(x) : JSON.stringify(x)).join(' ')), device: G.__device,
  };
}
// Each tweak has its own functions and its own variables without a declaration, as if it were alone.
function scopeFor(api) {
  return new Proxy(Object.create(null), { has: (t, k) => typeof k === 'string' && k !== '__code' && (k in t || k in api || !(k in G)), get: (t, k) => typeof k !== 'string' ? undefined : k in t ? t[k] : api[k], set: (t, k, v) => { t[k] = v; return true; } });
}
const make = (id, prefs, source) => ({ id, active: true, prefs: JSON.parse(prefs), source, onPrefs: [], onSwitch: [], own: [], timers: new Set(), changed: new Map(), told: false });
let coming = null;                               // a large script comes in parts, one script at a time: what is left of another one goes
function part(id, n, text) {
  if (n === '0') coming = { id, parts: [] }; if (!coming || coming.id !== id || coming.parts.length !== Number(n)) { coming = null; return 'not expected'; }
  coming.parts.push(text); return 'ok';
}
function start(id, prefs, source, length) {      // both texts as they are. With a length the source is what came in parts
  if (length !== undefined) { const c = coming; coming = null; source = c && c.id === id ? c.parts.join('') : ''; if (source.length !== Number(length)) return 'failed: not complete'; }
  let tweak = tweaks.get(id); if (tweak && tweak.source === source) { setPrefs(id, prefs); setActive(id, true); return 'here already'; }
  if (tweak) stop(id);                           // another version of it
  tweak = make(id, prefs, source); tweaks.set(id, tweak);
  try { within(tweak, () => new Function('__scope', 'with (__scope) {' + source + '\n}\n//# sourceURL=jinsb://' + id + '/tweak.js')(scopeFor(functionsFor(tweak)))); return 'started'; } catch (e) { say(id, 'start: ' + e); stop(id); return 'failed: ' + e; }       // (nothing of it stays: another engine takes it)
}
const touched = t => [...hooks.values()].filter(r => r.layers.some(l => l.tweak === t) || r.fixed.some(x => x.tweak === t));
// setPref(): the settings are jinsb's, which may be closed. A change counts here at once, and jinsb takes it over when it asks
// (changes()). Until then the old value may come from there again: it does not undo the change, a value the user has chosen does.
function change(t, key, v) {
  if (!/^(string|number|boolean)$/.test(typeof v) || v !== v || Math.abs(v) === Infinity) { say(t.id, 'setPref: a text, a number or true/false is needed'); return; }
  if (key[0] === '_' || !(key in t.prefs)) { say(t.id, 'setPref: no such setting'); return; } if (t.prefs[key] === v) return;
  const c = t.changed.get(key); t.changed.set(key, { was: c ? c.was : t.prefs[key], v }); t.prefs[key] = v;
  if (!t.told) { t.told = true; timer(t, 0, () => { t.told = false; for (const fn of t.onPrefs) attempt(t, 'onPrefs', fn); }, false); }
}
function changes() { const out = []; for (const t of tweaks.values()) { for (const [key, c] of t.changed) out.push([t.id, key, c.v]); t.changed.clear(); } return out.length ? JSON.stringify(out) : ''; }
function setPrefs(id, prefs) { const t = tweaks.get(id); if (!t) return; const now = JSON.parse(prefs); for (const [key, c] of [...t.changed]) if (now[key] === c.was) now[key] = c.v; else t.changed.delete(key);
  if (JSON.stringify(t.prefs) === JSON.stringify(now)) return; t.prefs = now; if (t.active) for (const fn of t.onPrefs) attempt(t, 'onPrefs', fn); }
function setActive(id, on) { const t = tweaks.get(id); if (!t || t.active === !!on) return; t.active = !!on; t.told = false; touched(t).forEach(refresh); for (const fn of t.onSwitch) attempt(t, 'onSwitch', fn, t.active); if (!on) attempt(t, 'lists', () => emptyLists(t)); }
function stop(id) {                              // nothing of the tweak is left, but what its script does not undo in onSwitch
  if (coming && coming.id === id) coming = null; const t = tweaks.get(id); if (!t) return; setActive(id, false); for (const x of [...t.timers]) x.stop();
  for (const r of touched(t)) { r.layers = r.layers.filter(l => l.tweak !== t); r.fixed = r.fixed.filter(x => x.tweak !== t); } tweaks.delete(id);
}
function stopOthers(ids) { const stay = JSON.parse(ids), gone = [...tweaks.keys()].filter(id => !stay.includes(id)); gone.forEach(stop); return gone.join(', '); }
let line = null;                                 // evaluate(): a line of JavaScript as a tweak would run it
function evaluate(code) {
  try { if (!line) line = new Function('__scope', '__code', 'with (__scope) { return eval(__code); }').bind(null, scopeFor(functionsFor(make('console', '{}', '')))); const v = within({ id: 'console' }, () => line(code)); return typeof v === 'string' ? v : kindOf(v) ? String(v) : String(JSON.stringify(v)); } catch (e) { return 'error: ' + e; }
}

context = m(CLASS('JSContext'), 'currentContext'); if (!context || !C('class_getInstanceMethod', CLASS('JSContext'), SEL('wrapperForObjCObject:'))) return 'no exact handles';       // (only a call out of JavaScript knows its context)
guardSetup(); ask('state');
G.__jinsb = { build: G.__build, part, start, stop, stopOthers, setPrefs, setActive, switchOn: id => setActive(id, true), switchOff: id => setActive(id, false), list: () => JSON.stringify([...tweaks.values()].map(t => ({ id: t.id, active: t.active }))), changes, log: () => [...lines.splice(0), ...ask('log').split('\n').slice(1)].join('\n'), evaluate,
  tools: { state: () => ({ guarded, slots, free: free.length, router: JSON.parse(ask('state')) }), mem: intern, C, F, SEL, CLASS, m, mo, keep, nativeAt, wrap, unwrap, classHandle, hooks, block, types, fields } };
return 'ready';
})(globalThis);
