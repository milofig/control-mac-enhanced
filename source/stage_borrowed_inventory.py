"""Exclude only registered temporary runtime instances from Control's save enumeration."""
from pathlib import Path
import argparse
import struct
from stage_levitate import branch, page


def stage(source, destination):
    image = bytearray(source.read_bytes())
    # The last patch reserves the start of this pinned image's segment tails.
    # Sixteen 64-bit slots cover abilities and individual weapon forms.
    site, stub, slots = 0x4f9f20, 0xdbf080, 0xeb05d0
    expected = bytes.fromhex('880240f9750100341c0080d2')
    if image[site:site+12] != expected or any(image[stub:stub+280]):
        raise ValueError('Unexpected inventory enumeration code')
    ends = {}
    pos = 32
    for _ in range(struct.unpack_from('<I',image,16)[0]):
        cmd, size = struct.unpack_from('<II',image,pos)
        if cmd == 25:
            name = bytes(image[pos+8:pos+24]).rstrip(b'\0')
            addr, length = struct.unpack_from('<QQ',image,pos+24)
            n, = struct.unpack_from('<I',image,pos+64)
            if n:
                sections = (struct.unpack_from('<QQ',image,pos+104+80*i) for i in range(n))
                ends[name] = (max(a+b for a,b in sections)-0x100000000,addr+length-0x100000000)
        pos += size
    for name, start, length in [(b'__TEXT',stub,280),(b'__DATA',slots,144)]:
        lo, hi = ends[name]
        if not lo <= start <= hi-length: raise ValueError('Unexpected inventory patch layout')
    # x20 points at the engine's active instance and parent. The original loop
    # already has a skip path for stale objects. Reuse it before the game
    # projects a temporary instance into a persistent archetype or item index.
    words = [0xf9400288, page(9,stub+4,slots), 0x91000129 | ((slots&4095)<<10),
             0x5280020a, 0xf840852b, 0xeb08017f, 0x54000080,
             0x7100054a, 0x54ffff81, branch(stub+36,site+4),
             branch(stub+40,0x4f9f0c)]
    struct.pack_into('<11I',image,stub,*words)
    struct.pack_into('<I',image,site,branch(site,stub))
    # The bag and the active-item vector are projected into separate save
    # arrays. Skip the same temporary IDs in the bag before assigning indices.
    bagSite, bagStub = 0x4f98dc, 0xdbf0f0
    if image[bagSite:bagSite+8] != bytes.fromhex('280340f9e84f00f9'):
        raise ValueError('Unexpected bag enumeration')
    words[0] = 0xf9400328
    words[1] = page(9,bagStub+4,slots)
    words[-2:] = [branch(bagStub+36,bagSite+4),branch(bagStub+40,0x4f98d0)]
    struct.pack_into('<11I',image,bagStub,*words)
    struct.pack_into('<I',image,bagSite,branch(bagSite,bagStub))
    # Keep an earned mod in the bag when its temporary weapon cannot be saved.
    parentSite, parentStub = 0x4f9fe4, 0xdbf120
    if image[parentSite:parentSite+8] != bytes.fromhex('880640f9697a75f8'):
        raise ValueError('Unexpected attachment-parent lookup')
    words[0] = 0xf9400688
    words[1] = page(9,parentStub+4,slots)
    # A null parent is a real stock value. Empty registry slots cannot match it.
    words[9:] = [branch(parentStub+36,parentSite+4),branch(parentStub+40,0x4f9f0c)]
    words[2] = 0x91000129 | ((slots&4095)<<10)
    struct.pack_into('<11I',image,parentStub,*words)
    # Branch around lookup for the null parent.
    nullStub = parentStub+44
    struct.pack_into('<3I',image,nullStub,0xf9400688,0xb5000048,branch(nullStub+8,parentSite+4))
    struct.pack_into('<I',image,nullStub+12,branch(nullStub+12,parentStub+4))
    struct.pack_into('<I',image,parentSite,branch(parentSite,nullStub))
    # When serializing the selected form, substitute the last owned instance
    # only when the selected instance belongs to this app's temporary registry.
    equipSite, equipStub = 0x4f99dc, 0xdbf160
    if image[equipSite:equipSite+8] != bytes.fromhex('684b41f9290340f9'):
        raise ValueError('Unexpected equipped weapon lookup')
    words = [0xf9414b68,page(10,equipStub+4,slots),0x9100014a|((slots&4095)<<10),
             0xb4000128,0x5280020b,0xf8408549,0xeb08013f,0x54000080,
             0x7100056b,0x54ffff81,0x14000002,0xf86b7948,branch(equipStub+48,equipSite+4)]
    struct.pack_into('<13I',image,equipStub,*words)
    struct.pack_into('<I',image,equipSite,branch(equipSite,equipStub))
    # Drain menu requests on PlayerStatus's gameplay thread after its update.
    # Its own frame epilogue restores the link register and callee-saved registers.
    tickSite, tickStub, callback = 0x89cae4, 0xdbf0c0, slots+128
    if image[tickSite:tickSite+8] != bytes.fromhex('7fe20439fd7b43a9'):
        raise ValueError('Unexpected player update epilogue')
    words = [0x3904e27f,page(9,tickStub+4,callback),0xf9400129|(((callback&4095)//8)<<10),
             0xb4000069,0xaa1303e0,0xd63f0120,branch(tickStub+24,tickSite+4)]
    struct.pack_into('<7I',image,tickStub,*words)
    struct.pack_into('<I',image,tickSite,branch(tickSite,tickStub))
    with destination.open('xb') as out: out.write(image)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source',type=Path)
    parser.add_argument('destination',type=Path)
    args = parser.parse_args()
    stage(args.source,args.destination)
