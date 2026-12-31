#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""贴吧 App 结构化分析：类清单 / 页面(VC)分组 / 接口清单 / 源码路径树 / 中文串 / 广告类"""
import json, re, collections, os, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
APP  = os.path.join(ROOT, 'ipa/Payload/TBClient.app')
MAIN = os.path.join(APP, 'TBClient')
D    = os.path.join(ROOT, 'dump')

dump = json.load(open(os.path.join(D, 'TBClient_objc.json')))
cl   = dump['classes']

# 1) 类清单 tsv
with open(os.path.join(D,'classes.tsv'),'w') as f:
    f.write('class\tmethods\tswift\n')
    for n,v in sorted(cl.items()):
        f.write(f"{n}\t{len(v['methods'])}\t{'1' if v.get('swiftName') else '0'}\n")

# 2) 控制器分组
def prefix(n):
    m = re.match(r'([A-Z]{2,5})', n)
    return m.group(1) if m else '?'
vcs = [n for n in cl if n.endswith(('ViewController','Controller'))]
g = collections.Counter(prefix(n) for n in vcs)
with open(os.path.join(D,'viewcontrollers.txt'),'w') as f:
    f.write('# 控制器按前缀分组（前缀:数量）\n')
    for p,c in g.most_common(): f.write(f'{p}\t{c}\n')
    f.write('\n# 全部控制器\n')
    for n in sorted(vcs): f.write(n+'\n')

# 3) 接口清单（ASCII 串）
raw = open('/tmp/tb_strings.txt','rb').read().decode('utf-8','ignore')
eps = collections.Counter()
for pat in (r'/c/[A-Za-z0-9_]+(?:/[A-Za-z0-9_]+)+',
            r'/mo/q/[A-Za-z0-9_/]+',
            r'/f\?kw=[A-Za-z0-9_%]+',
            r'https?://[a-z0-9.]*tieba\.baidu\.com/[A-Za-z0-9_/]*'):
    for m in re.finditer(pat, raw): eps[m.group(0)] += 1
with open(os.path.join(D,'endpoints.txt'),'w') as f:
    for e,c in sorted(eps.items()): f.write(f'{e}\t{c}\n')

# 4) 源码路径树
paths = set(re.findall(r'/Users/[^\s\x00]+?\.(?:m|mm|swift|h|cpp|c)\b', raw))
norm = set()
for p in paths:
    i = p.find('/native/iosapp/')
    if i >= 0: norm.add(p[i+len('/native/iosapp/'):])
    else:
        m = re.match(r'/Users/[^/]+/(.*)', p)
        norm.add('~/'+ (m.group(1) if m else p))
with open(os.path.join(D,'source_paths.txt'),'w') as f:
    for p in sorted(norm): f.write(p+'\n')
tree = collections.Counter()
for p in norm:
    parts = p.split('/')
    tree['/'.join(parts[:4]) if p.startswith('TBClient') else parts[0]+'/'+(parts[1] if len(parts)>1 else '')] += 1
with open(os.path.join(D,'source_modules.txt'),'w') as f:
    for k,c in tree.most_common(): f.write(f'{c}\t{k}\n')

# 5) 中文串（UTF-16LE）——strings 抓不到
data = open(MAIN,'rb').read()
cnt = collections.Counter()
i, n = 0, len(data)
CJK = lambda ch: '\u4e00' <= ch <= '\u9fff' or ch in '，。！？：、（）·—…“”'
buf = []
while i + 1 < n:
    try: ch = data[i:i+2].decode('utf-16-le')
    except Exception: ch = '\x00'
    if CJK(ch):
        buf.append(ch); i += 2
    else:
        if 1 < len(buf) <= 30:
            s = ''.join(buf)
            if sum(1 for c in s if '\u4e00' <= c <= '\u9fff') >= 2: cnt[s] += 1
        buf = []; i += 2
with open(os.path.join(D,'strings_cn.txt'),'w') as f:
    for s,c in cnt.most_common(): f.write(f'{c}\t{s}\n')

# 6) 广告相关类
ad = [n for n in cl if re.search(r'(Ad[A-Z]|[A-Z]Ad$|Advert|GDT|Crius|Mobads|BUAd|KSAd|Promotion|Commercial)', n)]
with open(os.path.join(D,'ad_classes.txt'),'w') as f:
    for n in sorted(ad): f.write(n+'\n')

print('classes', len(cl), '| vcs', len(vcs), '| endpoints', len(eps), '| source paths', len(norm),
      '| cn strings', len(cnt), '| ad classes', len(ad))
