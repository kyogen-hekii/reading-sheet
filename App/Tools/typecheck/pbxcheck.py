#!/usr/bin/env python3
"""project.pbxproj を読んで、つながりを確かめる（Xcode の無い機械での検査）。

    pbxcheck.py <….xcodeproj>

構文、参照先の ID があるか、使われていない部品が無いか、フォルダ・設定ファイル・パッケージが実際にあるかを見る。
通っても、Xcode で開けることの証明にはならない。
"""
import os, re, sys

proj = sys.argv[1]; base = os.path.dirname(os.path.abspath(proj))
src = open(os.path.join(proj, 'project.pbxproj'), encoding='utf-8').read()
tokens = re.findall(r'"(?:[^"\\]|\\.)*"|[{}()=;,]|[^\s{}()=;,"]+', re.sub(r'/\*.*?\*/', ' ', re.sub(r'\A//.*', '', src), flags=re.S))
at = 0


def take(want=None):
    global at
    t = tokens[at]; at += 1
    if want and t != want:
        sys.exit(f'構文の誤り: {want} のはずが {t}（{at} 個目）')
    return t


def value():
    t = take()
    if t == '{':
        d = {}
        while tokens[at] != '}':
            k = take().strip('"'); take('='); v = value(); take(';')
            if k in d:
                sys.exit(f'同じキーが 2 つある: {k}')
            d[k] = v
        take('}'); return d
    if t == '(':
        a = []
        while tokens[at] != ')':
            a.append(value())
            if tokens[at] != ')':
                take(',')
        take(')'); return a
    return t.strip('"')


root = value()
if at != len(tokens):
    sys.exit('終わりの後に余りがある')
objects, errors, used = root['objects'], [], {root['rootObject']}
ID = re.compile(r'^[0-9A-F]{24}$')


def walk(x, owner):
    for v in (x.values() if isinstance(x, dict) else x if isinstance(x, list) else [x]):
        if isinstance(v, (dict, list)):
            walk(v, owner)
        elif ID.match(v):
            used.add(v)
            if v not in objects:
                errors.append(f'{owner}: 参照先が無い: {v}')


for i, o in objects.items():
    walk(o, f'{o["isa"]} {i}')
errors += [f'使われていない: {o["isa"]} {i}' for i, o in objects.items() if i not in used]


def files(group, path):
    here = os.path.join(path, group.get('path', ''))
    if group['isa'] == 'PBXFileSystemSynchronizedRootGroup' and not os.path.isdir(here):
        errors.append(f'フォルダが無い: {here}')
    if group['isa'] == 'PBXFileReference' and group['sourceTree'] == '<group>' and not os.path.exists(here):
        errors.append(f'ファイルが無い: {here}')
    for c in group.get('children', []):
        files(objects[c], here)


project = objects[root['rootObject']]
files(objects[project['mainGroup']], base)
for o in objects.values():
    if o['isa'] == 'XCLocalSwiftPackageReference' and not os.path.exists(os.path.join(base, o['relativePath'], 'Package.swift')):
        errors.append(f'パッケージが無い: {o["relativePath"]}')
    if o['isa'] == 'XCBuildConfiguration' and (p := o['buildSettings'].get('INFOPLIST_FILE')) and not os.path.exists(os.path.join(base, p)):
        errors.append(f'Info.plist が無い: {p}')
print('\n'.join(errors) if errors else f'{os.path.basename(proj)}: 通った（部品 {len(objects)}、ターゲット {len(project["targets"])}）')
sys.exit(1 if errors else 0)
