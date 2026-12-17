# Convert the MIT-licensed RUAccent word lists into a read-only SQLite index.
import gzip, json, sqlite3, sys, re
from pathlib import Path
root, out = Path(sys.argv[1]), Path(sys.argv[2])
def read(name):
    with gzip.open(root / (name + '.json.gz'), 'rt', encoding='utf-8') as f:
        return json.load(f)
accents = read('accents')
homographs = read('omographs')
yo = read('yo_words')
ambiguous = set(homographs) | set(read('yo_homographs'))
vowels = set('аеёиоуыэюя')
def entries():
    for key, raw in accents.items():
        if not isinstance(key, str) or not re.fullmatch('[а-яё]{2,24}',key) or key in ambiguous: continue
        if key != key.lower() or sum(c in vowels for c in key) < 2: continue
        if not isinstance(raw, str) or raw.count('+') != 1: continue
        normal = yo.get(key,key)
        if not isinstance(normal,str) or len(normal) != len(key): normal = key
        i = raw.index('+')
        if raw.replace('+','').replace('ё','е').lower() != key.replace('ё','е') or i >= len(normal) or normal[i] not in vowels: continue
        result = normal[:i+1] + '\u0301' + normal[i+1:]
        yield key,result
    for key, value in yo.items():
        if (key not in accents and key not in ambiguous and isinstance(key,str) and isinstance(value,str)
                and key.islower() and value.replace('ё','е') == key and value != key and 'ё' in value):
            yield key, value
if out.exists(): out.unlink()
db = sqlite3.connect(out)
db.execute('PRAGMA journal_mode=OFF')
db.execute('PRAGMA synchronous=OFF')
db.execute('CREATE TABLE accent(word TEXT PRIMARY KEY, pronunciation TEXT NOT NULL) WITHOUT ROWID')
db.executemany('INSERT OR IGNORE INTO accent VALUES (?,?)', entries())
db.commit()
n=db.execute('SELECT count(*) FROM accent').fetchone()[0]
assert n > 10000, f'Invalid dictionary: {n} words'
assert db.execute('PRAGMA integrity_check').fetchone() == ('ok',)
print('Russian pronunciation dictionary:', n, 'entries,', out.stat().st_size, 'bytes')
db.close()
