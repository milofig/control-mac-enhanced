"""Scale Control's stock raise and hang limits using two zero-initialized deltas."""
import argparse
from pathlib import Path
import struct


def branch(src, dst):
    return 0x14000000 | (((dst-src)//4) & 0x03ffffff)


def page(reg, src, dst):
    pages = (dst >> 12) - (src >> 12)
    return 0x90000000 | ((pages & 3) << 29) | (((pages >> 2) & 0x7ffff) << 5) | reg


def stage(source, output):
    image = bytearray(source.read_bytes())
    # These are unused tails of the pinned image's RX and RW segments.
    # Zero in either reserved float means the stock 1x factor, even before UI startup.
    code, data = 0xdbf000, 0xeb05b0
    commands = struct.unpack_from('<I', image, 16)[0]
    pos = 32
    tails = {}
    for _ in range(commands):
        cmd, size = struct.unpack_from('<II', image, pos)
        if cmd == 25:
            name = bytes(image[pos+8:pos+24]).rstrip(b'\0')
            vm, span = struct.unpack_from('<QQ', image, pos+24)
            nsects, = struct.unpack_from('<I', image, pos+64)
            if nsects:
                sections = [struct.unpack_from('<QQ',image,pos+104+80*i) for i in range(nsects)]
                tails[name] = (max(a+b for a,b in sections)-0x100000000, vm+span-0x100000000)
        pos += size
    for name, start, length in [(b'__TEXT',code,120),(b'__DATA',data,32)]:
        lo, hi = tails[name]
        if not lo <= start <= hi-length: raise ValueError('Unexpected segment layout')
    if any(image[code:code+120]): raise ValueError('Flight scale code area occupied')
    # Replace each FCMP with a branch that applies threshold += threshold * delta,
    # then performs the same comparison. x9 and s2 are dead at both sites.
    for i, (site, expected) in enumerate([(0xbbd78,'617642bd0020211eaa000054'),
                                           (0xbbdfc,'2108221e0020211ee9b79f1a')]):
        if image[site-4:site+8] != bytes.fromhex(expected): raise ValueError('Unexpected Levitate state check')
        stub, slot = code+24*i, data+4*i
        instructions = [page(9,stub,slot), 0xbd400000 | (((slot&4095)//4)<<10) | (9<<5) | 2,
                        0x1f020421, 0x1e212000, branch(stub+16,site+4)]
        struct.pack_into('<5I',image,stub,*instructions)
        struct.pack_into('<I',image,site,branch(site,stub))
    # PlayerStatus chooses an optional scripted player mode over its underlying
    # movement/combat mode. Only ignore a requested holster (2). The subsequent
    # forced-holster flag and all player input locks are evaluated normally.
    site, stub = 0x89ca50, code+48
    if image[site-4:site+8] != bytes.fromhex('3f0500310801891a69ce4b39'):
        raise ValueError('Unexpected player-mode selector')
    words = [page(10,stub,data), 0xb905c148,0xb905c549,0xb945b94a,
             0x340000ea,0x7100091f,0x54000041,0x52800028,0x7100093f,
             0x54000060,0x3100053f,0x1a890108,branch(stub+48,site+4)]
    struct.pack_into('<13I',image,stub,*words)
    struct.pack_into('<I',image,site,branch(site,stub))
    # Record the effective mode after the engine's final forced-holster check.
    site, stub = 0x89ca64, code+100
    if image[site:site+4] != bytes.fromhex('699e42b9'): raise ValueError('Unexpected mode publication')
    struct.pack_into('<5I',image,stub,page(10,stub,data),0xb905c948,0xb905cd49,
                     0xb9429e69,branch(stub+16,site+4))
    struct.pack_into('<I',image,site,branch(site,stub))
    with output.open('xb') as f: f.write(image)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path)
    parser.add_argument('output', type=Path)
    args = parser.parse_args()
    stage(args.source,args.output)
