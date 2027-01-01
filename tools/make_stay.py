#!/usr/bin/env python3
# make_stay.py      writes jinsb/stay.json: the engine that lives in SpringBoard (jinsb/resident.js) and the tweaks of the app that
# can live there with it (tweak_sources/<name>/stay.js). build.sh runs it; run it yourself before a build in Xcode.
import json, os
root = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..'); read = lambda *p: open(os.path.join(root, *p), encoding='utf-8').read(); folder = os.path.join(root, 'tweak_sources')
tweaks = {n: read('tweak_sources', n, 'stay.js') for n in sorted(os.listdir(folder)) if os.path.isfile(os.path.join(folder, n, 'stay.js'))}
with open(os.path.join(root, 'jinsb', 'stay.json'), 'w', encoding='utf-8', newline='\n') as f: json.dump({'engine': read('jinsb', 'resident.js'), 'tweaks': tweaks}, f, ensure_ascii=False, indent=1); f.write('\n')
