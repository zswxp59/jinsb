#!/usr/bin/env python3
# make_app_engine.py      writes jinsb/AppEngine/: the engine (Pump, Inject, Bridge, Hook, TweakRT, Script, Resident) compiled once
# more for every app that can be entered during one run, each copy with its own symbol names and its own state.
# Run it again after adding a global function, variable or class to one of those files.
import os, re
here = os.path.dirname(os.path.abspath(__file__)); src = os.path.join(here, '..', 'jinsb'); out = os.path.join(src, 'AppEngine')
FILES = ['Pump', 'Inject', 'Bridge', 'Hook', 'TweakRT', 'Script', 'Resident']; SLOTS = 10
text = ''.join(open(os.path.join(src, f + e), encoding='utf-8').read() for f in FILES for e in ('.m', '.h') if os.path.isfile(os.path.join(src, f + e)))
text += open(os.path.join(src, 'RLTweak.h'), encoding='utf-8').read()
words = set(re.findall(r'\b(?:rl_|g_rl_|g_inj_|g_pump|g_slow_to_|g_local_handoff|g_test_abort_next|pump_|inj_|inject_|script_|rc_signer)\w*', text))
words |= {'RLProxy', 'JSBox', 'JSPtr', 'ScriptHook', 'ScriptTweak', 'ScriptFixed', 'MSHookMessageEx', 'MSHookFunction', 'rl_orig_c'}
words -= {w for w in words if w.startswith(('rl_pref', 'rl_rawAlloc', 'rl_orig_', 'rl_blk_stub_'))} - {'rl_orig_c'}
words = {w for w in words if not w.endswith('_') or w == 'g_slow_to_'}
os.makedirs(out, exist_ok=True)
for fn in os.listdir(out):
    if re.match(r'^(AppEngine\d+\.h|AE\d+_.+\.m)$', fn):
        os.remove(os.path.join(out, fn))
for n in range(1, SLOTS + 1):
    with open(f'{out}/AppEngine{n}.h', 'w') as f:
        f.write(f'// written by tools/make_app_engine.py: names of engine {n}\n#define RL_APP_ENGINE {n}\n#define RL_EP "ae{n}_"\n' + ''.join(f'#define {w} ae{n}_{w}\n' for w in sorted(words)))
    for m in FILES: open(f'{out}/AE{n}_{m}.m', 'w').write(f'#include "AppEngine{n}.h"\n#include "../{m}.m"\n')
with open(f'{out}/AppEngines.h', 'w') as f:
    f.write('// written by tools/make_app_engine.py: list of compiled app engines\n')
    f.write('#define APP_ENGINE_DECLS ' + ' '.join(f'ENGINE({n})' for n in range(1, SLOTS + 1)) + '\n')
    f.write('#define APP_ENGINE_LIST  ' + ', '.join(f'E({n})' for n in range(1, SLOTS + 1)) + '\n')
print(f'{out}: {SLOTS} engines, {len(words)} names')
