#!/usr/bin/env python3
"""Apple の公開ドキュメントの宣言から、型検査だけに使う Swift の写し（スタブ）を作る。

    stubgen.py <manifest> <cache-dir> <out-dir>

Xcode の無い機械で、iOS のコードを `swiftc -typecheck` に通すための道具。manifest に書いた型とメンバーだけを
developer.apple.com の JSON から引く。宣言が見つからないものは誤りとして終わるので、「使っている API が
ドキュメントに載っているか」の検査も兼ねる。中身は全部 fatalError で、動かすことはできない。

manifest の書き方:
    @module UIKit : Foundation CoreGraphics     モジュールの始まりと、import するもの
    UIView : UIResponder                        型（クラスなら親）。ドキュメントの場所は uikit/uiview
    PKStroke = pencilkit/pkstroke-swift.struct  場所を直に書く
      addSubview(_:)                            メンバー（Swift の名前）
      page(at:) @ pdfkit/pdfdocument/page(at:)  メンバーの場所を直に書く
      *                                         ページにあるメンバーを全部
    | public typealias X = Y                    そのまま写す行（型の中なら字下げする）
    = coretext/ctlinedraw(_:_:)                 型に入らない関数・変数・別名（場所を書く）
"""
import concurrent.futures, json, os, re, subprocess, sys

BASE = 'https://developer.apple.com/tutorials/data/documentation/'
KEEP = {'Sendable', 'Equatable', 'Hashable', 'Identifiable', 'CaseIterable', 'Error', 'Comparable', 'OptionSet', 'Decodable', 'Encodable'}
manifest, cache, out = sys.argv[1:4]
os.makedirs(cache, exist_ok=True); os.makedirs(out, exist_ok=True)
errors = []


def page(path):
    f = os.path.join(cache, re.sub(r'[^A-Za-z0-9._-]', '_', path) + '.json')
    if not os.path.exists(f):
        r = subprocess.run(['curl', '-sS', '-m', '30', '--retry', '3', '-f', '-o', f, BASE + path + '.json'], capture_output=True, text=True)
        if r.returncode:
            return None
    try:
        return json.load(open(f))
    except ValueError:
        os.remove(f)
        return None


def find(path, endings):
    """同じ名前の型とプロパティがあると、ドキュメントの場所に `-swift.enum` などが付く。"""
    for end in ['', *endings]:
        if d := page(path + end):
            return d
    return None


def text(tokens):
    return ''.join(t.get('text', '') for t in tokens or [])


def declaration(d):
    """iOS の宣言の全文。NS… 版しか無いものは選ばない。"""
    found = [text(x.get('tokens')) for s in d.get('primaryContentSections', []) if s.get('kind') == 'declarations'
             for x in s['declarations'] if not x.get('platforms') or {'iOS', 'iPadOS'} & set(x['platforms'])]
    return found[0] if found else None


def norm(url):
    return re.sub(r'-[0-9a-z]{3,6}$', '', url.rsplit('/', 1)[-1])


def members(d):
    refs = d.get('references', {})
    for s in d.get('topicSections', []):
        for i in s['identifiers']:
            r = refs.get(i, {})
            if r.get('url'):
                yield r['url'].replace('/documentation/', ''), text(r.get('fragments')), r


def foreign(s):
    return re.search(r'\bNS(Image|Color|BezierPath|View|Font|Event|ViewController|Window|Responder)\b|CVarArg|CFDictionary\b.*\bCFURL', s)


def clean(s):
    s = re.sub(r'@(preconcurrency|backDeployed\([^)]*\)|available\([^)]*\)|discardableResult|IBInspectable|NSCopying|objc(\([^)]*\))?|frozen|inlinable|Sendable(?=\s+(convenience|init|func|var)))\s*', '', s)
    s = re.sub(r'\b(weak|unowned\(unsafe\)|unowned|dynamic|nonisolated\(unsafe\))\s+(?=(open |final |class |static )*(var|let)\b)', '', s)
    s = s.replace('nonisolated(nonsending) ', '').replace('\n', ' ')
    return re.sub(r'\s+', ' ', s).strip()


def emit(decl, kind, optional_defaults):
    """1 つのメンバーの宣言を、本体付きにして返す。"""
    s = clean(decl)
    is_class, is_protocol = kind == 'class', kind == 'protocol'
    if is_protocol:
        optional = s.startswith('optional ') or ' optional ' in s
        s = s.replace('optional ', '')
        if re.search(r'\bvar\b', s) and '{' not in s:
            s += ' { get }'
        if optional:
            if re.search(r'\bvar\b', s):
                optional_defaults.append('public ' + re.sub(r'\{.*\}', '{ fatalError() }', s))
            else:
                optional_defaults.append('public ' + s + ' { fatalError() }')
        # プロトコルの要求には既定値を書けない
        return s if re.search(r'\bvar\b', s) else re.sub(r'\s=\s[^,)]+(?=[,)])', '', s)
    if m := re.match(r'(.*?)\bcase\b', s):
        return s
    if re.search(r'\b(var|let)\b', s.split('(')[0].split(':')[0]):
        settable = bool(re.search(r'\bset\b', s)) or ('{' not in s and re.search(r'\bvar\b', s))
        s = re.sub(r'\s*\{[^}]*\}\s*$', '', s)
        s = re.sub(r'\s=\s.*$', '', s)
        s = re.sub(r'\blet\b', 'var', s)
        s += ' { get { fatalError() } set { } }' if settable else ' { fatalError() }'
    elif s.startswith('subscript') or ' subscript' in s.split('(')[0]:
        s = re.sub(r'\s*\{[^}]*\}\s*$', '', s) + ' { fatalError() }'
    else:
        s += ' { fatalError() }'
    if is_class and re.search(r'\binit\?\(coder', s):
        s = 'required ' + s.replace('convenience ', '').replace('required ', '')
    # Objective-C から来るメソッドは、結果を捨てても警告にならない
    if is_class and re.search(r'\bfunc\b.*->', s):
        s = re.sub(r'^(@MainActor )?', lambda m: (m.group(1) or '') + 'DISCARD ', s, count=1)
    access = 'open' if is_class and not re.search(r'\b(init|static|final|convenience)\b', s.split('(')[0]) else 'public'
    main = s.startswith('@MainActor ')
    s = s[len('@MainActor '):] if main else s
    free = s.startswith('DISCARD ')
    return ('@discardableResult ' if free else '') + ('@MainActor ' if main else '') + access + ' ' + (s[len('DISCARD '):] if free else s)


def build_global(path, module):
    p = page(path)
    decl = p and declaration(p)
    if not decl:
        errors.append(f'{module}: 宣言が無い: {path}')
        return ''
    plat = {x['name'] for x in p['metadata'].get('platforms', [])}
    if plat and not ({'iOS', 'iPadOS'} & plat):
        errors.append(f'{module}: iOS に無い: {path}')
    s = clean(decl)
    if s.startswith('typealias'):
        return 'public ' + s
    s = re.sub(r'\s*\{[^}]*\}\s*$', '', s)
    if re.match(r'(@MainActor )?(let|var) ', s):
        s = re.sub(r'\blet\b', 'var', s)
    m = re.match(r'(@MainActor )?(.*)$', s)
    return f"{m.group(1) or ''}public {m.group(2)} {{ fatalError() }}"


def build(t):
    name, parent, path, wanted, raws, module = t['name'], t['parent'], t['path'], t['members'], t['raw'], t['module']
    d = find(path, ['-swift.enum', '-swift.struct', '-swift.class'])
    if d is None:
        errors.append(f'{module}.{name}: ページが無い ({path})')
        return None
    head = clean(declaration(d) or '')
    m = re.search(r'\b(class|struct|enum|protocol|actor|typealias)\b', head)
    if not m:
        errors.append(f'{module}.{name}: 型ではない: {head}')
        return None
    kind = m.group(1)
    if kind == 'typealias':
        return 'public ' + head
    conforms = []
    for s in d.get('relationshipsSections', []):
        if kind == 'class' and s.get('title') == 'Inherits From' and not parent:
            above = [d['references'].get(i, {}).get('title', '') for i in s['identifiers']]
            parent = above[0] if above and above[0] in known else 'NSObject'
        if s.get('title') == 'Conforms To':
            conforms = [d['references'].get(i, {}).get('title', '') for i in s['identifiers']]
    conforms = [c for c in conforms if c in KEEP]
    if 'OptionSet' in conforms or head.rstrip().endswith('OptionSet'):
        conforms = ['OptionSet'] + [c for c in conforms if c == 'Sendable']
        raws = ['public let rawValue: UInt', 'public init(rawValue: UInt) { self.rawValue = rawValue }'] + raws
    if 'Comparable' in conforms and kind in ('struct', 'enum') and 'OptionSet' not in conforms:
        raws = ['public static func < (a: Self, b: Self) -> Bool { fatalError() }'] + raws
    if 'Hashable' in conforms and 'Equatable' in conforms:
        conforms.remove('Equatable')
    if kind == 'class':
        # メインのアクターのクラスと、親のあるクラスの Sendable は、親や隔離から決まる。
        conforms = [c for c in conforms if c == 'Sendable' and '@MainActor' not in head and parent in (None, 'NSObject')]
        if 'Sendable' in conforms:
            conforms = ['@unchecked Sendable']
    body, seen, defaults = [], set(), []
    listing = [(u, f, r) for u, f, r in members(d)]
    picks = []
    for w in wanted:
        if w == '*':
            picks += [u for u, f, r in listing if not r.get('deprecated') and f and not foreign(f)
                      and not re.match(r'(@\w+ )*(class|struct|enum|protocol|typealias|actor)\s+[A-Z]', f)]
            continue
        if ' @ ' in w:
            picks.append(w.split(' @ ')[1])
            continue
        key = w.lower().replace(' ', '')
        same = [u for u, f, r in listing if norm(u).lower() == key and not foreign(f)]
        picks += same or [path + '/' + key]
    # 名指しでないケースは、iOS に無いもの（tvOS だけ、など）を黙って飛ばす。
    extra = set()
    if kind == 'enum':
        extra = {u for u, f, r in listing if re.match(r'(indirect )?case ', f)} - set(picks)
        picks += [u for u, f, r in listing if re.match(r'(indirect )?case ', f) and not r.get('deprecated')]
    for u in dict.fromkeys(picks):
        p = find(u, ['-swift.property', '-swift.type.property'])
        decl = p and declaration(p)
        if not decl:
            if u not in extra:
                errors.append(f'{module}.{name}: メンバーが無い: {u}')
            continue
        if foreign(decl):
            continue
        plat = {x['name']: x for x in p['metadata'].get('platforms', [])}
        if plat and not ({'iOS', 'iPadOS'} & set(plat)):
            errors.append(f'{module}.{name}: iOS に無い: {u}')
        line = emit(decl, kind, defaults)
        if kind == 'actor':
            line = line.replace('convenience ', '')
        if line not in seen:
            seen.add(line)
            body.append(line)
    raw_enum = ''
    if kind == 'enum' and not any('(' in b for b in body if b.startswith('case')) and 'Error' not in conforms:
        raw_enum = 'Int'
    if kind == 'struct' and 'OptionSet' not in conforms and not any('init' in b for b in body + raws):
        raws = ['public init() { fatalError() }'] + raws
    inherit = [x for x in [parent, raw_enum] if x] + [c for c in conforms if c != 'CaseIterable']
    main = '@MainActor ' if '@MainActor' in head else ''
    access = 'open' if kind == 'class' and 'final' not in head else 'public'
    generic = re.search(re.escape(name.split('.')[-1]) + r'(<[^>]*>)', head)
    if kind == 'protocol':
        m = re.search(r':\s*(.*)$', head)
        inherit = [x.strip() for x in m.group(1).split(',')] if m else []
    title = f"{main}{access} {'final ' if 'final' in head and kind in ('class', 'actor') else ''}{kind} {name.split('.')[-1]}{generic.group(1) if generic else ''}"
    lines = [title + (': ' + ', '.join(inherit) if inherit else '') + ' {'] + ['    ' + x for x in raws + body] + ['}']
    if kind == 'class' and not parent and not any('init(' in b for b in body + raws):
        lines.insert(1, '    public init() { fatalError() }')
    if '.' in name:
        lines = [f"extension {name.rsplit('.', 1)[0]} {{"] + lines + ['}']
    if defaults:
        lines += [f'{main}extension {name} {{'] + ['    ' + x for x in defaults] + ['}']
    t['parent'], t['lines'] = parent, lines
    return lines


def signature(line):
    s = re.sub(r'@discardableResult |\b(open|public|override|final|required|convenience)\s+', '', line.strip())
    return re.sub(r'\s*\{.*$', '', s)


def finish(t):
    """親にもある宣言を落とし、受け継げない init を足す。"""
    lines = t.get('lines')
    if not lines:
        return ''
    above, up = set(), t.get('parent')
    chain = []
    while up and up.split('<')[0] in known:
        p = known[up.split('<')[0]]
        chain.append(p['name'])
        above |= {signature(x) for x in p.get('lines') or []}
        up = p.get('parent')
    if up == 'NSObject':
        lines = [re.sub(r'public (init\(\)|convenience init\(\))', r'public override \1', x) if signature(x) == 'init()' else x for x in lines]
    if chain:
        lines = [x for n, x in enumerate(lines) if n == 0 or x.strip() in ('}', '') or 'extension' in x or signature(x) not in above]
        own = [x for x in lines if re.search(r'\binit[?(]', x) and 'convenience' not in x]
        if own and 'UIView' in chain:
            extra = [x for x, key in [('    public override init(frame: CGRect) { fatalError() }', 'init(frame:'), ('    public required init?(coder: NSCoder) { fatalError() }', 'init?(coder:')]
                     if not any(key in y for y in lines)]
            head = next(n for n, x in enumerate(lines) if re.search(r'\bclass\b', x))
            lines = lines[:head + 1] + extra + lines[head + 1:]
    return '\n'.join(lines)


modules, cur, typ = [], None, None
for line in open(manifest, encoding='utf-8'):
    line = line.rstrip()
    if not line.strip() or line.lstrip().startswith('#'):
        continue
    if line.startswith('@module'):
        m = re.match(r'@module (\w+)\s*(?::\s*(.*))?$', line)
        cur = {'name': m.group(1), 'imports': (m.group(2) or '').split(), 'items': []}
        modules.append(cur); typ = None
    elif line.startswith('|'):
        cur['items'].append(line[1:].strip())
    elif line.startswith('='):
        cur['items'].append(('global', line[1:].strip()))
    elif not line[0].isspace():
        m = re.match(r'([\w.]+)\s*(?::\s*([\w.<>]+))?\s*(?:=\s*(\S+))?$', line)
        name = m.group(1)
        typ = {'name': name, 'parent': m.group(2), 'module': cur['name'], 'members': [], 'raw': [],
               'path': m.group(3) or (cur['name'] + '/' + name.replace('.', '/')).lower()}
        cur['items'].append(typ)
    elif line.strip().startswith('|'):
        typ['raw'].append(line.strip()[1:].strip())
    else:
        typ['members'].append(line.strip())

types = [t for m in modules for t in m['items'] if isinstance(t, dict)]
known = {t['name']: t for t in types}
with concurrent.futures.ThreadPoolExecutor(16) as pool:
    list(pool.map(page, [x[1] for m in modules for x in m['items'] if isinstance(x, tuple)]))
    done = dict(zip(map(id, types), pool.map(build, types)))
for m in modules:
    parts = ['// 自動生成（stubgen.py）。型検査専用。', *(f'@_exported import {i}' for i in m['imports'])]
    parts += [x if isinstance(x, str) else build_global(x[1], m['name']) if isinstance(x, tuple) else (done[id(x)] if isinstance(done[id(x)], str) else finish(x)) for x in m['items']]
    open(os.path.join(out, m['name'] + '.swift'), 'w', encoding='utf-8').write('\n'.join(parts) + '\n')
print(f'{len(modules)} モジュール、{len(types)} 型')
for e in sorted(set(errors)):
    print('誤り:', e)
sys.exit(1 if errors else 0)
