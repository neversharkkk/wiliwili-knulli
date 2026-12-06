#!/usr/bin/env python3
"""
校验 aarch64 端口包的动态链接闭合性。

不依赖 objdump / qemu：直接解析 ELF64 的 PT_DYNAMIC 段取 DT_NEEDED，
再与 lib/ 目录内容 + 设备系统库白名单比对。

用法:
    verify-package.py <package_dir> [--prune]
    --prune  删掉未被任何文件引用的孤儿库

退出码: 0 全闭合 / 1 存在未解析依赖
"""
import struct, sys, os, re, collections

# 设备（Knulli）自己提供的，我们不打包
SYS_OK = {
    'ld-linux-aarch64.so.1', 'libc.so.6', 'libm.so.6', 'libdl.so.2',
    'libpthread.so.0', 'librt.so.1', 'libresolv.so.2', 'libutil.so.1',
    'linux-vdso.so.1', 'libgcc_s.so.1', 'libstdc++.so.6',
    'libEGL.so.1', 'libGLESv2.so.2', 'libGL.so.1', 'libgbm.so.1',
    'libdrm.so.2', 'libwayland-client.so.0', 'libwayland-server.so.0',
    'libwayland-cursor.so.0', 'libwayland-egl.so.1',
}


def elf_meta(path):
    """返回 (needed, rpath, runpath)；非 ELF64 返回 None"""
    with open(path, 'rb') as f:
        data = f.read()
    if data[:4] != b'\x7fELF' or data[4] != 2:
        return None
    e_shoff, = struct.unpack_from('<Q', data, 0x28)
    e_shentsize, e_shnum, e_shstrndx = struct.unpack_from('<HHH', data, 0x3A)
    secs = []
    for i in range(e_shnum):
        off = e_shoff + i * e_shentsize
        _, typ, _, _, offset, size, link, _, _, _ = struct.unpack_from('<IIQQQQIIQQ', data, off)
        secs.append(dict(typ=typ, offset=offset, size=size, link=link))
    dynamic = next((s for s in secs if s['typ'] == 6), None)
    if not dynamic:
        return ([], '', '')
    ds = secs[dynamic['link']]
    dynstr = data[ds['offset']:ds['offset'] + ds['size']]

    def dstr(o):
        e = dynstr.find(b'\0', o)
        return dynstr[o:e].decode('latin1')

    needed, rpath, runpath = [], '', ''
    for i in range(dynamic['size'] // 16):
        tag, val = struct.unpack_from('<qQ', data, dynamic['offset'] + i * 16)
        if tag == 0:
            break
        if tag == 1:
            needed.append(dstr(val))
        elif tag == 15:
            rpath = dstr(val)
        elif tag == 29:
            runpath = dstr(val)
    return (needed, rpath, runpath)


def max_glibc(path):
    with open(path, 'rb') as f:
        vers = re.findall(rb'GLIBC_2\.(\d+)', f.read())
    return max((int(v) for v in vers), default=None)


def main():
    pkg = sys.argv[1]
    prune = '--prune' in sys.argv
    libdir = os.path.join(pkg, 'lib')
    binary = os.path.join(pkg, 'wiliwili')

    have = set(os.listdir(libdir))
    problems, owners = [], collections.defaultdict(list)
    files = [binary] + [os.path.join(libdir, n) for n in sorted(have)]
    worst = (0, '')

    for p in files:
        base = os.path.basename(p)
        try:
            meta = elf_meta(p)
        except Exception as e:
            problems.append(f'解析失败 {base}: {e}')
            continue
        if meta is None:
            continue
        needed, _, _ = meta
        for n in needed:
            if n in have or n in SYS_OK:
                owners[n].append(base)
            else:
                problems.append(f'{base} 需要 {n}，但 lib/ 内不存在且不在设备库白名单')
        g = max_glibc(p)
        if g is not None and g > worst[0]:
            worst = (g, base)

    orphans = sorted(have - set(owners))
    print(f'检查文件数      : {len(files)}')
    print(f'最高 GLIBC 需求 : 2.{worst[0]}  (来自 {worst[1]})')
    print(f'孤儿库          : {orphans or "无"}')

    if prune and orphans:
        for o in orphans:
            op = os.path.join(libdir, o)
            if os.path.isfile(op):
                os.remove(op)
                print(f'  已删除孤儿: {o}')
        have -= set(orphans)

    meta = elf_meta(binary)
    if meta:
        print(f'二进制 NEEDED   : {meta[0]}')
        print(f'RUNPATH         : {meta[2] or "(空)"}')
        if '$ORIGIN/lib' not in meta[2]:
            problems.append('RUNPATH 未设置为 $ORIGIN/lib，运行时找不到 lib/ 内的依赖')

    if not os.path.isdir(os.path.join(pkg, 'resources')):
        problems.append('resources/ 目录缺失（字体与图标，缺了界面全白）')
    if not os.access(os.path.join(pkg, 'wiliwili.sh'), os.X_OK):
        problems.append('wiliwili.sh 不可执行')

    print()
    if problems:
        print(f'[FAIL] {len(problems)} 个问题:')
        for p in problems[:40]:
            print('   -', p)
        return 1
    print('[OK] 依赖完全闭合：所有 DT_NEEDED 均可在 lib/ 或设备系统库中解析')
    return 0


if __name__ == '__main__':
    sys.exit(main())
