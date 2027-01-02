#!/usr/bin/env python3
# make_source.py <source folder> -o <output folder>      builds a source that a web server can serve as it is
# make_source.py <source folder> --inline <file.json>    the same as one file (the source built into the app)
#
# The source folder:
#   source.json                      { "name", "description", "icon": "icon.png" }
#   tweaks/<Name>/package.json       { "id", "name", "version", "author", "description", "section", "only", "prefs": [...] }
#   tweaks/<Name>/Tweak.x            the tweak, in Logos (any .x, .xm, .m, .mm): tools/logos2js.py makes its script
#   tweaks/<Name>/tweak.js           or the script itself, which counts if both are there
#   tweaks/<Name>/icon.png           optional
import argparse, base64, hashlib, json, os, re, shutil, sys
import logos2js

def die(msg): sys.exit('make_source: ' + msg)
def load(path):
    try: return json.load(open(path, encoding='utf-8'))
    except Exception as e: die(f'{path}: {e}')

ap = argparse.ArgumentParser(); ap.add_argument('folder'); ap.add_argument('-o', '--out'); ap.add_argument('--inline')
a = ap.parse_args()
if bool(a.out) == bool(a.inline): die('give -o <folder> or --inline <file>')
src = load(os.path.join(a.folder, 'source.json'))
if not isinstance(src.get('name'), str): die('source.json needs "name"')
KINDS = {'switch', 'slider', 'text', 'choice', 'note'}
packages = []
tweaks = os.path.join(a.folder, 'tweaks')
for name in sorted(os.listdir(tweaks)) if os.path.isdir(tweaks) else []:
    d = os.path.join(tweaks, name)
    if not os.path.isfile(os.path.join(d, 'package.json')): continue
    p = load(os.path.join(d, 'package.json'))
    for k in ('id', 'name', 'version'):
        if not isinstance(p.get(k), str) or not p[k]: die(f'{name}/package.json needs "{k}" (text)')
    if not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9._-]{0,99}', p['id']): die(f'{name}: "id" may hold letters, digits, ".", "-", "_"')
    if any(q['id'] == p['id'] for q, _, _ in packages): die(f'{name}: the id {p["id"]} is used twice')
    if p.get('only') not in (None, 'duo', 'bar'): die(f'{name}: "only" is "duo" (the two-display iPhone) or "bar" (every other device)')
    if 'app' in p and not (isinstance(p['app'], str) and re.fullmatch(r'[A-Za-z0-9.-]+', p['app'])): die(f'{name}: "app" is the bundle identifier of the app the tweak runs in')
    js = os.path.join(d, 'tweak.js')
    if not os.path.isfile(js) and not logos2js.sources(d): die(f'{name}: no Tweak.x and no tweak.js')
    for r in p.get('prefs', []):
        if r.get('kind') not in KINDS: die(f'{name}: a setting needs "kind": one of {sorted(KINDS)}')
        if r['kind'] != 'note' and not r.get('key'): die(f'{name}: a setting needs "key"')
    icon = os.path.join(d, 'icon.png')
    if os.path.isfile(js): script = open(js, encoding='utf-8').read()
    else:
        try: script, notes = logos2js.convert(logos2js.sources(d), p)
        except logos2js.Stop as e: die(f'{name}: this cannot become a script:\n{e}')
        for n in notes: print('note: ' + n, file=sys.stderr)
    packages.append((p, script, icon if os.path.isfile(icon) else None))
if not packages: die('no tweak found in ' + tweaks)
src_icon = os.path.join(a.folder, src.get('icon', 'icon.png'))
b64 = lambda path: base64.b64encode(open(path, 'rb').read()).decode()
INDEX = ('id', 'name', 'version', 'author', 'description', 'section', 'only', 'app')

if a.inline:
    repo = {'name': src['name'], 'description': src.get('description', ''), 'packages': []}
    if os.path.isfile(src_icon): repo['iconData'] = b64(src_icon)
    for p, js, icon in packages:
        e = {k: p[k] for k in INDEX if k in p}; e['prefs'] = p.get('prefs', []); e['script'] = js
        if icon: e['iconData'] = b64(icon)
        repo['packages'].append(e)
    json.dump(repo, open(a.inline, 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    print(f'{a.inline}: {len(packages)} tweak(s)')
else:
    os.makedirs(os.path.join(a.out, 'packages'), exist_ok=True); os.makedirs(os.path.join(a.out, 'icons'), exist_ok=True)
    repo = {'name': src['name'], 'description': src.get('description', ''), 'packages': []}
    if os.path.isfile(src_icon): shutil.copyfile(src_icon, os.path.join(a.out, 'icon.png')); repo['icon'] = 'icon.png'
    for p, js, icon in packages:
        body = {k: p[k] for k in INDEX if k in p}; body['prefs'] = p.get('prefs', []); body['script'] = js
        data = json.dumps(body, ensure_ascii=False, indent=1).encode('utf-8')
        rel = f'packages/{p["id"]}-{p["version"]}.json'; open(os.path.join(a.out, rel), 'wb').write(data)
        e = {k: p[k] for k in INDEX if k in p}; e['file'] = rel; e['sha256'] = hashlib.sha256(data).hexdigest()
        if icon: shutil.copyfile(icon, os.path.join(a.out, 'icons', p['id'] + '.png')); e['icon'] = f'icons/{p["id"]}.png'
        repo['packages'].append(e)
    json.dump(repo, open(os.path.join(a.out, 'repo.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    print(f'{a.out}/repo.json: {len(packages)} tweak(s). Put the folder on a web server and add its address in the app.')
