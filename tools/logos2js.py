#!/usr/bin/env python3
# logos2js.py Tweak.x [-o tweak.js]                       one Logos file -> the script of a source's tweak
# logos2js.py <Theos project> -o my_source/tweaks/<Name>  the whole project: tweak.js, and package.json from "control" and the
#                                                         preference bundle's Root.plist (a package.json that is there stays)
#
# A tweak of a source is loaded while the phone runs, and iOS runs no unsigned machine code: it has to be a script. This
# writes that script from the Logos source. clang reads the source (so types, macros, properties and enums are what the
# compiler takes them for), and its syntax tree is written down as JavaScript. Needs Xcode, or clang and an iPhoneOS SDK in
# $THEOS/sdks. What a script cannot do is an error with file and line, never left out silently.
import argparse, json, os, plistlib, re, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
RUNTIME = open(os.path.join(HERE, 'logos2js_runtime.js'), encoding='utf-8').read()
CONSTANTS = json.load(open(os.path.join(HERE, 'logos2js_constants.json'), encoding='utf-8')) if os.path.isfile(os.path.join(HERE, 'logos2js_constants.json')) else {}

class Stop(Exception): pass

# ------------------------------------------------------------------ Logos -> Objective-C
def blank(src):
    """The source with comments and the inside of strings as spaces: same length, same lines."""
    out, i, n = list(src), 0, len(src)
    def wipe(a, b):
        for k in range(a, min(b, n)):
            if out[k] != '\n': out[k] = ' '
    while i < n:
        c = src[i]
        if src.startswith('//', i): j = src.find('\n', i); j = n if j < 0 else j; wipe(i, j); i = j
        elif src.startswith('/*', i): j = src.find('*/', i + 2); j = n if j < 0 else j + 2; wipe(i, j); i = j
        elif c in '"\'':
            j = i + 1
            while j < n and src[j] != c and src[j] != '\n': j += 2 if src[j] == '\\' else 1
            wipe(i + 1, j); i = j + 1
        else: i += 1
    return ''.join(out)

PAIRS = {'(': ')', '{': '}', '[': ']'}
def closing(text, i):
    """The index of the bracket that closes the one at i."""
    depth, a, b = 0, text[i], PAIRS[text[i]]
    for k in range(i, len(text)):
        if text[k] == a: depth += 1
        elif text[k] == b:
            depth -= 1
            if not depth: return k
    return -1

def split_args(text, mask):
    out, depth, last = [], 0, 0
    for i, c in enumerate(mask):
        if c in '([{': depth += 1
        elif c in ')]}': depth -= 1
        elif c == ',' and not depth: out.append(text[last:i].strip()); last = i + 1
    out.append(text[last:].strip()); return [a for a in out if a]

class Logos:
    """One file: .code is Objective-C (each line where it was), .hooks says what belongs to what."""
    def __init__(self, path, tag):
        self.path, self.tag, self.hooks, self.ctors, self.props, self.errors, self.inits = path, tag, [], [], [], [], set()
        self.src = open(path, encoding='utf-8').read().replace('\r\n', '\n'); self.mask = blank(self.src)
        self.code = self.convert() if path.endswith(('.x', '.xm')) else self.body(0, len(self.src), None)
    def line(self, at): return self.src.count('\n', 0, at) + 1
    def fail(self, at, text): self.errors.append(f'{self.path}:{self.line(at)}: {text}')
    def body(self, a, b, hook):
        """Code between a and b, with the directives inside it replaced."""
        src, mask, out, i = self.src, self.mask, [], a
        for m in re.finditer(r'%(orig|init|c|log|ctor|hook|new|hookf|group|end|dtor|subclass|property|config)\b|\bMSHookIvar\s*<', mask[:b]):
            if m.start() < i: continue
            at, word = m.start(), m.group(1); end = m.end(); args, argmask = None, ''
            if word is None:                                   # MSHookIvar<type>(object, "name")
                k, depth = end, 1
                while k < b and depth: depth += {'<': 1, '>': -1}.get(mask[k], 0); k += 1
                o = mask.find('(', k); c = closing(mask, o); parts = split_args(src[o + 1:c], mask[o + 1:c])
                if len(parts) != 2: self.fail(at, 'MSHookIvar takes an object and a name'); continue
                out += [src[i:at], f'(*({src[end:k - 1]} *)__l2j_ivar((id)({self.inner(o + 1, c, hook, 0)}), {parts[1]}))' + '\n' * src.count('\n', at, c)]; i = c + 1; continue
            o = re.compile(r'\s*\(').match(mask, end, b)
            if o and word in ('orig', 'init', 'c', 'log'): c = closing(mask, o.end() - 1); args, argmask, end = src[o.end():c], mask[o.end():c], c + 1
            out.append(src[i:at]); lines = '\n' * src.count('\n', at, end); i = end
            if word == 'orig':
                if not hook: self.fail(at, '%orig outside of a hooked method'); continue
                if args is None: out.append(f'__l2j_bare{hook["n"]}()' + lines)
                else: out.append(f'__l2j_orig{hook["n"]}({self.inner(o.end(), end - 1, hook)})')
            elif word == 'c':
                name = args.strip(); out.append(f'((Class)object_getClass((id)objc_getClass("{name[1:]}")))' if name[0] == '+' else f'objc_getClass("{name.lstrip("-")}")')
            elif word == 'log': out.append(f'NSLog(@"{hook["title"] if hook else ""}")')
            elif word == 'init':
                parts = split_args(args or '', argmask); group = '_ungrouped'
                if parts and '=' not in parts[0]: group = parts.pop(0)
                self.inits.add(group); given = []
                for p in parts:
                    k, v = p.split('=', 1); given.append(f'@"{k.strip()}", (id)({self.plain(v.strip())})')
                out.append(f'__l2j_init(@"{group}"{"".join(", " + g for g in given)}, nil)' + lines)
            else: self.fail(at, f'%{word} is not expected here')
        out.append(src[i:b]); return ''.join(out)
    def plain(self, text): return re.sub(r'%c\(\s*[-+]?(\w+)\s*\)', r'objc_getClass("\1")', text)
    def inner(self, a, b, hook, n=None):
        """An argument list, directives replaced (n: only that argument)."""
        text = self.body(a, b, hook); return text if n is None else split_args(text, blank(text))[n]
    def convert(self):
        src, mask, out, i, group, hook, where = self.src, self.mask, [], 0, '_ungrouped', None, []
        new = None; token = re.compile(r'%(\w+)|^[ \t]*[-+][ \t]*\(', re.M)
        while True:
            m = token.search(mask, i)
            if not m: break
            word, at = m.group(1), m.start()
            if word is None:                                   # a method
                if not hook: out.append(src[i:m.end()]); i = m.end(); continue        # (an @interface or @implementation)
                start = mask.index('-' if '-' in m.group() else '+', at); brace, semi = mask.find('{', start), mask.find(';', start)
                if brace < 0 or 0 <= semi < brace: self.fail(at, 'a method without a body'); i = m.end(); continue
                end = closing(mask, brace)
                if end < 0: self.fail(at, 'the method does not end'); break
                out.append(self.between(i, at)); out.append(self.method(start, brace, end, hook, group, new)); new = None; i = end + 1; continue
            rest = lambda pattern: re.compile(pattern).match(mask, m.end())
            if word == 'hook':
                n = rest(r'\s+([\w$.]+)'); out.append(self.between(i, at)); hook = n.group(1); where.append('hook'); i = n.end()
                if not re.search(r'@interface\s+' + re.escape(hook) + r'\b', mask): out.append(f'@class {hook};')
            elif word == 'group': n = rest(r'\s+(\w+)'); out.append(self.between(i, at)); group = n.group(1); where.append('group'); i = n.end()
            elif word == 'end':
                if not where: self.fail(at, '%end without a beginning'); i = m.end(); continue
                out.append(self.between(i, at)); i = m.end()
                if where.pop() == 'hook': hook = None
                else: group = '_ungrouped'
            elif word == 'new':
                out.append(self.between(i, at)); i = m.end(); new = True; o = rest(r'\s*\(')
                if o: i = closing(mask, o.end() - 1) + 1; out.append('\n' * src.count('\n', m.end(), i))
            elif word in ('ctor', 'dtor'):
                brace = mask.find('{', at); end = closing(mask, brace); n = len(self.ctors); out.append(self.between(i, at))
                if word == 'ctor': name = f'ctor_{self.tag}_{n}'; self.ctors.append(name); out.append(f'static void {name}(void) ' + '\n' * src.count('\n', at, brace) + self.body(brace, end + 1, None))
                else: out.append('\n' * src.count('\n', at, end))         # (SpringBoard ends: nothing is left to undo)
                i = end + 1
            elif word == 'property':
                n = rest(r'\s*(?:\(([^)]*)\))?\s*([^;]+?)\s*(\w+)\s*;'); out.append(self.between(i, at))
                if not n or not hook: self.fail(at, '%property belongs into a %hook: %property (nonatomic, retain) Type *name;'); i = m.end(); continue
                attributes = dict((a.strip().split('=') + [''])[:2] for a in (n.group(1) or '').split(',') if a.strip()); name = n.group(3)
                self.props.append(dict(cls=hook, name=name, type=n.group(2), getter=attributes.get('getter', name).strip(), setter=attributes.get('setter', 'set' + name[0].upper() + name[1:] + ':').strip()))
                out.append(f'typedef {n.group(2)} __l2j_prop{self.tag}_{len(self.props) - 1};' + '\n' * src.count('\n', at, n.end())); i = n.end()
            elif word in ('hookf', 'subclass'):
                self.fail(at, {'hookf': '%hookf: a C function cannot be hooked from a script', 'subclass': '%subclass is not possible in a script'}[word]); i = m.end()
            elif word == 'config': n = rest(r'\s*\([^)]*\)'); out.append(self.between(i, at)); i = n.end()
            elif hook is None and word in ('init', 'c', 'log', 'orig'): out.append(src[i:m.end()]); i = m.end()       # inside a plain function: body() below replaces it
            else: out.append(src[i:m.end()]); i = m.end()
            if out and out[-1].endswith('%' + word): out[-1] = out[-1][:-len(word) - 1]; i = self.directive(at, out)
        out.append(self.between(i, len(src)))
        if where: self.errors.append(f'{self.path}: %{where[-1]} without %end')
        return ''.join(out)
    def directive(self, at, out):
        """A directive in a plain function of a .x file: up to the end of its brackets."""
        o = re.compile(r'%\w+\s*\(').match(self.mask, at); end = closing(self.mask, o.end() - 1) + 1 if o else re.compile(r'%\w+').match(self.mask, at).end()
        out.append(self.body(at, end, None)); return end
    def between(self, a, b): return self.body(a, b, None)
    def method(self, start, brace, end, hook, group, new):
        src, mask = self.src, self.mask; head = mask[start:brace]; o = head.index('('); c = closing(head, o); text = src[start:brace]
        ret, i, parts = text[o + 1:c].strip(), c + 1, []
        piece = re.compile(r'\s*([\w$]*)\s*:\s*')
        while True:
            m = piece.match(head, i)
            if not m: break
            i = m.end(); typ = 'id'
            if i < len(head) and head[i] == '(': e = closing(head, i); typ = text[i + 1:e].strip(); i = e + 1
            n = re.compile(r'\s*(?:__unused\s+)?([\w$]+)').match(head, i); parts.append((m.group(1), typ, n.group(1))); i = n.end()
        sel = ''.join(p[0] + ':' for p in parts) if parts else re.match(r'\s*([\w$]+)', head[i:]).group(1)
        n = f'{self.tag}_{len(self.hooks)}'; meta = text[0] == '+'; title = f'{text[0]}[{hook} {sel}]'
        h = dict(n=n, cls=hook, meta=meta, sel=sel, group=group, new=bool(new), line=self.line(start), title=title, path=self.path); self.hooks.append(h)
        who = 'Class ' if meta else f'{hook} *'; args = ''.join(f', {t} {p}' if '(^' not in t else ', ' + t.replace('(^', f'(^{p}', 1) for _, t, p in parts)
        plain = ', '.join(t for _, t, _ in parts) or 'void'
        return (f'{ret} __l2j_bare{n}(void); {ret} __l2j_orig{n}({plain}); static {ret} __l2j_hook{n}({who}self, SEL _cmd{args}) '.replace('\n', ' ') + '\n' * text.count('\n') + self.body(brace, end + 1, h))

PRELUDE = '''
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#include <objc/runtime.h>
#include <objc/message.h>
#include <notify.h>
#include <math.h>
#include "substrate.h"
#define JINSB 1
#define RL_TWEAK_H 1
#ifdef __cplusplus
extern "C" {
#endif
void *__l2j_ivar(id object, const char *name); void __l2j_init(NSString *group, ...);
// The settings of package.json, as the tweaks of jinsb itself read them (the first name is not used here)
id rl_pref(const char *tweak, const char *key); BOOL rl_pref_bool(const char *tweak, const char *key); double rl_pref_double(const char *tweak, const char *key);
NSString *rl_pref_string(const char *tweak, const char *key); int rl_pref_choice(const char *tweak, const char *key); void rl_pref_changed(const char *tweak, void (^handler)(void));
NSArray *rl_find_views(const char *class_name);
// The same, and what only a script of jinsb has: #ifdef JINSB
id jinsb_pref(NSString *key); void jinsb_setPref(NSString *key, id value); void jinsb_onPrefs(void (^handler)(void)); void jinsb_onSwitch(void (^handler)(BOOL on)); NSArray *jinsb_views(NSString *className);
#ifdef __cplusplus
}
#endif
'''
SUBSTRATE = '''#pragma once
#ifdef __cplusplus
extern "C" {
#endif
void MSHookMessageEx(Class _class, SEL message, IMP hook, IMP *old); void MSHookFunction(void *symbol, void *hook, void **old);
#ifdef __cplusplus
}
#endif
'''

# ------------------------------------------------------------------ clang
def toolchain():
    def run(*a):
        try: return subprocess.run(a, capture_output=True, text=True).stdout.strip()
        except OSError: return ''
    sdk = run('xcrun', '--sdk', 'iphoneos', '--show-sdk-path'); theos = os.environ.get('THEOS') or os.path.expanduser('~/theos')
    if sdk and os.path.isdir(sdk): return [run('xcrun', '--sdk', 'iphoneos', '--find', 'clang') or 'clang'], sdk, theos
    sdks = os.path.join(theos, 'sdks'); found = sorted(d for d in os.listdir(sdks) if d.startswith('iPhoneOS')) if os.path.isdir(sdks) else []
    if not found or not shutil.which('clang'): raise Stop('needs Xcode, or clang and an iPhoneOS SDK in $THEOS/sdks')
    return ['clang'], os.path.join(sdks, found[-1]), theos

def compile_tree(logos, folder, tools):
    clang, sdk, theos = tools; cpp = logos.path.endswith(('.xm', '.mm')); base = os.path.join(folder, f'unit{logos.tag}' + ('.mm' if cpp else '.m')); stub = os.path.join(folder, 'stub'); os.makedirs(stub, exist_ok=True)
    open(os.path.join(stub, 'substrate.h'), 'w').write(SUBSTRATE)
    first = PRELUDE + f'#line 1 "{logos.path}"\n'; text = first + logos.code + '\n'; open(base, 'w', encoding='utf-8').write(text)
    flags = ['-target', 'arm64-apple-ios15.0', '-isysroot', sdk, '-fmodules', f'-fmodules-cache-path={os.path.join(tempfile.gettempdir(), "logos2js-modules")}', '-fblocks', '-fobjc-weak', '-std=' + ('gnu++17' if cpp else 'gnu11'), '-I', stub, '-I', os.path.dirname(os.path.abspath(logos.path)), '-w', '-Wno-error',
             '-Wno-int-conversion', '-Wno-incompatible-pointer-types', '-Wno-implicit-function-declaration', '-DTHEOS_PACKAGE_INSTALL_PREFIX="/var/jb"', '-ferror-limit=30', '-fno-caret-diagnostics']
    for d in (os.path.join(theos, 'vendor', 'include'), os.path.join(theos, 'include')):
        if os.path.isdir(d): flags += ['-idirafter', d]
    r = subprocess.run(clang + flags + ['-fsyntax-only', '-Xclang', '-ast-dump=json', base], capture_output=True, text=True)
    if r.returncode or not r.stdout: raise Stop(re.sub(r'\b__l2j_(bare|orig)[\d_]+', '%orig', r.stderr.strip()))
    tree = json.loads(r.stdout); logos.offset = len(first.encode()); logos.bytes = text.encode(); names = set()
    def enums(n):
        if isinstance(n, dict):
            d = n.get('referencedDecl')
            if d and d.get('kind') == 'EnumConstantDecl': names.add(d['name'])
            for c in n.get('inner', []): enums(c)
    enums(tree); values = {}
    if names:                                                  # the numbers behind the names: clang works them out
        ext = base.replace('unit', 'values'); order = sorted(names); open(ext, 'w', encoding='utf-8').write(text + ''.join(f'\nlong long __l2j_e{i} = (long long){n};' for i, n in enumerate(order)) + '\n')
        r = subprocess.run(clang + flags + ['-S', '-emit-llvm', '-o', '-', ext], capture_output=True, text=True)
        for m in re.finditer(r'^@__l2j_e(\d+) = .*?global i64 (-?\d+)', r.stdout, re.M): values[order[int(m.group(1))]] = int(m.group(2))
    logos.enums = values; return tree

# ------------------------------------------------------------------ types
D2 = lambda *n: [(x, 'double') for x in n]
STRUCTS = {
    'CGPoint': D2('x', 'y'), 'CGSize': D2('width', 'height'), 'CGVector': D2('dx', 'dy'), 'CGRect': [('origin', 'CGPoint'), ('size', 'CGSize')], 'CGAffineTransform': D2('a', 'b', 'c', 'd', 'tx', 'ty'),
    'UIEdgeInsets': D2('top', 'left', 'bottom', 'right'), 'NSDirectionalEdgeInsets': D2('top', 'leading', 'bottom', 'trailing'), 'UIOffset': D2('horizontal', 'vertical'), '_NSRange': [('location', 'unsigned long'), ('length', 'unsigned long')], 'CFRange': [('location', 'long'), ('length', 'long')],
    'CATransform3D': D2(*[f'm{i}{j}' for i in range(1, 5) for j in range(1, 5)]),
}
INTS = {'char': 8, 'signed char': 8, 'unsigned char': -8, 'short': 16, 'unsigned short': -16, 'int': 32, 'unsigned int': -32, 'long': 64, 'unsigned long': -64, 'long long': 64, 'unsigned long long': -64}
CODES = {'char': 'c', 'signed char': 'c', 'unsigned char': 'C', 'short': 's', 'unsigned short': 'S', 'int': 'i', 'unsigned int': 'I', 'long': 'q', 'unsigned long': 'Q', 'long long': 'q', 'unsigned long long': 'Q', 'float': 'f', 'double': 'd', 'bool': 'B', 'void': 'v'}
def clean(t):
    t = re.sub(r'\b(const|volatile|__strong|__weak|__unsafe_unretained|__autoreleasing|__kindof|_Nonnull|_Nullable|_Null_unspecified|_Nullable_result|restrict|register)\b', ' ', t); t = re.sub(r'__attribute__\(\(.*?\)\)', ' ', t)
    t = re.sub(r'\s+', ' ', t).strip(); t = re.sub(r'^(struct|enum|class) ', '', t); return {'_Bool': 'bool', 'BOOL': 'bool', 'NSRange': '_NSRange', 'CGFloat': 'double', 'NSInteger': 'long', 'NSUInteger': 'unsigned long', 'unichar': 'unsigned short'}.get(t, t)
def typ(n):
    t = n.get('type', {}) if 'kind' in n or 'type' in n else n; return clean(t.get('desugaredQualType') or t.get('qualType') or '')
def kind(t):
    if t in STRUCTS: return 'struct'
    if re.search(r'\[\d*\]$', t): return 'array'
    if t.endswith('*') or '(^' in t or '(*' in t or '&' in t or t in ('id', 'Class', 'SEL', 'IMP', 'instancetype', 'Protocol', 'objc_selector', 'nullptr_t', 'std::nullptr_t') or t.startswith(('id<', 'Class<')) or t.endswith('<pseudo-object type>'): return 'obj'
    if t in ('bool', 'void'): return t
    return 'num' if t in ('float', 'double', 'long double') else 'int'
def size(t): return sum(size(x) for _, x in STRUCTS[t]) if t in STRUCTS else 1
def zero(t):
    k = kind(t)
    if k == 'array': m = re.match(r'(.*?)\s*\[(\d*)\]', t); return '[' + ', '.join([zero(m.group(1).strip())] * int(m.group(2) or 0)) + ']'
    return {'struct': lambda: '[' + ', '.join(['0'] * size(t)) + ']', 'obj': lambda: 'null', 'bool': lambda: 'false', 'void': lambda: 'undefined'}.get(k, lambda: '0')()
def encoding(t):
    if t in STRUCTS: return '{' + t + '=' + ''.join(encoding(x) for _, x in STRUCTS[t]) + '}'
    if t == 'Class': return '#'
    if t in ('SEL', 'objc_selector *'): return ':'
    if '(^' in t: return '@?'
    if t in ('char *',): return '*'
    if kind(t) == 'obj': return '^v' if t == 'void *' or re.match(r'(CG|__CV|__IO)\w+ \*', t) else '@'
    return CODES.get(t, 'q')

# ------------------------------------------------------------------ the tree -> JavaScript
class E(str):                                                  # an expression and how tightly it binds
    def __new__(cls, text, p=20): s = str.__new__(cls, text); s.p = p; return s
def W(e, p): return e if getattr(e, 'p', 20) >= p else E('(' + e + ')')
BINARY = {'*': 13, '/': 13, '%': 13, '+': 12, '-': 12, '<<': 11, '>>': 11, '<': 10, '>': 10, '<=': 10, '>=': 10, '==': 9, '!=': 9, '&': 8, '^': 7, '|': 6, '&&': 5, '||': 4}
RESERVED = set('''var let function new class delete this in typeof instanceof export import default void with yield await async arguments eval null true false undefined NaN Infinity const catch finally throw try debugger enum extends super static interface package private protected public implements
    cls hook always filter views after every pref setPref onPrefs onSwitch whenGone traffic post quit newClass onPost callback log device orig Math Number String Object Array Map Set Date BigInt RegExp JSON Error Symbol Proxy isNaN parseInt parseFloat globalThis unescape encodeURIComponent decodeURIComponent'''.split())
WRAPPERS = {'ParenExpr', 'ExprWithCleanups', 'ConstantExpr', 'MaterializeTemporaryExpr', 'CXXBindTemporaryExpr', 'FullExpr', 'ObjCBridgedCastExpr', 'SubstNonTypeTemplateParmExpr', 'CXXFunctionalCastExpr', 'ObjCIndirectCopyRestoreExpr'}
CASTS = {'ImplicitCastExpr', 'CStyleCastExpr', 'CXXStaticCastExpr', 'CXXFunctionalCastExpr', 'CXXReinterpretCastExpr', 'CXXConstCastExpr', 'ObjCBridgedCastExpr'}
VALUES = {'NSString': '$string', 'NSArray': '$array', 'NSMutableArray': '$array', 'NSDictionary': '$dict', 'NSMutableDictionary': '$dict', 'NSNumber': '$number'}
NOT_HERE = {'NSMutableString': 'NSMutableString: a string cannot be changed in a script, build a new NSString', 'NSUserNotificationCenter': 'not on iOS'}
# Selectors whose block is called while the message runs: %orig is still possible in it
SYNC = {'enumerateObjectsUsingBlock:', 'enumerateKeysAndObjectsUsingBlock:', 'sortedArrayUsingComparator:', 'sortUsingComparator:', 'indexOfObjectPassingTest:', 'performWithoutAnimation:'}
HANDLED = {'addObserverForName:object:queue:usingBlock:'}      # blocks that stay functions of JavaScript
def message_table(name):
    m = re.search(r'^const \$' + name + r' = \{(.*?)^(?:\};|[^\n]*\};)$', RUNTIME, re.M | re.S); return set(re.findall(r"'([\w:]+)':", m.group(1))) if m else set()
TABLES = {t: message_table(t[1:]) for t in ('$string', '$array', '$dict', '$value', '$any')}
TABLES['$number'] = {'floatValue', 'doubleValue', 'boolValue', 'stringValue', 'compare:', 'isEqualToNumber:'} | {n + 'Value' for n in 'int integer long longLong short char unsignedInt unsignedInteger unsignedLong unsignedLongLong unsignedShort unsignedChar'.split()}
for s in TABLES.values(): HANDLED |= {x for x in s if 'lock:' in x or 'omparator:' in x or 'PassingTest:' in x}
STATIC_BLOCKS = {'UIView', 'NSTimer'}

MATH = {n: n for n in 'sin cos tan asin acos atan atan2 sinh cosh tanh exp log10 log2 pow sqrt cbrt floor ceil trunc hypot'.split()}; MATH.update({'log': 'log', 'fabs': 'abs', 'abs': 'abs', 'labs': 'abs', 'llabs': 'abs', 'fmax': 'max', 'fmin': 'min'}); MATH.update({n + 'f': v for n, v in list(MATH.items())})
LIST = {'CGRectMake', 'CGPointMake', 'CGSizeMake', 'CGVectorMake', 'UIEdgeInsetsMake', 'NSDirectionalEdgeInsetsMake', 'UIOffsetMake', 'NSMakeRange', 'CFRangeMake', 'CGAffineTransformMake'}
INLINE = {   # {0} {1} ...: the arguments
    'CGAffineTransformMakeScale': '[{0}, 0, 0, {1}, 0, 0]', 'CGAffineTransformMakeTranslation': '[1, 0, 0, 1, {0}, {1}]', 'objc_getClass': '$c({0})', 'NSClassFromString': '$c({0})', 'objc_lookUpClass': '$c({0})', 'objc_getRequiredClass': '$c({0})', 'NSStringFromClass': 'String({0})', 'class_getName': 'String({0})', 'object_getClassName': 'String($m({0}, "class"))',
    'NSSelectorFromString': '{0}', 'NSStringFromSelector': '{0}', 'sel_registerName': '{0}', 'sel_getUid': '{0}', 'sel_getName': '{0}', 'class_getInstanceVariable': '{1}', 'object_getIvar': '$ivar({0}, {1})', 'object_setIvar': '$setIvar({0}, {1}, {2})', 'class_getInstanceMethod': '($m({0}, "instancesRespondToSelector:", {1}) ? {1} : null)',
    'class_respondsToSelector': '$m({0}, "instancesRespondToSelector:", {1})', 'sel_isEqual': '{0} === {1}', '__builtin___CFStringMakeConstantString': '{0}', '__CFStringMakeConstantString': '{0}', 'notify_post': 'post({0})', 'dispatch_get_main_queue': 'null', 'dispatch_get_global_queue': 'null', 'dispatch_queue_create': 'null', 'dispatch_time': '({1}) / 1e9', 'dispatch_sync': '({1})()', 'dispatch_async': 'after(0, {1})', 'dispatch_after': 'after({0}, {2})', 'dispatch_release': 'undefined', 'dispatch_retain': 'undefined',
    'dispatch_source_create': '{{ start: 0, interval: 0 }}', 'dispatch_source_set_timer': '$sourceTimer({0}, {1}, {2})', 'dispatch_source_set_event_handler': '({0}.fn = {1})', 'dispatch_source_set_cancel_handler': '({0}.cancel = {1})', 'dispatch_resume': '$sourceGo({0})', 'dispatch_activate': '$sourceGo({0})', 'dispatch_source_cancel': '$sourceEnd({0})', 'dispatch_suspend': '({0}.on = false)',
    'CFNotificationCenterGetDarwinNotifyCenter': '"darwin"', 'CFNotificationCenterGetLocalCenter': '"local"', 'CFNotificationCenterAddObserver': '$observe({0}, {1}, {2}, {3})', 'CFNotificationCenterPostNotification': 'post({1})', 'CFNotificationCenterPostNotificationWithOptions': 'post({1})', 'CFNotificationCenterRemoveObserver': 'undefined', 'CFNotificationCenterRemoveEveryObserver': 'undefined',
    'CFPreferencesCopyAppValue': '$prefs.get({0})', 'CFPreferencesCopyValue': '$prefs.get({0})', 'CFPreferencesAppSynchronize': 'true', 'CFPreferencesSynchronize': 'true', 'CFPreferencesCopyKeyList': '$KEYS.slice()', 'CFPreferencesCopyMultiple': '$prefs.all()', 'CFPreferencesSetAppValue': 'setPref({0}, {1})', 'CFPreferencesSetValue': 'setPref({0}, {1})',
    'CFPreferencesGetAppBooleanValue': '!!$m($prefs.get({0}), "boolValue")', 'CFPreferencesGetAppIntegerValue': '($m($prefs.get({0}), "integerValue") ?? 0)',
    'CFRelease': 'undefined', 'CFRetain': '{0}', 'CFAutorelease': '{0}', 'CFBridgingRelease': '{0}', 'CFBridgingRetain': '{0}', 'Block_copy': '{0}', '_Block_copy': '{0}', '_Block_release': 'undefined', 'CFAbsoluteTimeGetCurrent': '(Date.now() / 1000 - 978307200)', 'time': 'Math.floor(Date.now() / 1000)', 'atoi': '$string.intValue({0})', 'atof': '$string.doubleValue({0})',
    'objc_setAssociatedObject': '$setAssoc({0}, {1}, {2})', 'objc_getAssociatedObject': '$getAssoc({0}, {1})', 'isnan': 'Number.isNaN({0})', 'isfinite': 'Number.isFinite({0})', 'isinf': '(Math.abs({0}) === Infinity)', '__builtin_expect': '{0}', 'free': 'undefined', 'pthread_main_np': '1', 'random': '$C_arc4random()', 'rand': '$C_arc4random()',
    'rl_pref': 'pref({1})', 'rl_pref_bool': '!!pref({1})', 'rl_pref_double': 'Number(pref({1}))', 'rl_pref_string': '$text(pref({1}) ?? "")', 'rl_pref_choice': '$choice({1})', 'rl_pref_changed': 'onPrefs({1})', 'rl_find_views': 'views({0})',
    'jinsb_pref': 'pref({0})', 'jinsb_setPref': 'setPref({0}, {1})', 'jinsb_onPrefs': 'onPrefs({0})', 'jinsb_onSwitch': 'onSwitch({0})', 'jinsb_views': 'views({0})',
}
NEVER = {'MSHookFunction': 'C functions cannot be hooked from a script', 'MSHookMessageEx': 'use %hook instead', 'method_setImplementation': 'use %hook instead', 'method_exchangeImplementations': 'use %hook instead', 'class_replaceMethod': 'use %hook instead', 'class_addMethod': 'use %new instead', 'dlopen': 'no library can be loaded from a script', 'dlsym': 'no C function can be looked up from a script', 'posix_spawn': 'no process can be started'}
GLOBALS = {'CGRectZero': '[0, 0, 0, 0]', 'CGPointZero': '[0, 0]', 'CGSizeZero': '[0, 0]', 'UIEdgeInsetsZero': '[0, 0, 0, 0]', 'NSDirectionalEdgeInsetsZero': '[0, 0, 0, 0]', 'UIOffsetZero': '[0, 0]', 'CGAffineTransformIdentity': '[1, 0, 0, 1, 0, 0]', 'CATransform3DIdentity': '[1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]', 'CGRectNull': '[Infinity, Infinity, 0, 0]',
    'CGRectInfinite': '[-8.988465674311579e307, -8.988465674311579e307, 1.7976931348623157e308, 1.7976931348623157e308]', 'NSNotFound': '$NotFound', 'kCFBooleanTrue': 'true', 'kCFBooleanFalse': 'false', 'kCFPreferencesCurrentUser': 'null', 'kCFPreferencesAnyHost': 'null', 'kCFPreferencesCurrentHost': 'null', 'kCFAllocatorDefault': 'null', 'NSDefaultRunLoopMode': '"kCFRunLoopDefaultMode"', 'NSRunLoopCommonModes': '"kCFRunLoopCommonModes"', '_dispatch_main_q': 'null', '_dispatch_source_type_timer': '"timer"'}

class Writer:
    def __init__(self, ident, prefs):
        self.ident, self.prefs, self.errors, self.notes = ident, prefs, [], []; self.functions, self.variables, self.done, self.out, self.globals = {}, {}, set(), [], []
        self.own, self.assigned, self.queue, self.hoisted = {}, set(), [], {}; self.added = set(); self.taken = set(); self.jsnames = {}; self.logos = None; self.late = False; self.method = None; self.fn = ''
    # -------- places and messages
    def line(self, n):
        for r in (n.get('range', {}).get('begin', {}), n.get('loc', {})):
            r = r.get('expansionLoc', r)
            if 'offset' in r and 'includedFrom' not in r and r['offset'] >= self.logos.offset: return self.logos.bytes.count(b'\n', self.logos.offset, r['offset']) + 1
        return self.at
    def fail(self, n, text): self.errors.append(f'{self.logos.path}:{self.line(n)}: {text}'); return E('null')
    # -------- collecting
    def load(self, logos, tree):
        logos.functions, logos.variables = {}, {}
        def decls(items):
            for d in items:
                k, name = d.get('kind'), d.get('name')
                if k in ('LinkageSpecDecl', 'NamespaceDecl'): decls(d.get('inner', []))
                elif k == 'FunctionDecl' and any(c.get('kind') == 'CompoundStmt' for c in d.get('inner', [])) and not d.get('isImplicit'): logos.functions[name] = d; self.functions.setdefault(name, (logos, d)) if d.get('storageClass') != 'static' else None
                elif k == 'VarDecl' and d.get('storageClass') != 'extern': logos.variables[name] = d; self.variables.setdefault(name, (logos, d)) if d.get('storageClass') != 'static' else None
                elif k in ('RecordDecl', 'CXXRecordDecl', 'TypedefDecl'): self.record(d)
                elif k == 'ObjCImplementationDecl': self.own.setdefault(name, {}).update(impl=d, logos=logos)
                elif k == 'ObjCCategoryImplDecl': logos.categories = getattr(logos, 'categories', []) + [d]
                elif k == 'ObjCInterfaceDecl' and d.get('inner') is not None: self.faces.setdefault(name, []).append(d)
                elif k == 'ObjCCategoryDecl': self.faces.setdefault(d.get('interface', {}).get('name'), []).append(d)
        if not hasattr(self, 'faces'): self.faces = {}
        decls(tree['inner'])
        def walk(n):
            if not isinstance(n, dict): return
            k = n.get('kind')
            if k in ('BinaryOperator', 'CompoundAssignOperator') and (n.get('opcode') == '=' or k[0] == 'C') or k == 'UnaryOperator' and n.get('opcode') in ('++', '--', '&'):
                t = n['inner'][0]
                while t.get('kind') in WRAPPERS or t.get('kind') == 'MemberExpr' and not t.get('isArrow') or t.get('kind') == 'ArraySubscriptExpr' or t.get('kind') == 'ImplicitCastExpr': t = t['inner'][0]
                if 'referencedDecl' in t: self.assigned.add(t['referencedDecl']['id'])
            for c in n.get('inner', []): walk(c)
        for d in tree['inner']:
            if d.get('kind') not in ('TypedefDecl', 'ObjCInterfaceDecl'): walk(d)
    def record(self, d):
        if d['kind'] == 'TypedefDecl':                          # typedef struct { ... } Name;
            t = d.get('type', {}); q, r = d.get('name'), clean(t.get('desugaredQualType') or t.get('qualType', ''))
            if r in STRUCTS and q not in STRUCTS: STRUCTS[q] = STRUCTS[r]
            elif self.unnamed and ('unnamed' in r or 'anonymous' in r or r == q): STRUCTS.setdefault(q, self.unnamed); STRUCTS.setdefault(r, self.unnamed)
            return
        fields = [(c['name'], typ(c)) for c in d.get('inner', []) if c.get('kind') == 'FieldDecl' and 'name' in c]
        if d.get('tagUsed') == 'union' or not fields: return
        if all(kind(t) in ('num', 'int', 'bool', 'struct', 'obj') for _, t in fields):
            if d.get('name'): STRUCTS.setdefault(d['name'], fields)
            else: self.unnamed = fields
    unnamed = None; at = 0
    def name(self, text):
        return text + '_' if text in RESERVED else text
    def global_name(self, logos, name):
        key = (logos.tag, name)
        if key not in self.jsnames:
            n = self.name(name); n = n if n not in self.taken else f'{n}_{logos.tag}'; self.taken.add(n); self.jsnames[key] = n
        return self.jsnames[key]
    def function(self, n, name):
        for logos, d in ([(self.logos, self.logos.functions[name])] if name in self.logos.functions else []) + ([self.functions[name]] if name in self.functions else []):
            key = (logos.tag, name)
            if key not in self.done: self.done.add(key); self.queue.append((logos, d, self.global_name(logos, name)))
            return E(self.global_name(logos, name))
        return None
    def variable(self, name):
        for logos, d in ([(self.logos, self.logos.variables[name])] if name in self.logos.variables else []) + ([self.variables[name]] if name in self.variables else []):
            js = self.global_name(logos, name); key = (logos.tag, 'var', name)
            if key not in self.done:
                self.done.add(key); was = self.logos; self.logos = logos; init = self.initial(d); self.logos = was; self.globals.append(f'let {js} = {init};')
            return E(js)
        return None
    def initial(self, d):
        inner = [c for c in d.get('inner', []) if 'Attr' not in c.get('kind', '') and c.get('kind') != 'FullComment']
        return W(self.value(inner[-1], typ(d)), 2) if 'init' in d and inner else E(zero(typ(d)))
    # -------- expressions
    def strip(self, n, casts=True):
        while n.get('kind') in WRAPPERS or casts and n.get('kind') in CASTS or n.get('kind') == 'OpaqueValueExpr': n = [c for c in n['inner'] if 'kind' in c][0]
        return n
    def value(self, n, into=None):
        """An expression whose result is kept: a struct is copied, as C does."""
        e = self.x(n); s = self.strip(n)
        if s.get('kind') == 'InitListExpr': return e
        return E(f'{W(e, 20)}.slice()') if kind(typ(n)) == 'struct' and s.get('kind') in ('DeclRefExpr', 'ArraySubscriptExpr', 'ObjCIvarRefExpr') and not e.startswith('[') else e
    def boolish(self, n):
        s = self.strip(n, False)
        while s.get('kind') == 'ImplicitCastExpr' and s.get('castKind') in ('LValueToRValue', 'NoOp'): s = self.strip(s['inner'][0], False)
        return typ(s) == 'bool' or s.get('kind') == 'BinaryOperator' and s.get('opcode') in ('<', '>', '<=', '>=', '==', '!=', '&&', '||') or s.get('kind') == 'UnaryOperator' and s.get('opcode') == '!'
    def cond(self, n):
        s = self.strip(n, False)
        while s.get('kind') in CASTS and s.get('castKind') in ('IntegralToBoolean', 'PointerToBoolean', 'FloatingToBoolean', 'NoOp', 'LValueToRValue', 'IntegralCast') and kind(typ(s['inner'][0])) != 'struct' and s['inner'][0].get('kind') not in ('DeclRefExpr',): s = self.strip(s['inner'][0], False)
        if s.get('kind') == 'UnaryOperator' and s.get('opcode') == '!': return E('!' + W(self.cond(s['inner'][0]), 15), 15) if kind(typ(self.strip(s['inner'][0], False))) != 'obj' else E(W(self.x(s['inner'][0]), 10) + ' == null', 9)
        if s.get('kind') == 'BinaryOperator' and s.get('opcode') in ('&&', '||'): p = BINARY[s['opcode']]; return E(f'{self.side(self.cond(s["inner"][0]), p)} {s["opcode"]} {self.side(self.cond(s["inner"][1]), p)}', p)
        return E(W(self.x(s), 10) + ' != null', 9) if kind(typ(s)) == 'obj' else self.x(s)
    def side(self, e, p): return W(e, p + 1 if p == 4 else p)
    def x(self, n):
        k = n.get('kind'); f = getattr(self, 'x_' + k, None) if k else None
        if k in WRAPPERS and not f: return self.x([c for c in n['inner'] if 'kind' in c and not c['kind'].endswith('Decl')][0])
        if k in CASTS and not f: return self.cast(n)
        return f(n) if f else self.fail(n, f'{k}: this is not possible in a script (yet)')
    def x_OpaqueValueExpr(self, n): return self.given if self.given is not None and n.get('id') == self.given_id else self.x(n['inner'][0])
    given = given_id = None
    def cast(self, n):
        c = n.get('castKind'); i = [a for a in n['inner'] if 'kind' in a][0]; t = typ(n)
        if c == 'NullToPointer': return E('null')
        if c in ('IntegralToBoolean', 'FloatingToBoolean'): return self.x(i) if self.boolish(i) else E(W(self.x(i), 10) + ' !== 0', 9)
        if c == 'PointerToBoolean' or c and c.endswith('PointerToBoolean'): return E(W(self.x(i), 10) + ' != null', 9)
        if c == 'FloatingToIntegral': return self.narrow(E(f'Math.trunc({self.x(i)})'), t) if abs(INTS.get(t, 64)) < 32 else E(f'Math.trunc({self.x(i)})')
        if c == 'IntegralCast' or c == 'BooleanToSignedIntegral' or c == 'IntegralToFloating':
            e, a = self.x(i), typ(i)
            if re.fullmatch(r'-?\d+', e):
                v, b = int(e), INTS.get(t, 64)
                if c == 'IntegralCast' and abs(b) < 64: v &= (1 << abs(b)) - 1; v -= 1 << b if b > 0 and v >> (b - 1) else 0
                return E(str(v), 20 if v >= 0 else 15)
            if self.boolish(i) and t != 'bool': return E(f'Number({e})')
            return self.narrow(e, t) if c == 'IntegralCast' and t in INTS and (abs(INTS[t]) < abs(INTS.get(a, 64)) or abs(INTS[t]) == abs(INTS.get(a, 64)) == 32 and INTS[t] != INTS.get(a)) and a in INTS else e
        if c in ('PointerToIntegral', 'IntegralToPointer'): return self.x(i)
        return self.x(i)
    def narrow(self, e, t):
        b = INTS.get(t, 64)
        return E(W(e, 8) + {-8: ' & 255', -16: ' & 65535'}[b], 8) if b in (-8, -16) else E(W(e, 11) + ' >>> 0', 11) if b == -32 else E(W(e, 6) + ' | 0', 6) if b == 32 else E(f'({e}) << {32 - b} >> {32 - b}', 11) if b in (8, 16) else e
    def x_IntegerLiteral(self, n): v = int(n['value']); return E(str(v) if abs(v) < 2 ** 53 else repr(float(v)).replace('e+', 'e'))
    def x_FloatingLiteral(self, n): v = float(n['value']) if 'inf' not in n['value'].lower() else float('inf'); return E('Infinity' if v == float('inf') else str(int(v)) if v == int(v) and abs(v) < 1e15 else repr(v).replace('e+', 'e'))
    def x_CharacterLiteral(self, n): return E(str(n['value']))
    def x_ObjCBoolLiteralExpr(self, n): return E('true' if n.get('value') in (True, '__objc_yes', 'true') else 'false')
    x_CXXBoolLiteralExpr = x_ObjCBoolLiteralExpr
    def x_StringLiteral(self, n):
        text = n['value']; text = text[text.index('"'):]; body = re.sub(r'\\([0-7]{1,3})', lambda m: '\\x%02x' % (int(m.group(1), 8) & 255), text[1:-1]); body = body.replace('\\a', '\\x07').replace('\\?', '?').replace('\\U000', '\\U000')
        body = re.sub(r'\\U([0-9a-fA-F]{8})', lambda m: '\\u{%x}' % int(m.group(1), 16), body)
        raw = re.sub(r'((?:\\x[89a-fA-F][0-9a-fA-F]|\\x[cdefCDEF][0-9a-fA-F])+)', lambda m: bytes.fromhex(m.group(1).replace('\\x', '')).decode('utf-8', 'replace'), body); return E('"' + raw.replace('\u2028', '\\u2028').replace('\u2029', '\\u2029') + '"')
    def x_ObjCStringLiteral(self, n): return self.x(n['inner'][0])
    def x_PredefinedExpr(self, n): return E(json.dumps(self.method or self.fn))
    def x_GNUNullExpr(self, n): return E('null')
    x_CXXNullPtrLiteralExpr = x_GNUNullExpr
    def x_ImplicitValueInitExpr(self, n): return E(zero(typ(n)))
    x_CXXScalarValueInitExpr = x_ImplicitValueInitExpr
    def x_ObjCSelectorExpr(self, n): return E(json.dumps(n['selector']))
    def x_ObjCBoxedExpr(self, n):
        i = n['inner'][0]
        if kind(typ(i)) == 'struct': return self.fail(n, '@(struct): use +[NSValue valueWith...:]')
        return self.x(i)
    def x_ObjCArrayLiteral(self, n): return E('[' + ', '.join(W(self.arg(c), 2) for c in n.get('inner', [])) + ']')
    def x_ObjCDictionaryLiteral(self, n):
        c = [x for x in n.get('inner', []) if 'kind' in x]; pairs = []
        for a, b in zip(c[::2], c[1::2]):
            key = self.x(a); plain = re.fullmatch(r'"(\w+)"|-?\d+', key); pairs.append((key if plain else f'[{key}]') + ': ' + W(self.arg(b), 2))
        return E('{ ' + ', '.join(pairs) + ' }' if pairs else '{}', 19 if pairs else 19)
    def x_InitListExpr(self, n):
        t = typ(n); items = n.get('inner', []) or [c for c in n.get('array_filler', []) if c.get('kind') != 'ImplicitValueInitExpr']
        if t in STRUCTS:
            out = []
            for (fname, ft), c in zip(STRUCTS[t], items): e = self.x(c); out.append(f'...{W(e, 20)}' if ft in STRUCTS and not e.startswith('[') else e[1:-1] if ft in STRUCTS else W(e, 2))
            out += ['0'] * (size(t) - sum(size(ft) for (_, ft), _ in zip(STRUCTS[t], items))); return E('[' + ', '.join(out) + ']')
        if kind(t) != 'array': return self.x(items[0]) if items else E(zero(t))
        m = re.match(r'(.*?)\s*\[(\d*)\]', t); out = [W(self.value(c), 2) for c in items]; out += [zero(m.group(1).strip())] * (int(m.group(2) or 0) - len(out)); return E('[' + ', '.join(out) + ']')
    def x_CompoundLiteralExpr(self, n): return self.x(n['inner'][0])
    def x_CXXConstructExpr(self, n): i = [c for c in n.get('inner', []) if 'kind' in c]; return self.value(i[0]) if len(i) == 1 else E(zero(typ(n))) if not i else self.fail(n, 'a C++ object is not possible in a script')
    def x_CXXDefaultArgExpr(self, n): return self.fail(n, 'a default argument: write it out')
    def x_DeclRefExpr(self, n):
        d = n['referencedDecl']; name, dk = d.get('name', ''), d['kind']
        if dk == 'EnumConstantDecl':
            v = self.logos.enums.get(name); return E(f'{v if abs(v) < 2 ** 53 else float(v)} /* {name} */', 20 if v >= 0 else 14) if v is not None else self.fail(n, f'the value of {name} is not known')
        if dk == 'ImplicitParamDecl': return E('self' if name == 'self' else json.dumps(self.method))
        if dk == 'ParmVarDecl': return E(self.local.get(d['id'], self.name(name)))
        if dk == 'FunctionDecl': return self.function(n, name) or (E('$C_' + name) if re.search(r'\$C_' + name + r'\b', RUNTIME) else self.fail(n, f'{name}(): ' + NEVER.get(name, 'this C function is not available in a script')))
        if d['id'] in self.local: return E(self.local[d['id']])
        v = self.variable(name) if self.is_global(d) else None
        if v: return v
        if name in GLOBALS: return E(GLOBALS[name])
        if name in CONSTANTS: c = CONSTANTS[name]; return E(json.dumps(name if c is True else c, ensure_ascii=False))
        if name.endswith('Notification'): self.notes.append(f'{self.logos.path}:{self.line(n)}: {name} is taken to be the text "{name}"'); return E(json.dumps(name))
        return self.fail(n, f'the value of {name} is not known here') if self.is_global(d) else E(self.name(name))
    def is_global(self, d): return d['id'] not in self.locals
    local, locals = {}, set()
    def member(self, n):
        """(JavaScript of the flat array, index, type) of a struct member"""
        base = n['inner'][0]; bt = typ(base)
        if n.get('isArrow'): bt = clean(re.sub(r'\*$', '', bt).strip()); js, at = E(W(self.x(base), 20) + '.v'), 0
        else:
            s = self.strip(base, False)
            if s.get('kind') == 'MemberExpr': js, at, bt = self.member(s)
            else: js, at = W(self.x(base), 20), 0
        if bt not in STRUCTS: self.fail(n, f'the struct {bt or "?"} is not possible in a script'); return js, 0, 'int'
        for f, t in STRUCTS[bt]:
            if f == n.get('name'): return js, at, t
            at += size(t)
        self.fail(n, f'{bt} has no {n.get("name")}'); return js, 0, 'int'
    def x_MemberExpr(self, n):
        js, at, t = self.member(n)
        if t in STRUCTS: return E(f'{js}.slice({at}, {at + size(t)})')
        m = re.fullmatch(r'\[([^\[\]()]*)\]', js)
        return E(f'{js}[{at}]')
    def x_ArraySubscriptExpr(self, n): a, i = n['inner'][:2]; return E(f'{W(self.x(a), 20)}[{self.x(i)}]')
    def x_ObjCIvarRefExpr(self, n):
        own, name, base = self.ivar(n); return E(f'{W(base, 20)}.{name}') if own else self.scalar(E(f'$ivar({base}, {json.dumps(name)})'), typ(n), n)
    def ivar(self, n):
        name = n.get('decl', {}).get('name') or n.get('name'); inner = [c for c in n.get('inner', []) if 'kind' in c]; base = self.x(inner[0]) if inner else E('self'); c = clean(typ(inner[0])).replace('*', '').strip() if inner else self.cls
        return c in self.own, name, base
    def scalar(self, e, t, n):
        k = kind(t)
        if k == 'struct':
            get = {'CGRect': 'CGRectValue', 'CGPoint': 'CGPointValue', 'CGSize': 'CGSizeValue', 'UIEdgeInsets': 'UIEdgeInsetsValue', 'CGAffineTransform': 'CGAffineTransformValue', '_NSRange': 'rangeValue', 'CATransform3D': 'CATransform3DValue'}.get(t); return E(f'($m({e}, "{get}") ?? {zero(t)})') if get else self.fail(n, f'a variable of type {t} cannot be read from a script')
        return e if k == 'obj' else E(f'!!{e}', 15) if k == 'bool' else E(f'Number({e})')
    def x_ObjCSubscriptRefExpr(self, n): return self.fail(n, 'a subscript in this place')
    def x_ObjCPropertyRefExpr(self, n): return self.fail(n, 'a property in this place')
    def x_ObjCIsaExpr(self, n): return E(f'$m({self.x(n["inner"][0])}, "class")')
    def x_ObjCProtocolExpr(self, n): return self.fail(n, '@protocol() is not possible in a script')
    def x_ObjCEncodeExpr(self, n): return E(json.dumps(encoding(clean(n.get('encodedType', {}).get('qualType', 'id')))))
    def x_UnaryExprOrTypeTraitExpr(self, n):
        i = [c for c in n.get('inner', []) if 'kind' in c]; t = clean(n.get('argType', {}).get('desugaredQualType') or n.get('argType', {}).get('qualType', '')) if 'argType' in n else typ(i[0]); count = 1
        m = re.match(r'(.*?)\s*\[(\d+)\]$', t)
        if m: t, count = m.group(1).strip(), int(m.group(2))
        if t in STRUCTS: return E(str(8 * size(t) * count))
        return E(str(count * {8: 1, 16: 2, 32: 4, 64: 8}[abs(INTS.get(t, 8 if t == 'bool' else 32 if t == 'float' else 64))]))
    def x_StmtExpr(self, n):
        body = n['inner'][0]['inner']; names = [c['inner'][0] for c in body if c.get('kind') == 'DeclStmt']; last = self.strip(body[-1])
        if len(names) == 2 and [re.sub(r'\d+$', '', d.get('name', '')) for d in names] == ['__a', '__b'] and last.get('kind') == 'ConditionalOperator':       # MAX, MIN
            c, a = self.strip(last['inner'][0]), self.strip(last['inner'][1]); first = self.strip(c['inner'][0]).get('referencedDecl', {}).get('name') == a.get('referencedDecl', {}).get('name')
            if c.get('opcode') in '<>': return E(f'Math.{"min" if (c["opcode"] == "<") == first else "max"}({self.initial(names[0])}, {self.initial(names[1])})')
        *head, tail = body; lines = [l for s in head for l in self.s(s)]; e = self.x(tail) if not tail['kind'].endswith('Stmt') else None
        return E('(() => { ' + ' '.join(lines) + (f' return {e};' if e is not None else ' '.join(self.s(tail))) + ' })()')
    def x_ConditionalOperator(self, n): a, b, c = n['inner'][:3]; return E(f'{W(self.cond(a), 4)} ? {W(self.x(b), 3)} : {W(self.x(c), 3)}', 3)
    def x_BinaryConditionalOperator(self, n):
        a, c = n['inner'][0], n['inner'][-1]; e, o = self.x(a), self.x(c); return E(f'{W(e, 5)} ?? {W(o, 5)}', 3) if kind(typ(a)) == 'obj' else E(f'{W(e, 4)} || {W(o, 5)}', 4)
    def x_UnaryOperator(self, n):
        o, i = n['opcode'], n['inner'][0]
        if o == '!': return self.cond(n)
        if o == '__extension__': return self.x(i)
        if o in '-+~': e = self.x(i); return E(o + (W(e, 16)), 15) if o != '~' else self.narrow(E('~' + W(e, 15), 15), typ(n)) if abs(INTS.get(typ(n), 64)) <= 32 else E(f'-({e}) - 1', 12)
        if o == '&':
            s = self.strip(i)
            if s.get('kind') == 'DeclRefExpr' and s['referencedDecl']['kind'] == 'FunctionDecl': return self.x(s)
            if s.get('kind') == 'DeclRefExpr' and self.is_global(s['referencedDecl']) and s['referencedDecl'].get('name') in GLOBALS: return self.x(s)
            e = self.x(i); return E(f'$ref(() => {e}, v => {{ {self.store(i, E("v"))}; }})')
        if o == '*':
            s = self.ivar_call(i)
            if s: return self.scalar(E(f'$ivar({s[0]}, {s[1]})'), typ(n), n)
            return E(W(self.x(i), 20) + '.v') if kind(typ(i)) != 'array' else E(W(self.x(i), 20) + '[0]')
        e, one = self.x(i), '+' if o == '++' else '-'            # ++ --
        s = self.strip(i)
        if s.get('kind') == 'DeclRefExpr' or s.get('kind') in ('MemberExpr', 'ArraySubscriptExpr'): return E(e + o, 16) if n.get('isPostfix') else E(o + e, 15)
        return E(f'({self.store(i, E(f"{W(e, 12)} {one} 1", 12))})')
    def ivar_call(self, i):
        s = self.strip(i); f = self.strip(s['inner'][0]) if s.get('kind') == 'CallExpr' else {}
        return (self.x(s['inner'][1]), self.x(s['inner'][2])) if f.get('referencedDecl', {}).get('name') == '__l2j_ivar' else None
    def store(self, n, v):
        """n = v"""
        s = self.strip(n, False); k = s.get('kind'); v2 = W(v, 2)
        if k == 'ImplicitCastExpr': return self.store(s['inner'][0], v)
        if k == 'MemberExpr':
            js, at, t = self.member(s); return E(f'$put({js}, {at}, {v2})') if t in STRUCTS else E(f'{js}[{at}] = {v2}', 2)
        if k == 'ObjCIvarRefExpr': own, name, base = self.ivar(s); return E(f'{W(base, 20)}.{name} = {v2}', 2) if own else E(f'$setIvar({base}, {json.dumps(name)}, {v2})') if kind(typ(s)) != 'struct' else self.fail(s, 'a struct variable of an object cannot be changed from a script')
        if k == 'UnaryOperator' and s['opcode'] == '*':
            i = self.ivar_call(s['inner'][0])
            if i: return E(f'$setIvar({i[0]}, {i[1]}, {v2})') if kind(typ(s)) != 'struct' else self.fail(s, 'a struct variable of an object cannot be changed from a script')
            return E(f'{W(self.x(s["inner"][0]), 20)}.v = {v2}', 2)
        if k in ('DeclRefExpr', 'ArraySubscriptExpr'): return E(f'{self.x(s)} = {v2}', 2)
        return self.fail(n, 'this cannot be assigned to')
    def arith(self, o, a, b, t, n):
        l, r = (W(self.x(a), BINARY[o]), W(self.x(b), BINARY[o] + 1)) if a is not None else (None, None)
        return self.join(o, l, r, t)
    def join(self, o, l, r, t):
        p = BINARY[o]; integer = kind(t) in ('int', 'bool'); b = INTS.get(t, 64)
        if o == '/' and integer: return E(f'Math.trunc({l} / {r})')
        if o in ('&', '|', '^', '<<', '>>') and abs(b) == 64:
            if all(re.fullmatch(r'\d+( /\*.*?\*/)?', x) for x in (l, r)): u, w = int(l.split()[0]), int(r.split()[0]); return E(str({'&': u & w, '|': u | w, '^': u ^ w, '<<': u << w, '>>': u >> w}[o]))
            return E(f'$bits("{o}", {l}, {r}, {"true" if b < 0 else "false"})')
        e = E(f'{l} {o if o != ">>" or b > 0 else ">>>"} {r}', p); return E(f'({e}) >>> 0', 11) if b == -32 and o in ('&', '|', '^', '<<') else e
    def x_BinaryOperator(self, n):
        o, (a, b) = n['opcode'], n['inner'][:2]
        if o == ',': return E(f'({self.x(a)}, {self.x(b)})')
        if o == '=': return self.store(a, self.value(b))
        if o in ('&&', '||'): return self.cond(n)
        if o in ('==', '!='):
            oo = o + '='; nulls = [self.null(a), self.null(b)]; objects = kind(typ(a)) == 'obj' or kind(typ(b)) == 'obj'
            if any(nulls): return E(f'{W(self.x(b if nulls[0] else a), 10)} {o} null', 9)
            if objects and not all(typ(x) in ('SEL', 'Class') for x in (a, b)): e = f'$same({self.x(a)}, {self.x(b)})'; return E(e) if o == '==' else E('!' + e, 15)
            return E(f'{W(self.number(a, b), 10)} {oo} {W(self.number(b, a), 10)}', 9)
        if kind(typ(a)) == 'obj' and o in '+-': return self.fail(n, 'arithmetic on a pointer is not possible in a script')
        if o in BINARY: return self.arith(o, a, b, typ(n), n)
        return self.fail(n, f'the operator {o}')
    def number(self, a, b): e = self.x(a); return E(f'Number({e})') if self.boolish(a) and not self.boolish(b) and not e.startswith('Number(') else e
    def null(self, n):
        s = n
        while s.get('kind') in WRAPPERS | CASTS:
            if s.get('castKind') == 'NullToPointer': return True
            s = [c for c in s['inner'] if 'kind' in c][0]
        return s.get('kind') in ('GNUNullExpr', 'CXXNullPtrLiteralExpr')
    def x_CompoundAssignOperator(self, n):
        o, (a, b) = n['opcode'][:-1], n['inner'][:2]; t = typ(n); ct = clean(n.get('computeResultType', {}).get('desugaredQualType') or n.get('computeResultType', {}).get('qualType') or t); s = self.strip(a, False)
        l, r = self.x(a), self.x(b); direct = s.get('kind') in ('DeclRefExpr', 'ArraySubscriptExpr') or s.get('kind') == 'MemberExpr'
        if direct and (kind(t) == 'num' or kind(ct) == 'int' and o in '+-*') and o in '+-*/' and not (kind(ct) == 'num' and kind(t) == 'int'): return E(f'{l} {o}= {W(r, 2)}', 2)
        v = self.join(o, W(l, BINARY[o]), W(r, BINARY[o] + 1), ct); return self.store(a, E(f'Math.trunc({v})') if kind(ct) == 'num' and kind(t) == 'int' else v)
    def x_PseudoObjectExpr(self, n):
        first, rest = n['inner'][0], n['inner'][1:]; messages = []
        def find(c):
            if c.get('kind') == 'ObjCMessageExpr': messages.append(c)
            elif c.get('kind') in WRAPPERS | CASTS: [find(x) for x in c.get('inner', [])]
        for c in rest: find(c)
        s = self.strip(first, False)
        if s.get('kind') in ('BinaryOperator', 'CompoundAssignOperator', 'UnaryOperator'):
            setter = messages[-1] if messages else None
            if setter is None: return self.fail(n, 'this assignment')
            if self.statement is n: return self.x(setter)
            args = [c for c in setter['inner'] if 'kind' in c]; key = setter['selector'] in ('setObject:forKeyedSubscript:', 'setObject:atIndexedSubscript:'); v = args[-2 if key else -1]; e = self.x(v)
            while v.get('kind') in CASTS | WRAPPERS: v = v['inner'][0]
            was = self.given, self.given_id; self.given, self.given_id = E('$v'), v.get('id'); m = self.x(setter); self.given, self.given_id = was; return E(f'($v => ({m}, $v))({e})')
        return self.x(messages[-1]) if messages else self.fail(n, 'this property')
    statement = None
    def x_BlockExpr(self, n): return self.block(n)[0]
    def block(self, n, late=True):
        d = n['inner'][0]; ps = [c for c in d.get('inner', []) if c.get('kind') == 'ParmVarDecl']; body = [c for c in d['inner'] if c.get('kind') == 'CompoundStmt'][0]; was = self.late; self.late = self.late or late
        for p in ps: self.locals.add(p['id'])
        names = [self.name(p.get('name', f'$u{i}')) for i, p in enumerate(ps)]; text = self.braces(body); self.late = was; used = set()
        def refs(x):
            if isinstance(x, dict):
                if 'referencedDecl' in x: used.add(x['referencedDecl']['id'])
                for c in x.get('inner', []): refs(c)
        refs(body); e = E(f'({", ".join(names)}) => {text}', 2)
        held = []                                              # a block has the value a variable had when it was made
        for c in d['inner']:
            v = c.get('var', {})
            if c.get('kind') == 'Capture' and not c.get('byref') and not c.get('byRef') and v.get('id') in self.assigned and v.get('id') in self.locals and v.get('id') in self.changing: held.append(self.local.get(v['id'], self.name(v['name'])))
        if held: e = E(f'(({", ".join(held)}) => {W(e, 2)})({", ".join(held)})')
        return e, any(p['id'] in used for p in ps)
    changing = set()
    def arg(self, n, sel=None, raw=False):
        """An argument of a message. A block for iOS itself becomes a real one."""
        t = typ(n)
        if '(^' not in t: 
            s = self.strip(n)
            if s.get('kind') == 'UnaryOperator' and s.get('opcode') == '&' and kind(typ(s['inner'][0])) == 'obj' and not raw: return E('null')       # NSError **: nobody writes to it
            return self.x(n)
        if self.null(n): return E('null')
        s = self.strip(n); literal = s.get('kind') == 'BlockExpr'; e, uses = self.block(s, sel not in SYNC) if literal else (self.x(n), False)
        if raw or sel is None: return e
        ret = re.match(r'(.*?)\s*\(\^', t).group(1).strip(); args = t[t.rindex('('):]
        if ret != 'void': return self.fail(n, f'{sel}: a block that returns something cannot be given to iOS from a script')
        if uses or not literal and args not in ('(void)', '()'): return self.fail(n, f'{sel}: a block for iOS gets no arguments in a script, and this one uses them')
        return E(f'$block({e})')
    def x_ObjCMessageExpr(self, n):
        sel, rk, inner = n['selector'], n.get('receiverKind', 'instance'), [c for c in n.get('inner', []) if 'kind' in c]; t = typ(n)
        st, self.statement = self.statement is n, None; cname = clean(n.get('classType', {}).get('qualType', '')) if rk == 'class' else None; recv = None
        if rk == 'instance': recv, inner = inner[0], inner[1:]
        elif rk.startswith('super'):
            if not self.method or self.cls not in self.own: return self.fail(n, '[super ...] is not possible in a hook')
            own = self.own[self.cls]; up = own['impl'].get('super', {}).get('name'); args = [W(self.arg(c, raw=True), 2) for c in inner]; return E(f'$toOwn(self, "{sel}", [{", ".join(args)}], {"$own_" + up if up in self.own else "null"})')
        st_cls = clean(typ(recv)).replace('*', '').split('<')[0].strip() if recv else cname; static = bool(recv and self.strip(recv).get('kind') == 'ObjCMessageExpr' and self.strip(recv).get('selector') == 'alloc')
        if st_cls in NOT_HERE or cname in NOT_HERE: return self.fail(n, NOT_HERE[st_cls if st_cls in NOT_HERE else cname])
        own = (cname or st_cls) in self.own or sel in self.added; raw = own or sel in HANDLED or cname in STATIC_BLOCKS
        if recv and not static and st_cls in VALUES and sel not in TABLES[VALUES[st_cls]] | TABLES['$value'] | TABLES['$any'] and sel not in self.added: return self.fail(n, f'-[{st_cls} {sel}] is not available in a script')
        if cname in STATIC_BLOCKS and any('(^' in typ(c) for c in inner) and f"'{sel}'" not in RUNTIME: return self.fail(n, f'+[{cname} {sel}] with a block is not possible in a script')
        args = [W(self.arg(c, sel, raw), 2) for c in inner]; tail = ''.join(', ' + a for a in args)
        if cname:
            if sel in ('class', 'self') and not args: return self.klass(cname)
            e = E(f'$m({self.klass(cname)}, "{sel}"{tail})') if cname in self.own else E(f'$k("{cname}", "{sel}"{tail})')
        else: e = E(f'$m({self.x(recv)}, "{sel}"{tail})')
        sure = cname in self.own or recv and self.strip(recv).get('referencedDecl', {}).get('name') == 'self'
        return e if st or sure or kind(t) in ('obj', 'void') else E(f'{e} ?? {zero(t)}', 3)
    def klass(self, name):
        if name in self.own: self.need(name); return E('$own_' + name)
        return E(f'$c("{name}")')
    def x_CallExpr(self, n):
        inner = [c for c in n['inner'] if 'kind' in c]; f, a = self.strip(inner[0]), inner[1:]; name = f.get('referencedDecl', {}).get('name') if f.get('kind') == 'DeclRefExpr' and f['referencedDecl']['kind'] == 'FunctionDecl' else None; self.statement = None
        if name is None: return E(f'{W(self.x(inner[0]), 20)}({", ".join(W(self.value(c), 2) for c in a)})')       # a block
        m = re.match(r'__l2j_(bare|orig)([\d_]+)$', name)
        if m:
            if self.late: return self.fail(n, '%orig in a block that runs later: the call is over by then. Call it before, or send the message again')
            if m.group(1) == 'orig': return E(f'orig({", ".join(W(self.x(c), 2) for c in a)})')
            if self.hook['new']: return self.fail(n, '%orig in a %new method')
            ps = self.params; return E('orig(' + (', '.join(self.name(p['name']) for p in ps) if any(p['id'] in self.assigned for p in ps) else '') + ')')
        if name == '__l2j_init':
            group = json.loads(self.x(a[0])); pairs = [self.x(c) for c in a[1:-1]]; self.started.add(group); given = '{ ' + ', '.join(f'{pairs[i]}: {pairs[i + 1]}' for i in range(0, len(pairs) - 1, 2)) + ' }' if pairs else ''; return E(f'$init_{str(self.logos.tag) if group == "_ungrouped" else group}({given})')
        if name in ('dispatch_once', '_dispatch_once'):
            t = self.x(self.strip(a[0])['inner'][0]); b = self.strip(a[1]); fn = self.block(b, False)[0] if b.get('kind') == 'BlockExpr' else self.x(a[1]); return E(f'({t} || ({t} = 1, ({fn})()))')
        name = re.sub(r'^_(dispatch_(?:sync|async|after))$', r'\1', name)
        if name == 'NSLog': return E(f'$NSLog({", ".join(W(self.x(c), 2) for c in a)})')
        if name in ('printf', 'os_log'): return E(f'$NSLog({", ".join(W(self.x(c), 2) for c in a)})')
        if name in ('objc_setAssociatedObject', 'objc_getAssociatedObject'):
            key = self.strip(a[1]); key = self.strip(key['inner'][0]) if key.get('kind') == 'UnaryOperator' else key; text = json.dumps(key['referencedDecl']['name']) if 'referencedDecl' in key else self.x(key)
            return E(INLINE[name].format(self.x(a[0]), text, W(self.value(a[2]), 2) if len(a) > 2 else ''))
        if name == 'CFNotificationCenterAddObserver' and len(a) > 3 and self.strip(a[1]).get('kind') == 'UnaryOperator': a = [a[0], {'kind': 'GNUNullExpr', 'type': {'qualType': 'id'}}, *a[2:]]
        own = self.function(n, name)
        if own: return E(f'{own}({", ".join(W(self.value(c), 2) for c in a)})')
        if name.startswith('dispatch_source_create') and self.x(a[0]) != '"timer"': return self.fail(n, 'dispatch_source_create: only timers are possible in a script')
        if name in INLINE:
            sync = name == 'dispatch_sync'; args = [self.block(self.strip(c), not sync)[0] if self.strip(c).get('kind') == 'BlockExpr' else self.x(c) if f'{{{i}}}' in INLINE[name] else E('') for i, c in enumerate(a)]; text = INLINE[name].format(*[W(x, 2) for x in args])
            if name == 'dispatch_time' and re.fullmatch(r'\((\d+)\) / 1e9', text): v = int(text[1:text.index(')')]) / 1e9; return E(repr(int(v) if v == int(v) else v))
            return E(text, 13 if name == 'dispatch_time' else 9 if name == 'sel_isEqual' else 15 if text.startswith('!') else 20)
        args = [W(self.x(c), 2) for c in a]
        if name in LIST: return E('[' + ', '.join(args) + ']')
        plain = re.sub(r'^__(builtin_|inline_|tg_)?', '', name); plain = plain[:-1] if plain.endswith('l') and plain[:-1] in MATH else plain
        if plain in MATH: return E(f'Math.{MATH[plain]}({", ".join(args)})')
        if re.search(r'\$C_' + re.escape(plain) + r'\b', RUNTIME): return E(f'$C_{plain}({", ".join(args)})')
        return self.fail(n, f'{name}(): ' + NEVER.get(name, 'this C function is not available in a script'))
    def x_CXXOperatorCallExpr(self, n):
        f, a, b = (n['inner'] + [{}])[:3]
        return self.store(a, self.value(b)) if self.strip(f).get('referencedDecl', {}).get('name') == 'operator=' and typ(a) in STRUCTS else self.fail(n, 'C++ objects are not possible in a script')
    x_CXXMemberCallExpr = lambda self, n: self.fail(n, 'C++ objects are not possible in a script')
    # -------- statements
    def braces(self, n):
        lines = self.many(n.get('inner', []))
        return '{}' if not lines else '{ ' + lines[0] + ' }' if len(lines) == 1 and len(lines[0]) < 150 and '\n' not in lines[0] else '{\n' + '\n'.join('  ' + l.replace('\n', '\n  ') for l in lines) + '\n}'
    def many(self, items): return [l for s in items for l in self.s(s)]
    def body(self, n): return self.braces(n) if n.get('kind') == 'CompoundStmt' else self.braces({'inner': [n]})
    def s(self, n):
        k = n.get('kind')
        if not k or k == 'NullStmt': return []
        if 'range' in n: self.at = self.line(n)
        f = getattr(self, 's_' + k, None)
        if f: return f(n)
        if k.endswith('Stmt'): self.fail(n, f'{k}: this is not possible in a script'); return []
        s = n
        while s.get('kind') in WRAPPERS or s.get('kind') in CASTS and s.get('castKind') in ('ToVoid', 'NoOp', 'ARCReclaimReturnedObject'): s = [c for c in s['inner'] if 'kind' in c][0]
        self.statement = s; e = self.x(s); self.statement = None; return [] if e in ('undefined', 'null') or re.fullmatch(r'[\w$.]+', e) else [(f'({e})' if e.startswith(('{', 'function')) else e) + ';']
    def s_CompoundStmt(self, n): return [self.braces(n)]
    def s_DeclStmt(self, n):
        out = []
        for d in n.get('inner', []):
            if d.get('kind') in ('RecordDecl', 'CXXRecordDecl', 'TypedefDecl'): self.record(d); continue
            if d.get('kind') != 'VarDecl': continue
            name = self.name(d['name'])
            if d.get('storageClass') == 'static':
                js = f'{self.fn}_{d["name"]}'; js = js if js not in self.taken else js + f'_{len(self.globals)}'; self.taken.add(js); self.local[d['id']] = js; self.globals.append(f'let {js} = {self.initial(d)};'); continue
            self.locals.add(d['id']); init = self.initial(d)
            if re.search(r'(?<![\w$.])' + re.escape(name) + r'(?![\w$:])', re.sub(r'"(\\.|[^"\\])*"', '""', init)):              # T x = f(x): an outer x
                new = f'{name}$'; self.local[d['id']] = new; name = new
            out.append(f'let {name} = {init};')
        return out
    def s_ReturnStmt(self, n): i = [c for c in n.get('inner', []) if 'kind' in c]; return [f'return {self.value(i[0])};' if i else 'return;']
    def s_IfStmt(self, n):
        i = [c for c in n['inner'] if 'kind' in c]; head = ''
        if n.get('hasInit') or n.get('hasVar'): return self.fail(n, 'if with a declaration') and []
        return [f'if ({self.cond(i[0])}) {self.body(i[1])}' + (' else ' + (self.s(i[2])[0] if i[2].get('kind') == 'IfStmt' else self.body(i[2])) if len(i) > 2 else '')]
    def s_WhileStmt(self, n): i = [c for c in n['inner'] if 'kind' in c]; return [f'while ({self.cond(i[0])}) {self.body(i[1])}']
    def s_DoStmt(self, n): return [f'do {self.body(n["inner"][0])} while ({self.cond(n["inner"][1])});']
    def s_ForStmt(self, n):
        init, _, test, step, body = (n['inner'] + [{}] * 5)[:5]; a = self.s(init) if init.get('kind') else []; first = a[0].rstrip(';') if a else ''
        for extra in a[1:]: first += ', ' + extra[4:].rstrip(';')
        self.statement = self.strip(step, False) if step.get('kind') else None
        return [f'for ({first}; {self.cond(test) if test.get("kind") else ""}; {self.x(step) if step.get("kind") else ""}) {self.body(body)}']
    def s_ObjCForCollectionStmt(self, n):
        v, c, body = [x for x in n['inner'] if 'kind' in x][:3]
        if v['kind'] == 'DeclStmt': d = v['inner'][0]; self.locals.add(d['id']); head = 'let ' + self.name(d['name'])
        else: head = self.x(v)
        return [f'for ({head} of $iter({self.x(c)})) {self.body(body)}']
    def s_BreakStmt(self, n): return ['break;']
    def s_ContinueStmt(self, n): return ['continue;']
    def s_SwitchStmt(self, n): i = [c for c in n['inner'] if 'kind' in c]; return [f'switch ({self.x(i[0])}) {self.body(i[1])}']
    def s_CaseStmt(self, n):
        i = [c for c in n['inner'] if 'kind' in c]
        if n.get('isGNURange'):
            a, b = (int(re.match(r'-?\d+', self.x(c)).group()) for c in i[:2])
            if b - a > 255: self.fail(n, 'a range of more than 256 cases')
            return [' '.join(f'case {v}:' for v in range(a, b + 1))] + self.s(i[2])
        return [f'case {self.x(i[0])}:'] + self.s(i[1])
    def s_DefaultStmt(self, n): return ['default:'] + self.s(n['inner'][0])
    def s_ObjCAutoreleasePoolStmt(self, n): return [self.braces(n['inner'][0])]
    def s_ObjCAtSynchronizedStmt(self, n): return [self.braces(n['inner'][1])]
    def s_ObjCAtThrowStmt(self, n): i = [c for c in n.get('inner', []) if 'kind' in c]; return [f'throw {self.x(i[0]) if i else "$e"};']
    def s_ObjCAtTryStmt(self, n):
        out = 'try ' + self.braces(n['inner'][0]); rest = n['inner'][1:]; catches = [c for c in rest if c.get('kind') == 'ObjCAtCatchStmt']; final = [c for c in rest if c.get('kind') == 'ObjCAtFinallyStmt']
        if catches:
            i = [c for c in catches[0]['inner'] if 'kind' in c]; v = i[0] if i[0]['kind'] == 'VarDecl' else None
            if v: self.locals.add(v['id']); self.exceptions.add(v['id'])
            out += f' catch ({self.name(v["name"]) if v and v.get("name") else "$e"}) ' + self.braces(i[-1])
        elif not final: out += ' catch ($e) {}'
        return [out + (' finally ' + self.braces(final[0]['inner'][0]) if final else '')]
    exceptions = set()
    def s_AttributedStmt(self, n): return self.s([c for c in n['inner'] if c.get('kind', '').endswith('Stmt')][-1])
    # -------- functions, classes, hooks
    def scope(self, d, fn, hook=None, method=None, cls=None):
        self.local, self.locals, self.late, self.fn, self.hook, self.method, self.cls = {}, set(), False, fn, hook, method, cls; self.params = [c for c in d.get('inner', []) if c.get('kind') == 'ParmVarDecl']
        def find(n):
            if isinstance(n, dict):
                if n.get('kind') in ('ParmVarDecl', 'VarDecl') and n.get('storageClass') != 'static': self.locals.add(n['id'])
                for c in n.get('inner', []): find(c)
        find(d); self.changing = set()
        def after_block(n, blocks):                           # variables that change once a block has them
            if not isinstance(n, dict): return
            k = n.get('kind')
            if k == 'Capture': blocks.add(n.get('var', {}).get('id'))
            loop = k in ('ForStmt', 'WhileStmt', 'DoStmt', 'ObjCForCollectionStmt')
            if k in ('BinaryOperator', 'CompoundAssignOperator', 'UnaryOperator') and (n.get('opcode', '').endswith('=') and n['opcode'] not in ('==', '!=', '<=', '>=') or n.get('opcode') in ('++', '--')):
                t = self.strip(n['inner'][0])
                while t.get('kind') == 'MemberExpr': t = self.strip(t['inner'][0])
                i = t.get('referencedDecl', {}).get('id')
                if i in blocks: self.changing.add(i)
            for _ in range(2 if loop else 1):
                for c in n.get('inner', []): after_block(c, blocks)
        after_block(d, set())
        names = [self.name(p.get('name', f'$p{i}')) for i, p in enumerate(self.params)]; body = [c for c in d['inner'] if c.get('kind') == 'CompoundStmt'][0]; return names, self.braces(body)
    def drain(self):
        while self.queue:
            logos, d, js = self.queue.pop(0); self.logos = logos; self.at = self.line(d)
            if d.get('variadic'): self.fail(d, 'a function of the tweak with "..." is not possible in a script')
            names, body = self.scope(d, js); self.out.append(f'function {js}({", ".join(names)}) {body}')
    def need(self, name):
        c = self.own[name]
        if 'asked' in c: return
        c['asked'] = True; was = (self.logos, self.local, self.locals, self.late, self.fn, self.method, self.cls, self.params, self.changing, self.statement, getattr(self, 'hook', None)); self.logos = c['logos']; d = c['impl']; up = d.get('super', {}).get('name')
        if up is None: up = next((f.get('super', {}).get('name') for f in self.faces.get(name, []) if 'super' in f), 'NSObject')
        if up in self.own: self.need(up)
        elif up not in ('NSObject', None): self.fail(d, f'{name}: a class of the tweak can only inherit from NSObject in a script, not from {up}')
        ivars, props, tables, types = {}, {}, ({}, {}), {}; decls = [x for f in self.faces.get(name, []) for x in f.get('inner', [])] + d.get('inner', [])
        for x in decls:
            if x.get('kind') == 'ObjCIvarDecl': ivars[x['name']] = zero(typ(x))
        for x in decls:
            if x.get('kind') == 'ObjCPropertyDecl' and not x.get('class'):
                p = x['name']; syn = next((i.get('ivarDecl', {}).get('name') for i in d.get('inner', []) if i.get('kind') == 'ObjCPropertyImplDecl' and i.get('propertyDecl', i.get('property', {})).get('name') == p), None) or '_' + p; ivars.setdefault(syn, zero(typ(x)))
                props[x.get('getter', {}).get('name', p)] = syn; props[x.get('setter', {}).get('name', 'set' + p[0].upper() + p[1:] + ':')] = syn
        for m in d.get('inner', []):
            if m.get('kind') != 'ObjCMethodDecl' or not any(x.get('kind') == 'CompoundStmt' for x in m.get('inner', [])): continue
            sel = m['name']; static = not m.get('instance', True); self.at = self.line(m); names, body = self.scope(m, name + '_' + re.sub(r'\W', '_', sel), None, sel, name); tables[static][sel] = f'(self{"".join(", " + x for x in names)}) => {body}'
            if not static: types[sel] = encoding(clean(m.get('returnType', {}).get('desugaredQualType') or m.get('returnType', {}).get('qualType', 'id'))) + '@:' + ''.join(encoding(typ(p)) for p in self.params)
        show = lambda t, f=lambda v: v: '{' + ''.join(f'\n  {json.dumps(k)}: {f(v)},' for k, v in t.items()).replace('\n', '\n') + ('\n}' if t else '}')
        self.classes.append(f'const $own_{name} = new $Class("{name}", {"$own_" + up if up in self.own else "null"}, {{ {", ".join(f"{k}: {v}" for k, v in ivars.items())} }}, {json.dumps(props)}, {show(tables[0], lambda v: v.replace(chr(10), chr(10) + "  "))}, {show(tables[1], lambda v: v.replace(chr(10), chr(10) + "  "))}, {json.dumps(types)});')
        self.logos, self.local, self.locals, self.late, self.fn, self.method, self.cls, self.params, self.changing, self.statement, self.hook = was
    def run(self, files):
        self.classes, self.started, inits, last = [], set(), [], []
        for l in files:
            for h in l.hooks: self.added |= {h['sel']} if h['new'] else set()
            for p in l.props: self.added |= {p['getter'], p['setter']}
            for c in getattr(l, 'categories', []): self.added |= {m['name'] for m in c.get('inner', []) if m.get('kind') == 'ObjCMethodDecl'}
        for l in files:
            self.logos = l; groups = {}
            for i, p in enumerate(l.props): groups.setdefault('_ungrouped', []).extend([f'$add("{p["cls"]}", "{p["getter"]}", "@@:", self => $getAssoc(self, "{p["cls"]}.{p["name"]}"));', f'$add("{p["cls"]}", "{p["setter"]}", "v@:@", (self, v) => $setAssoc(self, "{p["cls"]}.{p["name"]}", v));'])
            for p in l.props:
                if kind(clean(p['type'])) not in ('obj',): self.errors.append(f'{l.path}: %property {p["name"]}: only objects are possible in a script (an NSNumber for a number)')
            for c in getattr(l, 'categories', []):
                cname = c.get('interface', {}).get('name')
                for m in c.get('inner', []):
                    if m.get('kind') != 'ObjCMethodDecl' or not any(x.get('kind') == 'CompoundStmt' for x in m.get('inner', [])): continue
                    if not m.get('instance', True): self.fail(m, 'a class method in a category: make it a function'); continue
                    names, body = self.scope(m, 'category'); types = encoding(clean(m['returnType'].get('desugaredQualType') or m['returnType']['qualType'])) + '@:' + ''.join(encoding(typ(p)) for p in self.params); groups.setdefault('_ungrouped', []).append(f'$add("{cname}", "{m["name"]}", "{types}", (self{"".join(", " + x for x in names)}) => {body});')
            for h in l.hooks:
                d = l.functions.get(f'__l2j_hook{h["n"]}')
                if d is None: continue                         # (#if took it out)
                self.params = [p for p in d['inner'] if p.get('kind') == 'ParmVarDecl'][2:]; names, body = self.hooked(d, h)
                line = f'// {os.path.basename(h["path"])}:{h["line"]}\n'; args = ''.join(', ' + x for x in names); cname = ('+' if h['meta'] else '') + h['cls']
                target = f'$name(given, "{h["cls"]}")'; target = f'"+" + {target}' if h['meta'] else target
                if h['group'] not in l.given: target = json.dumps(cname)
                if h['new']:
                    if h['meta']: self.errors.append(f'{h["path"]}:{h["line"]}: %new of a class method: make it a function'); continue
                    types = encoding(self.result(d)) + '@:' + ''.join(encoding(typ(p)) for p in self.params); groups.setdefault(h['group'], []).append(line + f'$add({target}, "{h["sel"]}", "{types}", (self{args}) => {body});')
                else: groups.setdefault(h['group'], []).append(line + f'hook({target}, "{h["sel"]}", (self, orig{args}) => {body});')
            for c in (c for c in l.ctors if c in l.functions): last.append(f'{self.function({}, c)}();')
            for g, items in groups.items():
                tag = f'$init_{l.tag}' if g == '_ungrouped' else f'$init_{g}'
                if g == '_ungrouped' and '_ungrouped' not in l.inits:
                    inits.append('\n'.join(items)) if g not in l.given else None
                else: inits.append(f'function {tag}({"given" if g in l.given else ""}) {{\n' + '\n'.join('  ' + x.replace('\n', '\n  ') for x in items) + '\n}')
                if g != '_ungrouped' and g not in l.inits and not any(g in o.inits for o in files): self.notes.append(f'{l.path}: %group {g} is never started with %init({g})')
        self.drain(); return inits, last
    def result(self, d): return clean(re.match(r'(.*?)\s*\(', d['type'].get('desugaredQualType') or d['type']['qualType']).group(1)) if '(^' not in d['type']['qualType'].split('(')[0] else 'id'
    def hooked(self, d, h):
        ps = [c for c in d['inner'] if c.get('kind') == 'ParmVarDecl']; inner = [c for c in d['inner'] if c not in ps[:2]]; cmd = ps[1]['id']
        fake = dict(d, inner=inner); was = len(self.errors); names, _ = self.scope(fake, 'hook' + h['n'], h); del self.errors[was:]; self.globals = self.globals[:]
        # (scope() once more with the two first parameters known)
        self.local = {cmd: json.dumps(h['sel'])}; self.locals |= {ps[0]['id'], cmd}; self.fn = re.sub(r'\W', '_', h['cls'] + '_' + h['sel']).strip('_'); self.params = ps[2:]
        body = [c for c in inner if c.get('kind') == 'CompoundStmt'][0]; self.hook = h; self.late = False; return names, self.braces(body)

# ------------------------------------------------------------------ putting it together
def runtime(used):
    parts = {}; order = []
    for chunk in re.split(r'\n\n+', RUNTIME):
        chunk = '\n'.join(l for l in chunk.split('\n') if not re.match(r'^//( ----|  ?[A-Z])', l)).strip()
        if not chunk or chunk.startswith('//') and '\n' not in chunk: continue
        names = re.findall(r'(?:^(?:const|let|class|function)\s+|,\s+)(\$\w+)(?=\s*(?:=|\{|\())', chunk.split('\n')[0] if chunk.startswith(('function', 'class')) else chunk.replace('\n  ', ' '), re.M)
        first = re.match(r'(?:const|let|class|function)\s+(\$\w+)', re.sub(r'^//.*\n', '', chunk)); names = [first.group(1)] + [x for x in re.findall(r'(?<=, )(\$\w+) = ', chunk.split('\n')[0])] if first else []
        order.append((names, chunk))
    have = {n for names, _ in order for n in names}; want = {x for x in re.findall(r'\$\w+', used) if x in have}; take = set()
    while True:
        new = [i for i, (names, chunk) in enumerate(order) if i not in take and (set(names) & want or not names and {re.search(r'\$\w+', chunk).group()} & want and not chunk.startswith('//') or chunk.startswith('for (') and set(re.findall(r'(\$\w+)[.\[]', chunk)) & want)]
        if not new: break
        for i in new: take.add(i); want |= {x for x in re.findall(r'\$\w+', order[i][1]) if x in have}
    return '\n'.join(order[i][1] for i in sorted(take))

def convert(paths, package=None):
    """The script of a tweak, from its Logos and Objective-C files. Raises Stop with what is not possible."""
    package = package or {}; prefs = package.get('prefs', []); files = [Logos(p, i) for i, p in enumerate(paths)]; errors = [e for f in files for e in f.errors]
    if errors: raise Stop('\n'.join(errors))
    w = Writer(package.get('id', 'tweak'), prefs); tools = toolchain()
    with tempfile.TemporaryDirectory() as folder:
        for f in files:
            f.given = {m.group(1) or '_ungrouped' for m in re.finditer(r'%init\s*\(\s*(?:(\w+)\s*(?:,|(?=\))))?(?=[^)]*=)', f.mask)}; w.load(f, compile_tree(f, folder, tools))
    inits, last = w.run(files)
    if w.errors: raise Stop('\n'.join(sorted(dict.fromkeys(w.errors), key=lambda e: [int(x) if x.isdigit() else x for x in re.split(r':(\d+):', e, maxsplit=1)[:2]])))
    if not inits and not last: raise Stop('no %hook and no %ctor found')
    keys = [p['key'] for p in prefs if p.get('key')]; body = '\n'.join(w.classes + w.globals + w.out + inits + last); head = runtime(body); values = {p['key']: p['values'] for p in prefs if 'values' in p}
    for name, v in (('$ID', 'Jinsb_' + re.sub(r'\W', '_', w.ident)), ('$KEYS', keys), ('$CHOICES', values), ('$OPTIONS', {p['key']: p['options'] for p in prefs if p.get('kind') == 'choice'})):
        if re.search(re.escape(name) + r'\b', head + body): head = f'const {name} = {json.dumps(v, ensure_ascii=False)};\n' + head
    title = ', '.join(os.path.basename(p) for p in paths); return f'// Written by tools/logos2js.py from {title}: change that, not this.\n{head}\n\n// ---------------- {title} ----------------\n{body}\n', list(dict.fromkeys(w.notes))

SOURCES = ('.x', '.xm', '.m', '.mm')
def sources(folder):
    found = sorted(os.path.join(folder, f) for f in os.listdir(folder) if f.endswith(SOURCES))
    if found: return found
    return sorted(os.path.join(d, f) for d, sub, fs in os.walk(folder) if not re.search(r'pref|\.theos|packages|layout|/obj', d[len(folder):], re.I) for f in fs if f.endswith(SOURCES))

def settings(project):
    """The settings of a PreferenceLoader bundle (Root.plist) as those of package.json"""
    plist = next((os.path.join(d, 'Root.plist') for d, _, fs in os.walk(project) if 'Root.plist' in fs), None); out = []; notes = []
    if not plist: return out, notes, None
    for c in plistlib.load(open(plist, 'rb')).get('items', []):
        cell, key, title = c.get('cell', ''), c.get('key'), c.get('label') or ''
        if cell == 'PSGroupCell':
            for text in (c.get('label'), c.get('footerText')):
                if text: out.append({'kind': 'note', 'title': text})
        elif cell == 'PSSwitchCell' and key: out.append({'key': key, 'title': title or key, 'kind': 'switch', 'default': bool(c.get('default', False))})
        elif cell == 'PSSliderCell' and key: lo, hi = c.get('min', 0), c.get('max', 1); out.append({'key': key, 'title': title or key, 'kind': 'slider', 'default': c.get('default', lo), 'min': lo, 'max': hi, 'step': c.get('segmentCount') and (hi - lo) / c['segmentCount'] or (1 if hi - lo > 20 else (hi - lo) / 100)})
        elif cell in ('PSEditTextCell', 'PSSecureEditTextCell') and key: out.append({'key': key, 'title': title or key, 'kind': 'text', 'default': str(c.get('default', ''))})
        elif cell in ('PSLinkListCell', 'PSSegmentCell') and key and c.get('validTitles'):
            titles, values = [str(t) for t in c['validTitles']], c.get('validValues', c['validTitles']); d = c.get('default', values[0]); out.append({'key': key, 'title': title or key, 'kind': 'choice', 'options': titles, 'values': dict(zip(titles, values)), 'default': titles[values.index(d)] if d in values else titles[0]})
        elif cell not in ('PSButtonCell', 'PSLinkCell', 'PSStaticTextCell', 'PSTitleValueCell'): notes.append(f'{plist}: the cell {cell or "?"} ({key or title or "-"}) has no counterpart')
    return out, notes, os.path.dirname(plist)

def package_of(project):
    control = {}; path = os.path.join(project, 'control')
    if os.path.isfile(path):
        for l in open(path, encoding='utf-8'):
            if ':' in l and not l.startswith(' '): k, v = l.split(':', 1); control[k.strip().lower()] = v.strip()
    name = control.get('name') or os.path.basename(os.path.abspath(project)); p = {'id': re.sub(r'[^A-Za-z0-9._-]', '-', control.get('package') or 'com.example.' + name.lower()), 'name': name, 'version': control.get('version', '1.0')}
    if control.get('author') or control.get('maintainer'): p['author'] = re.sub(r'\s*<[^>]*>', '', control.get('author') or control['maintainer'])
    if control.get('description'): p['description'] = control['description']
    p['section'] = control.get('section', 'Tweaks'); notes = []
    for f in sorted(os.listdir(project)):
        if not f.endswith('.plist'): continue
        try: bundles = plistlib.load(open(os.path.join(project, f), 'rb')).get('Filter', {}).get('Bundles', [])
        except Exception:
            bundles = re.findall(r'"([\w.-]+)"', (re.search(r'Bundles\s*=\s*\(([^)]*)\)', open(os.path.join(project, f), encoding='utf-8', errors='replace').read()) or [None, ''])[1])
        apps = [b for b in bundles if b != 'com.apple.springboard']
        if apps and 'com.apple.springboard' not in bundles: p['app'] = apps[0]
        if len(bundles) > 1: notes.append(f'{f}: a tweak of a source runs in one place, here {p.get("app", "SpringBoard")} (of {", ".join(bundles)})')
    prefs, more, folder = settings(project); p['prefs'] = prefs; return p, notes + more, folder

def main():
    a = argparse.ArgumentParser(description='A Logos tweak as the script of a jinsb source'); a.add_argument('input'); a.add_argument('-o', '--out'); a = a.parse_args()
    try:
        if os.path.isdir(a.input):
            if not a.out: raise Stop('give -o <folder of the tweak in your source>')
            there = os.path.join(a.out, 'package.json'); package, notes, icons = (json.load(open(there, encoding='utf-8')), [], None) if os.path.isfile(there) else package_of(a.input)
            files = sources(a.input)
            if not files: raise Stop(f'no .x, .xm, .m or .mm file in {a.input}')
            script, more = convert(files, package); os.makedirs(a.out, exist_ok=True); open(os.path.join(a.out, 'tweak.js'), 'w', encoding='utf-8').write(script)
            if not os.path.isfile(there): json.dump(package, open(there, 'w', encoding='utf-8'), ensure_ascii=False, indent=2)
            icon = next((os.path.join(icons, n) for n in ('icon@3x.png', 'icon@2x.png', 'icon.png') if icons and os.path.isfile(os.path.join(icons, n))), None)
            if icon and not os.path.isfile(os.path.join(a.out, 'icon.png')): shutil.copyfile(icon, os.path.join(a.out, 'icon.png'))
            notes += more; out = os.path.join(a.out, 'tweak.js')
        else:
            beside = os.path.join(os.path.dirname(os.path.abspath(a.input)), 'package.json'); package = json.load(open(beside, encoding='utf-8')) if os.path.isfile(beside) else {}
            script, notes = convert([a.input], package); out = a.out or os.path.splitext(a.input)[0] + '.js'; open(out, 'w', encoding='utf-8').write(script)
    except Stop as e: sys.exit(f'{e}\nlogos2js: not converted')
    for n in notes: print('note: ' + n, file=sys.stderr)
    print(f'{out}: {len(script.encode()) / 1024:.0f} KB')
if __name__ == '__main__': main()
