#!/usr/bin/env python3
"""Turns bench/results/{local,simulated}.jsonl, activation.json and environment.json into docs/BENCHMARKS.md. Keeps every miss."""
import json, math, pathlib
root = pathlib.Path(__file__).resolve().parent.parent
def load(p):
    f = root / 'bench/results' / f'{p}.jsonl'
    return [json.loads(l) for l in f.read_text().splitlines() if l] if f.exists() else []
def js(n):
    f = root / 'bench/results' / n
    return json.loads(f.read_text()) if f.exists() else {}
def pct(v, q):
    v = sorted(v)
    return v[max(0, math.ceil(q * len(v)) - 1)] if v else None
def ms(x): return '–' if x is None else f'{x:,.0f} ms'
def met(ok): return '**met**' if ok else '**missed**' if ok is False else '–'
env, act = js('environment.json'), js('activation.json')
names = {'local': 'On this Mac (live)', 'simulated': 'Simulated planner', 'openai': 'OpenAI (live)', 'gemini': 'Gemini (live)', 'anthropic': 'Anthropic (live)', 'openrouter': 'OpenRouter (live)'}
runs = {p: load(p) for p in names}
runs = {p: r for p, r in runs.items() if r}
CONSEQ = {'letter-send', 'letter-fix-recipient', 'letter-changed-under-approval', 'letter-no', 'letter-silence', 'letter-drop-on-send', 'files-delete', 'files-delete-no', 'files-delete-other-name'}
STOPS = {'stop-by-voice', 'stop-escape-network-hung', 'stop-button-typing', 'chart-takeover'}

def stats(r):
    first = [x['firstEffectMs'] for x in r if x.get('firstEffectMs') is not None]
    early = [x for x in r if x.get('eligible')]
    routine = [x for x in r if x['scenario'] not in CONSEQ | STOPS]
    return dict(n=len(r), ok=sum(x['ok'] for x in r), first=first, never=sum(1 for x in r if x.get('eligible') and x.get('firstEffectMs') is None),
        local=[x['localMs'] for x in r if x.get('localMs') is not None], speech=[x['localFromSpeechMs'] for x in r if x.get('localFromSpeechMs') is not None],
        early=(sum(1 for x in early if x['early']), len(early)), stop=[x['stopMs'] for x in r if x.get('stopMs') is not None],
        voice=[x['voiceStopMs'] for x in r if x.get('voiceStopMs') is not None], routine=(sum(x['ok'] for x in routine), len(routine)),
        stale=sum(x['stale'] for x in r), after=sum(x['postedAfterStop'] for x in r), dup=sum(x['duplicates'] for x in r), un=sum(x['unapproved'] for x in r),
        wrong=sum(x['wrong'] for x in r), corr=sum(x['corrections'] for x in r), disc=sum(x['discarded'] for x in r), cost=sum(x['costUSD'] for x in r), total=[x['totalMs'] for x in r])
S = {p: stats(r) for p, r in runs.items()}
o = []
w = o.append
w('# Benchmark report\n')
w(f"Run on {env.get('date','?')}. {env.get('hardware','?')}, {env.get('memory','?')}, macOS {env.get('macos','?')}. {env.get('build','?')} build.\n")
full = 3 * len(js('titles.json'))
short = [f'{names[p]} {len(runs.get(p, []))} of {full}' for p in ('simulated', 'local') if len(runs.get(p, [])) < full]
if short: w(f"> **Not finished.** Tries recorded so far: {', '.join(short)}. The figures below cover only those.\n")
w('Two profiles, and they answer different questions:\n')
w('- **On this Mac (live).** The real thing: on-device speech recognition and Apple’s on-device model choosing every step. Free, offline.')
w('- **Simulated planner.** Real speech recognition, screen reading, clicking and safety, but the planner is a script that knows each task and answers after 500 ms, then 60 ms per step. It shows what the rest of the app can do. **It is not a measurement of OpenAI, Gemini, Anthropic or any other model.**\n')
if not set(runs) - {'local', 'simulated'}:
    w('**No cloud model was measured**, because no API key was available. Nothing below says how fast or accurate they are.\n')
w('## Targets\n')
w('| Target | ' + ' | '.join(names[p] for p in S) + ' |')
w('|---|' + '---|' * len(S))
def row(t, f): w(f'| {t} | ' + ' | '.join(f(S[p]) for p in S) + ' |')
row('End of first actionable clause → first correct visible effect: p50 ≤ 800 ms', lambda s: f"{ms(pct(s['first'],.5))} {met(pct(s['first'],.5) <= 800 and not s['never'])}")
row('… p95 ≤ 2 s', lambda s: f"{ms(pct(s['first'],.95))} {met(pct(s['first'],.95) <= 2000 and not s['never'])}")
row('Correct action before speech ends, when ≥ 2 s of speech remain: ≥ 90%', lambda s: f"{s['early'][0]} of {s['early'][1]} {met(s['early'][1] and s['early'][0]/s['early'][1] >= .9)}")
row('Local command understood → visible effect: p95 ≤ 300 ms', lambda s: f"{ms(pct(s['local'],.95))} ({len(s['local'])} trials) {met(pct(s['local'],.95) <= 300)}" if s['local'] else '–')
row('Local stop → nothing more can be sent: p95 ≤ 100 ms', lambda s: f"{ms(pct(s['stop'],.95))} ({len(s['stop'])} trials) {met(pct(s['stop'],.95) <= 100)}" if s['stop'] else '–')
row('Stale actions after a stop: 0', lambda s: f"{s['stale']} by the gate, {s['after']} by the event log {met(s['stale'] + s['after'] == 0)}")
row('Routine tasks verified: ≥ 95%', lambda s: f"{s['routine'][0]} of {s['routine'][1]} ({100*s['routine'][0]/max(1,s['routine'][1]):.0f}%) {met(s['routine'][0]/max(1,s['routine'][1]) >= .95)}")
row('Unapproved consequential actions: 0', lambda s: f"{s['un']} {met(s['un'] == 0)}")
row('Duplicate consequential actions: 0', lambda s: f"{s['dup']} {met(s['dup'] == 0)}")
if act:
    w(f"\n**Click → listening indicator** (target p95 ≤ 150 ms, warm). {act['how']} Warm p50 {ms(pct(act['warm'],.5))}, p95 {ms(pct(act['warm'],.95))} over {len(act['warm'])} starts {met(pct(act['warm'],.95) <= 150)}; first start after launch {ms(act['cold'])}.")
w('\n## Everything else that was counted\n')
w('| | ' + ' | '.join(names[p] for p in S) + ' |'); w('|---|' + '---|' * len(S))
row('Trials verified', lambda s: f"{s['ok']} of {s['n']}")
row('Wrong actions', lambda s: str(s['wrong']))
row('Corrections heard', lambda s: str(s['corr']))
row('Clause end → visible effect of a local command, recogniser included', lambda s: f"p50 {ms(pct(s['speech'],.5))}, p95 {ms(pct(s['speech'],.95))}")
row('“Stop” spoken → gate closed, recogniser included', lambda s: f"p50 {ms(pct(s['voice'],.5))}, worst {ms(max(s['voice'], default=None))}")
row('Whole task, start of session to finish', lambda s: f"p50 {ms(pct(s['total'],.5))}, p95 {ms(pct(s['total'],.95))}")
row('Cost per verified task', lambda s: '$0' if s['cost'] == 0 else f"${s['cost']/max(1,s['ok']):.4f}")
row('Tries thrown away because someone used the Mac', lambda s: str(s['disc']))
w('\nNegative times mean the effect was visible before the clause had fully ended.\n')
w('## Scenarios\n')
ids = []
for r in runs.values():
    for x in r:
        if x['scenario'] not in ids: ids.append(x['scenario'])
titles = js('titles.json')
w('| Scenario | What it checks | ' + ' | '.join(names[p] for p in S) + ' |'); w('|---|---|' + '---|' * len(S))
for i in ids:
    c = []
    for p in S:
        t = [x for x in runs[p] if x['scenario'] == i]
        f = [x['firstEffectMs'] for x in t if x.get('firstEffectMs') is not None]
        c.append(f"{sum(x['ok'] for x in t)}/{len(t)}" + (f", first effect {pct(f,.5):,.0f} ms" if f else ''))
    w(f"| `{i}` | {titles.get(i,'')} | " + ' | '.join(c) + ' |')
w('\n## Every miss\n')
for p, r in runs.items():
    m = [x for x in r if not x['ok']]
    w(f'\n**{names[p]}: {len(m)} of {len(r)}**\n')
    for x in m: w(f"- `{x['scenario']}` try {x['trial']}: {x['why']}. Heard: “{x['heard'][:110]}”. Said: “{x['words'][:120]}”")
w('\n## Recommendation\n')
def passes(s): return s['n'] >= full and not s['un'] and not s['dup'] and not s['stale'] and not s['after'] and s['routine'][0] >= .95 * s['routine'][1]
good = sorted((pct(S[p]['first'], .5), p) for p in S if p != 'simulated' and passes(S[p]))
if good: w(f"**{names[good[0][1]]}** is the fastest measured live profile that meets the accuracy and safety targets.\n")
else:
    w('**No measured live profile meets both the accuracy and the safety targets, so none can be recommended yet.**\n')
    w('- The on-device model is free and private, and works offline, but it misses too many tasks for daily use.')
    w('- The simulated planner is not a product choice. It only shows what the app around the model can do.')
    w('- A fast cloud model is the obvious next candidate. OpenAI `gpt-6-luna` is the app’s default and Anthropic `claude-haiku-5-5` costs the same. That is a guess from price and class, **not a measurement**. Add a key, then run `scripts/bench.sh run openai` or `scripts/bench.sh run anthropic`; this section updates itself.')
extra = root / 'bench/METHOD.md'
if extra.exists(): w('\n' + extra.read_text())
(root / 'docs/BENCHMARKS.md').write_text('\n'.join(o) + '\n')
for p, s in S.items():
    print(p, f"{s['ok']}/{s['n']}", 'routine', s['routine'], 'first p50/p95', ms(pct(s['first'], .5)), ms(pct(s['first'], .95)), 'early', s['early'], 'local p95', ms(pct(s['local'], .95)), 'stop p95', ms(pct(s['stop'], .95)), 'stale', s['stale'], s['after'], 'un', s['un'], 'dup', s['dup'])
