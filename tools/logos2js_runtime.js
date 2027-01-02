// What a converted tweak needs around it (tools/logos2js.py puts the parts that are used at the top of its tweak.js).
// Objective-C's rules on JavaScript's values: a message to nil gives nothing, strings, numbers, arrays and dictionaries are
// JavaScript's own (they answer the common messages of Foundation here), everything else is an object of iOS.
// Each part ends at an empty line. "$" names are this file's; a tweak's own names never begin with it.

const $classes = new Map(), $c = name => { let c = $classes.get(name); if (!c) { c = cls(name); if (c) $classes.set(name, c); } return c; };

const $isRemote = o => o !== null && typeof o === 'object' && typeof o.call === 'function';

const $isDict = o => o !== null && typeof o === 'object' && !Array.isArray(o) && !$isRemote(o) && Object.getPrototypeOf(o) === Object.prototype;

class $Object { constructor(c) { this.$class = c; } }

class $Alloc { constructor(name) { this.name = name; } }

const $added = new Map();       // selector -> [class, function]: %new, and categories

function $own(o, sel) { const l = $added.get(sel); if (l) for (const [name, fn] of l) { const c = $c(name); if (c && o.isKindOfClass_(c)) return fn; } return null; }

// [o sel...]
function $m(o, sel, ...a) {
  if (o === null || o === undefined) return null;
  if (o instanceof $Object) return $toOwn(o, sel, a);
  if (o instanceof $Class) return $toOwnClass(o, sel, a);
  if (sel in $any) return $any[sel](o, ...a);
  if (o instanceof $Alloc) { const t = $make[o.name]; return t && sel in t ? t[sel](...a) : $c(o.name).call('alloc').call(sel, ...a.map($out)); }
  const t = typeof o === 'string' ? $string : typeof o === 'number' || typeof o === 'boolean' ? $number : Array.isArray(o) ? $array : o instanceof Date ? $date : typeof o === 'function' ? $function : $isDict(o) ? $dict : null;
  if (t) { if (sel in t) return t[sel](o, ...a); if (sel in $value) return $value[sel](o, ...a); throw new Error(sel + ' is not available on a copied value'); }
  if ($added.has(sel)) { const fn = $own(o, sel); if (fn) return fn(o, ...a); }
  return o.call(sel, ...a.map($out));
}

// [Name sel...]
function $k(name, sel, ...a) {
  const t = $static[name]; if (t && sel in t) return t[sel](...a);
  if (sel === 'alloc') return name in $make ? new $Alloc(name) : $m($c(name), sel);
  const c = $c(name); return c ? c.call(sel, ...a.map($out)) : null;
}

// What goes to iOS: an object of the tweak's own class becomes one of a real class that passes its messages on
const $out = v => v instanceof $Object ? $native(v) : v instanceof $Alloc ? $c(v.name).call('alloc') : v;

function $native(o) {
  if (o.$native) return o.$native; const c = o.$class; if (typeof newClass !== 'function') throw new Error('an object of ' + c.name + ' cannot be given to iOS while jinsb runs the script: switch "Stay without jinsb" on');
  if (!c.native) { const methods = {}; for (let k = c; k; k = k.up) for (const sel of Object.keys(k.types)) if (!(sel in methods) && !(sel in $root) && !/^init|^\.cxx/.test(sel)) methods[sel] = [k.types[sel], (self, orig, ...a) => { const me = c.all.find(x => x.$native === self || $same(x.$native, self)); return me ? $out($toOwn(me, sel, a)) : orig(); }];
    c.native = newClass($ID + '_' + c.name, 'NSObject', methods); c.all = []; }
  o.$native = c.native.alloc().init(); c.all.push(o); return o.$native;
}

const $same = (a, b) => a === b || (a === null || a === undefined) && (b === null || b === undefined) || typeof newClass !== 'function' && $isRemote(a) && $isRemote(b) && !!a.isEqual_(b);       // (in SpringBoard an object is always the same one here)

// ---- the tweak's own classes: { selector: function (self, ...arguments) } ----
class $Class { constructor(name, up, ivars, props, methods, statics, types) { Object.assign(this, { name, up, ivars, props, methods, statics, types }); } toString() { return this.name; } }

function $find(c, table, sel) { for (let k = c; k; k = k.up) if (sel in k[table]) return k[table][sel]; return null; }

function $toOwn(o, sel, a, from) {
  const c = from === undefined ? o.$class : from, fn = c && $find(c, 'methods', sel); if (fn) return fn(o, ...a);
  const p = c && $find(c, 'props', sel); if (p) { if (sel.endsWith(':')) { o[p] = a[0]; return undefined; } return o[p]; }
  if (sel in $any) return $any[sel](o, ...a); if (sel in $root) return $root[sel](o, ...a); throw new Error('[' + o.$class.name + ' ' + sel + '] does not exist');
}

function $toOwnClass(c, sel, a) {
  const fn = $find(c, 'statics', sel); if (fn) return fn(c, ...a);
  const fresh = () => { const o = new $Object(c); for (let k = c; k; k = k.up) for (const [n, v] of Object.entries(k.ivars)) o[n] = Array.isArray(v) ? v.slice() : v; return o; };
  if (sel === 'alloc') return fresh(); if (sel === 'new') return $toOwn(fresh(), 'init', []); if (sel === 'class' || sel === 'self') return c; if (sel in $any) return $any[sel](c, ...a);
  throw new Error('+[' + c.name + ' ' + sel + '] does not exist');
}

const $root = {
  'init': o => o, 'self': o => o, 'class': o => o.$class, 'superclass': o => o.$class.up, 'copy': o => o, 'dealloc': () => undefined, 'hash': () => 0, 'description': o => '<' + o.$class.name + '>', 'debugDescription': o => '<' + o.$class.name + '>',
  'isEqual:': (o, x) => o === x || !!o.$native && $same(o.$native, x),
  'isKindOfClass:': (o, c) => { for (let k = o.$class; k; k = k.up) if (k === c) return true; return String(c) === 'NSObject'; },
  'isMemberOfClass:': (o, c) => o.$class === c, 'conformsToProtocol:': () => true,
  'respondsToSelector:': (o, s) => !!($find(o.$class, 'methods', s) || $find(o.$class, 'props', s)) || s in $root,
  'setValue:forKey:': (o, v, k) => $toOwn(o, 'set' + k[0].toUpperCase() + k.slice(1) + ':', [v]), 'valueForKey:': (o, k) => $toOwn(o, k, []),
};

// ---- messages that any object gets an answer to here: they take a block, or end in the tweak itself ----
const $any = {
  'enumerateObjectsUsingBlock:': (o, fn) => { const stop = { v: false }; let i = 0; for (const x of $iter(o)) { fn(x, i++, stop); if (stop.v) break; } },
  'retain': o => o, 'autorelease': o => o, 'release': () => undefined,
  'performSelector:': (o, s) => $m(o, s), 'performSelector:withObject:': (o, s, x) => s.endsWith(':') ? $m(o, s, x) : $m(o, s), 'performSelector:withObject:withObject:': (o, s, x, y) => $m(o, s, x, y),
  'performSelector:withObject:afterDelay:': (o, s, x, d) => { after(d, () => $any['performSelector:withObject:'](o, s, x)); },
  'performSelectorOnMainThread:withObject:waitUntilDone:': (o, s, x, wait) => { const run = () => $any['performSelector:withObject:'](o, s, x); if (wait) run(); else after(0, run); },
  'addObserverForName:object:queue:usingBlock:': (o, name, from, queue, fn) => $listen(o, name, from, fn),
  'enumerateAttributesInRange:options:usingBlock:': () => { throw new Error('enumerateAttributesInRange: is not possible in a script'); },
};

// for (x in o)
function $iter(o) {
  if (o === null || o === undefined) return []; if (Array.isArray(o)) return o.slice(); if ($isDict(o)) return Object.keys(o); if (!$isRemote(o)) return [];
  if (o.respondsToSelector_('allObjects')) return o.allObjects() || []; const e = o.respondsToSelector_('objectEnumerator') ? o.objectEnumerator() : null; return e ? e.allObjects() || [] : [];
}

// ---- Foundation on JavaScript's values ----
const $KINDS = { string: ['NSString'], number: ['NSNumber', 'NSValue'], boolean: ['NSNumber', 'NSValue'] };

const $value = {
  'self': o => o, 'copy': o => Array.isArray(o) ? o.slice() : $isDict(o) ? { ...o } : o, 'mutableCopy': o => Array.isArray(o) ? o.slice() : $isDict(o) ? { ...o } : o, 'description': o => $text(o), 'debugDescription': o => $text(o),
  'isEqual:': (o, x) => $equal(o, x), 'hash': () => 0,
  'class': o => $c(($KINDS[typeof o] || [Array.isArray(o) ? 'NSArray' : o instanceof Date ? 'NSDate' : 'NSDictionary'])[0]),
  'isKindOfClass:': (o, c) => [...($KINDS[typeof o] || (Array.isArray(o) ? ['NSArray', 'NSMutableArray'] : o instanceof Date ? ['NSDate'] : ['NSDictionary', 'NSMutableDictionary'])), 'NSObject'].includes(String(c)),
  'respondsToSelector:': (o, s) => s in (typeof o === 'string' ? $string : Array.isArray(o) ? $array : typeof o === 'object' ? $dict : $number) || s in $value,
};

function $equal(a, b) {
  if (a === b) return true; if (a === null || b === null || a === undefined || b === undefined) return false;
  if (typeof a === 'boolean' || typeof b === 'boolean') return typeof a !== 'string' && typeof b !== 'string' && Number(a) === Number(b);
  if (Array.isArray(a)) return Array.isArray(b) && a.length === b.length && a.every((x, i) => $equal(x, b[i]));
  if ($isDict(a)) { const k = Object.keys(a); return $isDict(b) && k.length === Object.keys(b).length && k.every(n => n in b && $equal(a[n], b[n])); }
  return a instanceof Date && b instanceof Date ? a.getTime() === b.getTime() : $same(a, b);
}

const $find1 = (s, x, back) => { const i = back ? s.lastIndexOf(x) : s.indexOf(x); return i < 0 || !x.length ? [$NotFound, 0] : [i, x.length]; };

const $NotFound = 2 ** 63;

const $folded = (s, options) => { if (options & 128) s = s.normalize('NFD').replace(/\p{M}/gu, ''); return options & 1 ? s.toLowerCase() : s; };

const $order = (a, b) => a < b ? -1 : a > b ? 1 : 0;

const $number1 = s => { const n = parseFloat(s); return Number.isNaN(n) ? 0 : n; };

const $string = {
  'length': s => s.length, 'characterAtIndex:': (s, i) => s.charCodeAt(i), 'UTF8String': s => s, 'string': s => s,
  'isEqualToString:': (s, x) => s === x, 'hasPrefix:': (s, x) => s.startsWith(x), 'hasSuffix:': (s, x) => s.endsWith(x), 'containsString:': (s, x) => s.includes(x), 'localizedCaseInsensitiveContainsString:': (s, x) => s.toLowerCase().includes(x.toLowerCase()),
  'rangeOfString:': (s, x) => $find1(s, x), 'rangeOfString:options:': (s, x, o) => { if (!(o & 1024)) return $find1($folded(s, o), $folded(x, o), o & 4); const r = new RegExp(x, o & 1 ? 'iu' : 'u').exec(s); return r ? [r.index, r[0].length] : [$NotFound, 0]; },
  'stringByAppendingString:': (s, x) => s + x, 'stringByAppendingFormat:': (s, f, ...a) => s + $format(f, ...a), 'stringByAppendingPathComponent:': (s, x) => s.replace(/\/+$/, '') + '/' + x.replace(/^\/+/, ''), 'stringByAppendingPathExtension:': (s, x) => s + '.' + x,
  'lastPathComponent': s => s.replace(/\/+$/, '').split('/').pop(), 'pathExtension': s => { const m = /\.([^./]+)\/*$/.exec(s); return m ? m[1] : ''; }, 'stringByDeletingPathExtension': s => s.replace(/\.[^./]+\/*$/, ''), 'stringByDeletingLastPathComponent': s => s.replace(/\/+$/, '').replace(/\/?[^/]*$/, ''),
  'stringByReplacingOccurrencesOfString:withString:': (s, a, b) => s.split(a).join(b), 'stringByReplacingCharactersInRange:withString:': (s, r, x) => s.slice(0, r[0]) + x + s.slice(r[0] + r[1]),
  'substringFromIndex:': (s, i) => s.slice(i), 'substringToIndex:': (s, i) => s.slice(0, i), 'substringWithRange:': (s, r) => s.slice(r[0], r[0] + r[1]),
  'componentsSeparatedByString:': (s, x) => s.split(x), 'componentsSeparatedByCharactersInSet:': (s, set) => { const out = ['']; for (const c of s) if (set.characterIsMember_(c.charCodeAt(0))) out.push(''); else out[out.length - 1] += c; return out; },
  'stringByTrimmingCharactersInSet:': (s, set) => { let i = 0, j = s.length; while (i < j && set.characterIsMember_(s.charCodeAt(i))) i++; while (j > i && set.characterIsMember_(s.charCodeAt(j - 1))) j--; return s.slice(i, j); },
  'stringByAddingPercentEncodingWithAllowedCharacters:': (s, set) => [...s].map(c => c.length === 1 && c.charCodeAt(0) < 128 ? set.characterIsMember_(c.charCodeAt(0)) ? c : '%' + c.charCodeAt(0).toString(16).toUpperCase().padStart(2, '0') : encodeURIComponent(c)).join(''), 'stringByRemovingPercentEncoding': s => { try { return decodeURIComponent(s); } catch (e) { return null; } },
  'uppercaseString': s => s.toUpperCase(), 'lowercaseString': s => s.toLowerCase(), 'capitalizedString': s => s.toLowerCase().replace(/(^|[^\p{L}\p{N}'])(\p{L})/gu, (x, a, b) => a + b.toUpperCase()), 'localizedUppercaseString': s => s.toUpperCase(), 'localizedLowercaseString': s => s.toLowerCase(),
  'intValue': s => Math.trunc($number1(s)), 'integerValue': s => Math.trunc($number1(s)), 'longLongValue': s => Math.trunc($number1(s)), 'floatValue': $number1, 'doubleValue': $number1, 'boolValue': s => /^\s*[+-]?0*[1-9YyTt]/.test(s),
  'compare:': (s, x) => $order(s, x), 'caseInsensitiveCompare:': (s, x) => $order(s.toLowerCase(), x.toLowerCase()), 'localizedCompare:': (s, x) => $order(s, x), 'localizedCaseInsensitiveCompare:': (s, x) => $order(s.toLowerCase(), x.toLowerCase()), 'compare:options:': (s, x, o) => $order($folded(s, o), $folded(x, o)),
  'sizeWithAttributes:': (s, a) => $c('NSAttributedString').alloc().initWithString_attributes_(s, a).size(), 'lengthOfBytesUsingEncoding:': s => unescape(encodeURIComponent(s)).length,
};

const $number = {};

for (const n of ['int', 'integer', 'long', 'longLong', 'short', 'char', 'unsignedInt', 'unsignedInteger', 'unsignedLong', 'unsignedLongLong', 'unsignedShort', 'unsignedChar']) $number[n + 'Value'] = v => Math.trunc(Number(v));

Object.assign($number, { 'floatValue': v => Number(v), 'doubleValue': v => Number(v), 'boolValue': v => !!v, 'stringValue': v => String(Number(v)), 'compare:': (a, b) => $order(Number(a), Number(b)), 'isEqualToNumber:': (a, b) => Number(a) === Number(b) });

const $date = { 'timeIntervalSinceNow': d => (d - Date.now()) / 1000, 'timeIntervalSince1970': d => d / 1000, 'timeIntervalSinceReferenceDate': d => d / 1000 - 978307200, 'timeIntervalSinceDate:': (d, x) => (d - x) / 1000, 'dateByAddingTimeInterval:': (d, s) => new Date(d.getTime() + s * 1000), 'compare:': (a, b) => $order(a.getTime(), b.getTime()), 'isEqualToDate:': (a, b) => a.getTime() === b.getTime() };

const $function = { 'copy': f => f, 'self': f => f };

const $index = (a, x) => { const i = a.findIndex(y => $equal(y, x)); return i < 0 ? $NotFound : i; };

const $inside = (a, i) => { if (!(i >= 0 && i < a.length)) throw new Error('NSRangeException: index ' + i + ' beyond bounds (' + a.length + ')'); return i; };

const $array = {
  'count': a => a.length, 'firstObject': a => a.length ? a[0] : null, 'lastObject': a => a.length ? a[a.length - 1] : null, 'objectAtIndex:': (a, i) => a[$inside(a, i)], 'objectAtIndexedSubscript:': (a, i) => a[$inside(a, i)],
  'containsObject:': (a, x) => $index(a, x) !== $NotFound, 'indexOfObject:': $index, 'indexOfObjectIdenticalTo:': $index, 'arrayByAddingObject:': (a, x) => [...a, x], 'arrayByAddingObjectsFromArray:': (a, b) => [...a, ...$iter(b)], 'subarrayWithRange:': (a, r) => a.slice(r[0], r[0] + r[1]),
  'componentsJoinedByString:': (a, s) => a.map($text).join(s), 'isEqualToArray:': (a, b) => $equal(a, b), 'reverseObjectEnumerator': a => a.slice().reverse(), 'objectEnumerator': a => a.slice(), 'allObjects': a => a,
  'sortedArrayUsingComparator:': (a, f) => a.slice().sort(f), 'sortUsingComparator:': (a, f) => { a.sort(f); }, 'sortedArrayUsingSelector:': (a, s) => a.slice().sort((x, y) => $m(x, s, y)), 'valueForKey:': (a, k) => a.map(x => $m(x, 'valueForKey:', k)), 'makeObjectsPerformSelector:': (a, s) => { for (const x of a) $m(x, s); },
  'indexOfObjectPassingTest:': (a, f) => { const stop = { v: false }; for (let i = 0; i < a.length && !stop.v; i++) if (f(a[i], i, stop)) return i; return $NotFound; }, 'filteredArrayUsingPredicate:': (a, p) => a.filter(x => p.evaluateWithObject_($out(x))),
  'addObject:': (a, x) => { a.push(x); }, 'addObjectsFromArray:': (a, b) => { a.push(...$iter(b)); }, 'insertObject:atIndex:': (a, x, i) => { a.splice(i, 0, x); }, 'removeObject:': (a, x) => { for (let i = a.length; i--;) if ($equal(a[i], x)) a.splice(i, 1); }, 'removeObjectAtIndex:': (a, i) => { a.splice($inside(a, i), 1); },
  'removeAllObjects': a => { a.length = 0; }, 'removeLastObject': a => { a.pop(); }, 'removeObjectsInArray:': (a, b) => { for (const x of $iter(b)) $array['removeObject:'](a, x); }, 'replaceObjectAtIndex:withObject:': (a, i, x) => { a[$inside(a, i)] = x; }, 'setObject:atIndexedSubscript:': (a, x, i) => { a[i] = x; }, 'exchangeObjectAtIndex:withObjectAtIndex:': (a, i, j) => { [a[i], a[j]] = [a[j], a[i]]; }, 'setArray:': (a, b) => { a.splice(0, a.length, ...$iter(b)); },
};

const $get = (d, k) => { const v = Object.prototype.hasOwnProperty.call(d, k) ? d[k] : null; return v === undefined ? null : v; };

const $dict = {
  'count': d => Object.keys(d).length, 'objectForKey:': $get, 'objectForKeyedSubscript:': $get, 'valueForKey:': $get, 'allKeys': d => Object.keys(d), 'allValues': d => Object.values(d), 'keyEnumerator': d => Object.keys(d), 'objectEnumerator': d => Object.values(d), 'isEqualToDictionary:': (a, b) => $equal(a, b),
  'enumerateKeysAndObjectsUsingBlock:': (d, f) => { const stop = { v: false }; for (const k of Object.keys(d)) { f(k, d[k], stop); if (stop.v) break; } },
  'setObject:forKey:': (d, v, k) => { d[k] = v; }, 'setObject:forKeyedSubscript:': (d, v, k) => { if (v === null || v === undefined) delete d[k]; else d[k] = v; }, 'setValue:forKey:': (d, v, k) => { if (v === null || v === undefined) delete d[k]; else d[k] = v; },
  'removeObjectForKey:': (d, k) => { delete d[k]; }, 'removeAllObjects': d => { for (const k of Object.keys(d)) delete d[k]; }, 'addEntriesFromDictionary:': (d, x) => { Object.assign(d, x); }, 'boolForKey:': (d, k) => !!$m($get(d, k), 'boolValue'),
};

const $pairs = a => { const d = {}; for (let i = 0; i + 1 < a.length && a[i] !== null; i += 2) d[a[i + 1]] = a[i]; return d; };

const $upToNil = a => { const i = a.indexOf(null); return i < 0 ? a : a.slice(0, i); };

const $isPrefs = path => /\/Preferences\//.test(String(path)) && !/\/com\.apple\./.test(String(path));

const $make = {          // [[Name alloc] init...]
  NSArray: { 'init': () => [], 'initWithArray:': a => $iter(a), 'initWithObjects:': (...a) => $upToNil(a) },
  NSDictionary: { 'init': () => ({}), 'initWithDictionary:': d => ({ ...d }), 'initWithObjectsAndKeys:': (...a) => $pairs(a), 'initWithContentsOfFile:': p => $static.NSDictionary['dictionaryWithContentsOfFile:'](p) },
  NSString: { 'init': () => '', 'initWithString:': s => s, 'initWithFormat:': (...a) => $format(...a), 'initWithUTF8String:': s => s },
  NSUserDefaults: { 'initWithSuiteName:': s => /^com\.apple\./.test(s) ? $c('NSUserDefaults').alloc().initWithSuiteName_(s) : $prefs },
};

$make.NSMutableArray = { ...$make.NSArray, 'initWithCapacity:': () => [] }; $make.NSMutableDictionary = { ...$make.NSDictionary, 'initWithCapacity:': () => ({}) };

const $static = {        // [Name ...]
  NSArray: { 'array': () => [], 'new': () => [], 'arrayWithObject:': x => [x], 'arrayWithArray:': a => $iter(a), 'arrayWithObjects:': (...a) => $upToNil(a) },
  NSDictionary: { 'dictionary': () => ({}), 'new': () => ({}), 'dictionaryWithObject:forKey:': (v, k) => ({ [k]: v }), 'dictionaryWithDictionary:': d => ({ ...d }), 'dictionaryWithObjectsAndKeys:': (...a) => $pairs(a), 'dictionaryWithObjects:forKeys:': (v, k) => Object.fromEntries(k.map((n, i) => [n, v[i]])),
    'dictionaryWithContentsOfFile:': p => $isPrefs(p) ? $prefs.all() : $c('NSDictionary').dictionaryWithContentsOfFile_(p) },
  NSString: { 'string': () => '', 'new': () => '', 'stringWithString:': s => s, 'stringWithFormat:': (...a) => $format(...a), 'stringWithUTF8String:': s => s, 'stringWithCString:encoding:': s => s, 'localizedStringWithFormat:': (...a) => $format(...a) },
  NSNumber: {}, NSThread: { 'isMainThread': () => true },
  UIView: {
    'animateWithDuration:animations:': (d, f) => $animate(d, 0, 0, f), 'animateWithDuration:animations:completion:': (d, f, g) => $animate(d, 0, 0, f, g), 'animateWithDuration:delay:options:animations:completion:': (d, w, o, f, g) => $animate(d, w, o, f, g),
    'animateWithDuration:delay:usingSpringWithDamping:initialSpringVelocity:options:animations:completion:': (d, w, damping, v, o, f, g) => $animate(d, w, o, f, g), 'transitionWithView:duration:options:animations:completion:': (view, d, o, f, g) => $animate(d, 0, o, f, g),
    'performWithoutAnimation:': f => { const c = $c('UIView'), was = c.areAnimationsEnabled(); c.setAnimationsEnabled_(false); try { f(); } finally { c.setAnimationsEnabled_(was); } },
  },
  NSTimer: {
    'scheduledTimerWithTimeInterval:repeats:block:': (s, r, f) => $timer(s, r, f), 'scheduledTimerWithTimeInterval:target:selector:userInfo:repeats:': (s, o, sel, info, r) => $timer(s, r, t => $any['performSelector:withObject:'](o, sel, t), info),
  },
};

for (const n of ['numberWithInt:', 'numberWithInteger:', 'numberWithUnsignedInteger:', 'numberWithFloat:', 'numberWithDouble:', 'numberWithLong:', 'numberWithLongLong:', 'numberWithUnsignedInt:', 'numberWithUnsignedLongLong:']) $static.NSNumber[n] = v => v;

$static.NSNumber['numberWithBool:'] = v => !!v; $static.NSMutableArray = { ...$static.NSArray, 'arrayWithCapacity:': () => [] }; $static.NSMutableDictionary = { ...$static.NSDictionary, 'dictionaryWithCapacity:': () => ({}) };

// ---- text ----
function $text(v) {
  if (v === null || v === undefined) return '(null)'; if (typeof v === 'string') return v; if (typeof v === 'boolean') return v ? '1' : '0'; if (typeof v === 'number') return Number.isFinite(v) ? String(v) : v !== v ? 'nan' : v > 0 ? 'inf' : '-inf';
  if (Array.isArray(v)) return '(\n' + v.map(x => '    ' + $text(x)).join(',\n') + '\n)'; if (v instanceof Date) return v.toISOString().replace('T', ' ').replace(/\.\d+Z/, ' +0000'); if ($isDict(v)) return '{\n' + Object.keys(v).map(k => '    ' + k + ' = ' + $text(v[k]) + ';\n').join('') + '}';
  if (v instanceof $Object) return String($toOwn(v, 'description', [])); return String(v);
}

function $format(f, ...a) {
  let i = 0; return String(f).replace(/%(?:(\d+)\$)?([-+ #0']*)(\*|\d+)?(?:\.(\*|\d+)?)?(hh|h|ll|l|q|z|t|j|L)?([@dDiuUxXoOfFeEgGaAcCsSp%])/g, (all, pos, flags, width, prec, size, c) => {
    if (c === '%') return '%'; if (width === '*') width = a[i++]; if (prec === '*') prec = a[i++]; const dot = /\.\d*|\.\*/.test(all), p = dot ? Number(prec || 0) : 6; const v = pos ? a[pos - 1] : a[i++]; let s, n = Number(v), sign = '';
    if (c === '@') s = $text(v); else if (c === 's' || c === 'S') { s = v === null || v === undefined ? '(null)' : String(v); if (dot) s = s.slice(0, p); } else if (c === 'c' || c === 'C') s = String.fromCharCode(n); else if (c === 'p') s = v === null || v === undefined ? '0x0' : typeof v === 'number' ? '0x' + v.toString(16) : String(v);
    else {
      if (v === null || v === undefined) n = 0; if (/[uUxXoO]/.test(c) && n < 0) n = size === 'l' || size === 'll' || size === 'q' || size === 'z' ? 2 ** 64 + n : n + 2 ** 32;
      if (n < 0 || Object.is(n, -0) && /[fFeEgG]/.test(c)) { sign = '-'; n = -n; } else if (flags.includes('+')) sign = '+'; else if (flags.includes(' ')) sign = ' ';
      if (!Number.isFinite(n)) s = n !== n ? 'nan' : 'inf'; else if (/[dDiuU]/.test(c)) s = BigInt(Math.trunc(n)).toString(); else if (c === 'x') s = BigInt(Math.trunc(n)).toString(16); else if (c === 'X') s = BigInt(Math.trunc(n)).toString(16).toUpperCase(); else if (/[oO]/.test(c)) s = BigInt(Math.trunc(n)).toString(8);
      else if (/[fF]/.test(c)) s = n.toFixed(Math.min(p, 100)); else if (/[eE]/.test(c)) { s = n.toExponential(Math.min(p, 100)).replace(/e([+-])(\d)$/, 'e$10$2'); if (c === 'E') s = s.toUpperCase(); }
      else { const P = p || 1, x = n ? Math.floor(Math.log10(Number(n.toPrecision(P)))) : 0; s = x < -4 || x >= P ? n.toExponential(P - 1).replace(/\.?0+e/, 'e').replace(/e([+-])(\d)$/, 'e$10$2') : n.toFixed(Math.max(0, P - 1 - x)); if (s.includes('.') && !s.includes('e')) s = s.replace(/\.?0+$/, ''); if (c === 'G') s = s.toUpperCase(); }
      if (flags.includes('#') && n && /[xX]/.test(c)) sign += '0' + c; if (dot && /[dDiuUxXoO]/.test(c)) s = s.padStart(p, '0'); else if (flags.includes('0') && !flags.includes('-') && width) s = s.padStart(Number(width) - sign.length, '0');
    }
    s = sign + s; return width ? flags.includes('-') ? s.padEnd(Number(width)) : s.padStart(Number(width)) : s;
  });
}

const $NSLog = (...a) => log($format(...a));

// ---- blocks, timers, animations ----
// A block for iOS. It is told no arguments, and gives nothing back.
function $block(fn) { if (fn === null || fn === undefined) return null; if ($isRemote(fn)) return fn; if (typeof callback !== 'function') throw new Error('a block cannot be given to iOS while jinsb runs the script: switch "Stay without jinsb" on'); return callback(() => fn()); }

function $timer(seconds, repeats, fn, info) { const t = new $Object($Timer); t.valid = true; t.info = info === undefined ? null : info; if (repeats) t.stop = every(seconds, () => { if (t.valid) fn(t); }); else after(seconds, () => { if (t.valid) { t.valid = false; fn(t); } }); return t; }

const $Timer = new $Class('NSTimer', null, {}, {}, { 'invalidate': t => { t.valid = false; if (t.stop) t.stop(); }, 'isValid': t => t.valid, 'userInfo': t => t.info, 'setTolerance:': () => undefined, 'fire': () => undefined }, {}, {});

function $animate(seconds, delay, options, fn, done) {
  const c = $c('UIView'); c.beginAnimations_context_(null, null); try { c.setAnimationDuration_(seconds); if (delay) c.setAnimationDelay_(delay); c.setAnimationCurve_((options >> 16) & 3); if (options & 4) c.setAnimationBeginsFromCurrentState_(true); if (options & 8) c.setAnimationRepeatCount_(1e9); if (options & 16) c.setAnimationRepeatAutoreverses_(true); if (fn) fn(); } finally { c.commitAnimations(); }
  if (done) after(seconds + delay, () => done(true));
}

// dispatch_source_t, as a timer
function $sourceTimer(s, start, interval) { s.start = start; s.interval = interval / 1e9; }

function $sourceGo(s) { if (s.on || s.over) return; s.on = true; const fire = () => { if (!s.over && s.on && s.fn) s.fn(); }; after(s.start, () => { fire(); if (!s.over && s.interval > 0 && s.interval < 1e9) s.stop = every(s.interval, fire); }); }

function $sourceEnd(s) { if (s.over) return; s.over = true; if (s.stop) s.stop(); if (s.cancel) s.cancel(); }

// ---- notifications ----
let $observers = 0;

function $listen(center, name, from, fn) {
  if (typeof newClass !== 'function') throw new Error('notifications cannot be observed while jinsb runs the script: switch "Stay without jinsb" on');
  const o = newClass($ID + '_observer' + $observers++, 'NSObject', { 'got:': ['v@:@', (self, orig, note) => { fn(note); }] }).alloc().init(); $listen.all.push(o); center.addObserver_selector_name_object_(o, 'got:', name, from); return o;
}

$listen.all = [];

function $observe(center, observer, fn, name) {        // CFNotificationCenterAddObserver: a change of the settings in jinsb is what the settings of a tweak would post
  const call = () => fn(null, observer, name, null, null); if (center !== 'darwin') { $listen($c('NSNotificationCenter').defaultCenter(), name, null, call); return; }
  if (!$observe.fns.includes(fn)) { $observe.fns.push(fn); onPrefs(call); } if (typeof onPost === 'function') onPost(name, call);
}

$observe.fns = [];

// ---- settings: NSUserDefaults, CFPreferences and the plist of the tweak are its settings in jinsb ----
const $prefValue = k => { const v = pref(k), c = $CHOICES[k]; return c && v !== null && v in c ? c[v] : v === undefined ? null : v; };

const $prefs = new $Object(new $Class('NSUserDefaults', null, {}, {}, {
  'objectForKey:': (p, k) => p.get(k), 'valueForKey:': (p, k) => p.get(k), 'objectForKeyedSubscript:': (p, k) => p.get(k), 'stringForKey:': (p, k) => { const v = p.get(k); return v === null ? null : $text(v); }, 'arrayForKey:': (p, k) => p.get(k), 'dictionaryForKey:': (p, k) => p.get(k),
  'boolForKey:': (p, k) => !!$m(p.get(k), 'boolValue'), 'integerForKey:': (p, k) => $m(p.get(k), 'integerValue') || 0, 'floatForKey:': (p, k) => $m(p.get(k), 'doubleValue') || 0, 'doubleForKey:': (p, k) => $m(p.get(k), 'doubleValue') || 0,
  'registerDefaults:': (p, d) => { Object.assign(p.defaults, d); }, 'synchronize': () => true, 'dictionaryRepresentation': p => p.all(), 'persistentDomainForName:': p => p.all(), 'removeObjectForKey:': () => undefined,
}, {}, {}));

Object.assign($prefs, { defaults: {}, all: () => { const d = { ...$prefs.defaults }; for (const k of $KEYS) { const v = $prefValue(k); if (v !== null) d[k] = v; } return d; }, get: k => { const v = $prefValue(k); return v !== null ? v : $get($prefs.defaults, k); } });

for (const t of ['Object', 'Bool', 'Integer', 'Float', 'Double', 'Value']) $prefs.$class.methods['set' + t + ':forKey:'] = (p, v, k) => { if (v !== null) setPref(k, t === 'Bool' ? !!v : v); };

const $choice = k => { const l = $OPTIONS[k]; return l ? Math.max(0, l.indexOf(pref(k))) : 0; };

// ---- values of its own on an object of iOS: a table of iOS that does not keep the object, and forgets it when it goes away ----
const $tables = new Map(), $kept = [];

function $table(key) { let t = $tables.get(key); if (!t) $tables.set(key, t = $c('NSMapTable').mapTableWithKeyOptions_valueOptions_(5 | 512, 0)); return t; }

function $setAssoc(o, key, v) { if (o === null || o === undefined) return; if (o instanceof $Object || o instanceof $Class) { o['$a' + key] = v; return; } if (v === null || v === undefined) { $table(key).removeObjectForKey_(o); return; }
  if (v instanceof $Object || typeof v === 'function' || Array.isArray(v) || $isDict(v)) { let i = $kept.indexOf(v); if (i < 0) i = $kept.push(v) - 1; v = '$kept:' + i; } $table(key).setObject_forKey_(v, o); }

function $getAssoc(o, key) { if (o === null || o === undefined) return null; if (o instanceof $Object || o instanceof $Class) return o['$a' + key] === undefined ? null : o['$a' + key]; const v = $table(key).objectForKey_(o); return typeof v === 'string' && v.startsWith('$kept:') ? $kept[Number(v.slice(6))] : v; }

// ---- variables of an object ----
const $ivar = (o, name) => { if (o === null || o === undefined) return null; if (o instanceof $Object) return o[name]; return o.valueForKey_(name); };

const $setIvar = (o, name, v) => { if (o instanceof $Object) o[name] = v; else if (o !== null && o !== undefined) o.setValue_forKey_($out(v), name); return v; };

// ---- hooks ----
function $add(name, sel, types, fn) {     // %new: iOS can send the message too, where the script lives in SpringBoard
  if (!$c(name)) { log('no class ' + name); return; } if (!$added.has(sel)) $added.set(sel, []); $added.get(sel).push([name, fn]);
  if (typeof newClass === 'function') newClass(name, 'NSObject', { [sel]: [types, (self, orig, ...a) => $out(fn(self, ...a))] });
}

const $name = (given, name) => given && given[name] ? String(given[name]) : name;

// ---- C ----
const $ref = (get, set) => ({ get v() { return get(); }, set v(x) { set(x); } });

const $put = (a, at, v) => { for (let i = 0; i < v.length; i++) a[at + i] = v[i]; return v; };

const $bits = (op, a, b, unsigned) => { a = BigInt(Math.trunc(a)); b = BigInt(Math.trunc(b)); const r = op === '&' ? a & b : op === '|' ? a | b : op === '^' ? a ^ b : op === '<<' ? a << b : a >> b; return Number(unsigned ? BigInt.asUintN(64, r) : BigInt.asIntN(64, r)); };

const $C_CGRectGetWidth = r => Math.abs(r[2]);

const $C_CGRectGetHeight = r => Math.abs(r[3]);

const $C_CGRectStandardize = r => [Math.min(r[0], r[0] + r[2]), Math.min(r[1], r[1] + r[3]), Math.abs(r[2]), Math.abs(r[3])];

const $C_CGRectGetMinX = r => $C_CGRectStandardize(r)[0];

const $C_CGRectGetMinY = r => $C_CGRectStandardize(r)[1];

const $C_CGRectGetMaxX = r => Math.max(r[0], r[0] + r[2]);

const $C_CGRectGetMaxY = r => Math.max(r[1], r[1] + r[3]);

const $C_CGRectGetMidX = r => r[0] + r[2] / 2;

const $C_CGRectGetMidY = r => r[1] + r[3] / 2;

const $C_CGRectInset = (r, x, y) => { const s = $C_CGRectStandardize(r); return [s[0] + x, s[1] + y, s[2] - 2 * x, s[3] - 2 * y]; };

const $C_CGRectOffset = (r, x, y) => [r[0] + x, r[1] + y, r[2], r[3]];

const $C_CGRectIntegral = r => { const x = Math.floor(r[0]), y = Math.floor(r[1]); return [x, y, Math.ceil(r[0] + r[2]) - x, Math.ceil(r[1] + r[3]) - y]; };

const $C_CGRectIsEmpty = r => !(r[2] && r[3]) || r[0] === Infinity;

const $C_CGRectIsNull = r => r[0] === Infinity || r[1] === Infinity;

const $equalNumbers = (a, b) => a.every((x, i) => x === b[i]);

const $C_CGRectEqualToRect = $equalNumbers, $C_CGPointEqualToPoint = $equalNumbers, $C_CGSizeEqualToSize = $equalNumbers, $C_UIEdgeInsetsEqualToEdgeInsets = $equalNumbers, $C_CGAffineTransformEqualToTransform = $equalNumbers, $C_NSEqualRanges = $equalNumbers;

const $C_CGRectContainsPoint = (r, p) => { const s = $C_CGRectStandardize(r); return p[0] >= s[0] && p[0] < s[0] + s[2] && p[1] >= s[1] && p[1] < s[1] + s[3]; };

const $C_CGRectIntersection = (a, b) => { const p = $C_CGRectStandardize(a), q = $C_CGRectStandardize(b), x = Math.max(p[0], q[0]), y = Math.max(p[1], q[1]), w = Math.min(p[0] + p[2], q[0] + q[2]) - x, h = Math.min(p[1] + p[3], q[1] + q[3]) - y; return w < 0 || h < 0 ? [Infinity, Infinity, 0, 0] : [x, y, w, h]; };

const $C_CGRectIntersectsRect = (a, b) => $C_CGRectIntersection(a, b)[0] !== Infinity;

const $C_CGRectUnion = (a, b) => { const p = $C_CGRectStandardize(a), q = $C_CGRectStandardize(b), x = Math.min(p[0], q[0]), y = Math.min(p[1], q[1]); return [x, y, Math.max(p[0] + p[2], q[0] + q[2]) - x, Math.max(p[1] + p[3], q[1] + q[3]) - y]; };

const $C_CGRectContainsRect = (a, b) => $equalNumbers($C_CGRectUnion(a, b), $C_CGRectStandardize(a));

const $C_UIEdgeInsetsInsetRect = (r, i) => [r[0] + i[1], r[1] + i[0], r[2] - i[1] - i[3], r[3] - i[0] - i[2]];

const $C_CGAffineTransformMakeRotation = a => [Math.cos(a), Math.sin(a), -Math.sin(a), Math.cos(a), 0, 0];

const $C_CGAffineTransformConcat = (a, b) => [a[0] * b[0] + a[1] * b[2], a[0] * b[1] + a[1] * b[3], a[2] * b[0] + a[3] * b[2], a[2] * b[1] + a[3] * b[3], a[4] * b[0] + a[5] * b[2] + b[4], a[4] * b[1] + a[5] * b[3] + b[5]];

const $C_CGAffineTransformScale = (t, x, y) => $C_CGAffineTransformConcat([x, 0, 0, y, 0, 0], t);

const $C_CGAffineTransformTranslate = (t, x, y) => $C_CGAffineTransformConcat([1, 0, 0, 1, x, y], t);

const $C_CGAffineTransformRotate = (t, a) => $C_CGAffineTransformConcat($C_CGAffineTransformMakeRotation(a), t);

const $C_CGAffineTransformInvert = t => { const d = t[0] * t[3] - t[1] * t[2]; return d ? [t[3] / d, -t[1] / d, -t[2] / d, t[0] / d, (t[2] * t[5] - t[3] * t[4]) / d, (t[1] * t[4] - t[0] * t[5]) / d] : t; };

const $C_CGAffineTransformIsIdentity = t => $equalNumbers(t, [1, 0, 0, 1, 0, 0]);

const $C_CGPointApplyAffineTransform = (p, t) => [p[0] * t[0] + p[1] * t[2] + t[4], p[0] * t[1] + p[1] * t[3] + t[5]];

const $C_CATransform3DConcat = (a, b) => a.map((_, i) => { const r = i >> 2, c = i & 3; return a[r * 4] * b[c] + a[r * 4 + 1] * b[4 + c] + a[r * 4 + 2] * b[8 + c] + a[r * 4 + 3] * b[12 + c]; });

const $C_CATransform3DMakeTranslation = (x, y, z) => [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, x, y, z, 1];

const $C_CATransform3DMakeScale = (x, y, z) => [x, 0, 0, 0, 0, y, 0, 0, 0, 0, z, 0, 0, 0, 0, 1];

const $C_CATransform3DMakeRotation = (a, x, y, z) => { const l = Math.hypot(x, y, z); if (!l) return [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]; x /= l; y /= l; z /= l; const c = Math.cos(a), s = Math.sin(a), t = 1 - c; return [t * x * x + c, t * x * y + s * z, t * x * z - s * y, 0, t * x * y - s * z, t * y * y + c, t * y * z + s * x, 0, t * x * z + s * y, t * y * z - s * x, t * z * z + c, 0, 0, 0, 0, 1]; };

const $C_CATransform3DTranslate = (t, x, y, z) => $C_CATransform3DConcat($C_CATransform3DMakeTranslation(x, y, z), t);

const $C_CATransform3DScale = (t, x, y, z) => $C_CATransform3DConcat($C_CATransform3DMakeScale(x, y, z), t);

const $C_CATransform3DRotate = (t, a, x, y, z) => $C_CATransform3DConcat($C_CATransform3DMakeRotation(a, x, y, z), t);

const $C_CATransform3DMakeAffineTransform = t => [t[0], t[1], 0, 0, t[2], t[3], 0, 0, 0, 0, 1, 0, t[4], t[5], 0, 1];

const $C_NSStringFromCGRect = r => '{{' + r[0] + ', ' + r[1] + '}, {' + r[2] + ', ' + r[3] + '}}';

const $C_NSStringFromCGPoint = p => '{' + p[0] + ', ' + p[1] + '}', $C_NSStringFromCGSize = $C_NSStringFromCGPoint, $C_NSStringFromRange = $C_NSStringFromCGPoint;

const $C_arc4random_uniform = n => Math.floor(Math.random() * n), $C_arc4random = () => Math.floor(Math.random() * 2 ** 32);

const $C_fmod = (a, b) => a % b, $C_fmodf = $C_fmod, $C_remainder = (a, b) => { const q = a / b, n = Math.round(q); return a - b * (Math.abs(q % 1) === 0.5 && n % 2 ? n - 1 : n); };

const $C_round = v => v < 0 ? -Math.round(-v) : Math.round(v), $C_roundf = $C_round, $C_lround = $C_round, $C_lroundf = $C_round;

const $C_strcmp = (a, b) => $order(a, b), $C_strncmp = (a, b, n) => $order(a.slice(0, n), b.slice(0, n)), $C_strstr = (a, b) => { const i = a.indexOf(b); return i < 0 ? null : a.slice(i); }, $C_strlen = s => unescape(encodeURIComponent(s)).length;

const $C_CACurrentMediaTime = () => $c('NSProcessInfo').processInfo().systemUptime();

const $C_class_getSuperclass = c => c instanceof $Class ? c.up || $c('NSObject') : $m(c, 'superclass');

const $C_UIImagePNGRepresentation = () => { throw new Error('UIImagePNGRepresentation is not possible in a script'); };
