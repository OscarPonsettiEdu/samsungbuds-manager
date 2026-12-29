"""Every text the app can show exists in every language, with the same values in it.

The compiler lists the texts (see test.sh), so one added to the code can't be missed.
"""
import glob, json, re, sys

ROW = re.compile(r'^"((?:[^"\\]|\\.)*)"\s*=\s*"((?:[^"\\]|\\.)*)";$', re.M)
VALUE = re.compile(r'%(?:\d+\$)?(?:lld|@)')
# Letters, numbers and names that read the same everywhere.
SAME = {'', '%lld', 'A', 'B', 'L', 'R', '—', 'MyBuds', '%lld%%', '%lld dB', '+%lld', '%lld°', '63 Hz – 16 kHz'}

used = set()
for name in glob.glob(sys.argv[1] + '/*.stringsdata'):
    for rows in json.load(open(name))['tables'].values():
        used |= {row['key'] for row in rows}
assert len(used) > 300, 'the compiler listed too few texts'
used -= SAME

problems, languages = [], sorted(glob.glob('Sources/Resources/*.lproj'))
for folder in languages:
    text = open(folder + '/Localizable.strings', encoding='utf-8').read()
    rows = [(k.replace('\\"', '"'), v.replace('\\"', '"')) for k, v in ROW.findall(text)]
    table = dict(rows)
    if len(table) != len(rows): problems.append(f'{folder}: the same text twice')
    if len(rows) != sum(line.startswith('"') for line in text.splitlines()): problems.append(f'{folder}: a line is malformed')
    problems += [f'{folder}: missing {k!r}' for k in sorted(used - table.keys())]
    problems += [f'{folder}: unused {k!r}' for k in sorted(table.keys() - used)]
    for key, value in rows:
        if not value.strip(): problems.append(f'{folder}: empty {key!r}')
        if VALUE.findall(key) != VALUE.findall(value): problems.append(f'{folder}: other values in {key!r}')
        if key.count('**') != value.count('**'): problems.append(f'{folder}: other emphasis in {key!r}')
print('\n'.join(problems[:40]))
if problems: sys.exit(f'FAIL · {len(problems)} translation problems')
print(f'PASS · {len(used)} texts in {len(languages)} languages')
