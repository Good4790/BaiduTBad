#!/usr/bin/env python3
"""从 Mach-O 的 __TEXT,__ustring 段抽取 UTF-16LE 字符串（贴吧中文界面文案都在这里）"""
import struct, sys, collections, re, json

path = sys.argv[1]; out = sys.argv[2]
data = open(path,'rb').read()
magic, cputype, cpusubtype, filetype, ncmds, sizeofcmds = struct.unpack_from('<IiiIII', data, 0)
off = 32
target = None
for _ in range(ncmds):
    cmd, cmdsize = struct.unpack_from('<II', data, off)
    if cmd == 0x19:  # LC_SEGMENT_64
        segname = data[off+8:off+24].rstrip(b'\x00').decode()
        nsects = struct.unpack_from('<I', data, off+64)[0]
        so = off + 72
        for _ in range(nsects):
            sect = data[so:so+16].rstrip(b'\x00').decode()
            seg  = data[so+16:so+32].rstrip(b'\x00').decode()
            size = struct.unpack_from('<Q', data, so+40)[0]
            fo   = struct.unpack_from('<I', data, so+48)[0]
            if sect == '__ustring':
                target = (fo, size)
            so += 80
    off += cmdsize

assert target, '__ustring not found'
fo, size = target
blob = data[fo:fo+size]
print(f'__ustring: offset={fo} size={size}')

cnt = collections.Counter()
i = 0
while i + 1 < len(blob):
    # 收集连续的非零 UTF-16 单元
    j = i
    while j + 1 < len(blob) and blob[j:j+2] != b'\x00\x00':
        j += 2
    if j > i:
        try:
            s = blob[i:j].decode('utf-16-le')
        except Exception:
            s = None
        if s and any('\u4e00' <= c <= '\u9fff' for c in s):
            cnt[s] += 1
    i = j + 2

with open(out,'w') as f:
    f.write(f'# __TEXT,__ustring 共 {len(cnt)} 条唯一中文串\n')
    for s,c in cnt.most_common():
        f.write(f'{c}\t{s}\n')
print('unique:', len(cnt))
