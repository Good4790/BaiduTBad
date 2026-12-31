#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
从 TBClient 的 __TEXT,__cstring 描述符表重建 .tbclient protobuf 消息 → 字段名。

原理：GPB legacy 生成的描述符表在字符串表里按「字段名 / 类型引用(.tbclient.X.Y) / 子消息声明名」的
顺序排布。用最近一次出现的限定类型名确定作用域，把随后的 snake_case 字段归到该消息上。
字段号（field number）存在代码里，静态表里拿不到 —— 需要在运行时从 GPBDescriptor 反查。
"""
import re, collections, sys

lines = open('/tmp/tb_strings.txt', encoding='utf-8', errors='ignore').read().split('\n')
MSG  = re.compile(r'^[A-Z][A-Za-z0-9_]{1,40}$')
FLD  = re.compile(r'^[a-z][a-z0-9_]{1,40}$')
REF  = re.compile(r'^\.?tbclient\.([A-Za-z0-9_.]+)')

out = collections.OrderedDict()
scope = None          # 最近一次限定的父消息，如 FrsPage
pending_ref = None    # 最近一次出现的完整限定名，如 FrsPage.AdkillerAd
cur = None

def bucket(key):
    return out.setdefault(key, [])

for raw in lines:
    s = raw.strip()
    if not s: continue
    m = REF.match(s)
    if m:
        full = m.group(1).rstrip('.')
        parts = full.split('.')
        pending_ref = full
        if len(parts) >= 2:
            scope = parts[0]
        continue
    if MSG.match(s) and not FLD.match(s):
        # 子消息声明：若与紧邻的类型引用同名，则用完整限定名
        if pending_ref and pending_ref.split('.')[-1] == s:
            cur = pending_ref if '.' in pending_ref else s
        elif scope:
            cur = f'{scope}.{s}' if not s.startswith(scope) else s
        else:
            cur = s
        bucket(cur)
        continue
    if FLD.match(s) and cur:
        b = bucket(cur)
        if s not in b: b.append(s)

with open(sys.argv[1], 'w') as f:
    f.write('# .tbclient protobuf 消息 → 字段名（从 __cstring 描述符表重建；无字段号）\n')
    f.write('# 名字形如 Parent.Child 的是嵌套消息；只有单段名的是顶层消息\n\n')
    n = 0
    for k, v in out.items():
        if not v: continue
        n += 1
        f.write(f'## {k}  ({len(v)})\n  ' + ', '.join(v) + '\n\n')
print('有字段的消息:', n, '/ 全部消息节点:', len(out))
