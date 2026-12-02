"""Build a loose menu.ui from a local Control 1.34 package, preserving its other entries."""
import hashlib
import struct
from pathlib import Path

DIRECTORY = struct.Struct("<IQQIQQQ")
ENTRY = struct.Struct("<IQQIQQQIQ")


def load_menu(packfiles):
    prefix = Path(packfiles) / "ep100-000-generic-000"
    data = prefix.with_suffix(".bin").read_bytes()
    version, directories, files = struct.unpack_from("<3I", data, 1)
    if data[0] != 0 or version != 9:
        raise ValueError("Unsupported Control package index")
    records = 153 + DIRECTORY.size * directories
    names = records + ENTRY.size * files + DIRECTORY.size
    for i in range(files):
        entry = ENTRY.unpack_from(data, records + ENTRY.size * i)
        if data[names + entry[4]:names + entry[4] + 8] != b"menu.ui\0":
            continue
        with prefix.with_suffix(".rmdp").open("rb") as archive:
            archive.seek(entry[5])
            menu = archive.read(entry[6])
        if hashlib.sha256(menu).hexdigest() == "6c988c3cdccbb7938f12e3a28e319c0fdf73fc57dca332e6337148ea685d9ea5":
            return menu
    raise ValueError("Unsupported menu resource")


def cheats_tab_insertion(js):
    interface = (b'o.createElement(_.default,{routeNameLocID:"MENU_OPTIONS_INTERFACE",sectionType:"Interface",'
                 b'modelProperties:g_interfaceOptions,scrolling:!0,enableResetButton:!0,isPauseMenu:this.props.isPauseMenu})')
    if js.count(interface) != 1:
        raise ValueError('Expected one Interface tab in the stock menu bundle')
    at = js.index(interface) + len(interface)
    extra = (b',o.createElement(_.default,{routeNameLocID:"CONTROL_CHEATS",sectionType:"Cheats",'
             b'modelProperties:g_interfaceOptions,scrolling:!0,isPauseMenu:this.props.isPauseMenu})')
    return at, extra


def add_cheats_tab(menu):
    """Append a sibling in the OptionsMenu component used by both menu entry points."""
    blob = menu.index(b'<!DOCTYPE html>')
    js_offset, js_size = struct.unpack_from('<QQ', menu, 0x105)
    js_start = blob + js_offset
    js_end = js_start + js_size
    at, extra = cheats_tab_insertion(menu[js_start:js_end])
    at += js_start
    css_header = menu.index(b'uiresources/p7/menu.css', 0x10d, blob)
    css_offset = menu.index(struct.pack('<Q', js_offset + js_size), css_header, blob)
    out = bytearray(menu)
    for field, fmt in ((8, '<I'), (blob - 4, '<I'), (0x10d, '<Q'), (css_offset, '<Q')):
        value, = struct.unpack_from(fmt, out, field)
        struct.pack_into(fmt, out, field, value + len(extra))
    out[at:at] = extra
    return bytes(out)


def insert_script(menu, script):
    # The first three entries in this version point to HTML, JS and CSS in one blob.
    start = menu.index(b"<!DOCTYPE html>")
    pos = menu.index(b"</body>", start)
    addition = b"<script>" + script + b"</script>"
    out = bytearray(menu)
    for field, fmt in ((8, "<I"), (start - 4, "<I"), (0xa4, "<Q"), (0x105, "<Q")):
        value, = struct.unpack_from(fmt, menu, field)
        struct.pack_into(fmt, out, field, value + len(addition))
    css = menu.index(b"uiresources/p7/menu.css", menu.index(b"uiresources/p7/menu.bundle.js"))
    js_offset = menu.index(b"!function(", start) - start
    js_length = struct.unpack_from("<Q", menu, 0x10d)[0]
    field = menu.index(struct.pack("<Q", js_offset + js_length), css, start)
    struct.pack_into("<Q", out, field, js_offset + js_length + len(addition))
    out[pos:pos] = addition
    return bytes(out)


def install_in_trial(stock, trial, script):
    """Write only to distinct APFS-cloned archives, always deriving the entry from stock."""
    import zlib
    stock, trial = Path(stock), Path(trial)
    prefix = "ep100-000-generic-000"
    si, sa = (stock / (prefix + e) for e in (".bin", ".rmdp"))
    ti, ta = (trial / (prefix + e) for e in (".bin", ".rmdp"))
    if si.samefile(ti) or sa.samefile(ta):
        raise ValueError("A separate clone is required")
    menu = load_menu(stock)
    revised = insert_script(add_cheats_tab(menu), script)
    index = bytearray(si.read_bytes())
    _, directories, files = struct.unpack_from("<3I", index, 1)
    base = 153 + DIRECTORY.size * directories
    names = base + ENTRY.size * files + DIRECTORY.size
    for i in range(files):
        loc = base + ENTRY.size * i
        row = list(ENTRY.unpack_from(index, loc))
        if index[names + row[4]:names + row[4] + 8] != b"menu.ui\0":
            continue
        offset = (sa.stat().st_size + 31) & ~31
        with ta.open("r+b") as archive:
            archive.seek(offset)
            archive.write(revised)
            archive.truncate()
        row[5:8] = offset, len(revised), zlib.crc32(revised)
        ENTRY.pack_into(index, loc, *row)
        tmp = ti.with_suffix(".bin.tmp")
        tmp.write_bytes(index)
        tmp.replace(ti)
        return
    raise ValueError("Menu entry missing")


def install_store_page(stock, trial, page, script):
    """Insert the script into a pinned UI resource in the private App Store overlay."""
    import zlib
    expected = {"hud": "b92a086ef8ad4eace5eddb41e194b6d9df37eb05b1da9c739716e58c8834c899",
                "splash": "b2d660d526362d69f08ab9d6e1dbbdcd41ef6d2b258466791fd752bfe832c867"}[page]
    name = page.encode()
    resource = name + b".ui\0"
    prefix = "ep100-000-generic-000"
    ix, pack = (trial / (prefix + ext) for ext in (".bin", ".rmdp"))
    if any(p.samefile(stock / p.name) for p in (ix, pack)):
        raise ValueError("UI resource requires a private launch overlay")
    index = bytearray(ix.read_bytes())
    version, dirs, count = struct.unpack_from("<III", index, 1)
    if index[0] or version != 9:
        raise ValueError("Unexpected UI resource index")
    start = 153 + DIRECTORY.size * dirs
    names = start + ENTRY.size * count + DIRECTORY.size
    with pack.open("r+b") as f:
        for i in range(count):
            pos = start + i * ENTRY.size
            row = list(ENTRY.unpack_from(index, pos))
            if not index.startswith(resource,names+row[4]):
                continue
            f.seek(row[5])
            body = bytearray(f.read(row[6]))
            if hashlib.sha256(body).hexdigest() != expected:
                continue
            blob = body.index(b"<!DOCTYPE html>")
            # The three stored byte ranges are HTML, the JS bundle and CSS.
            # Remaining external image entries have zero embedded bytes.
            for filename, delta in ((name+b".html", 8), (name+b".bundle.js", 0), (name+b".css", 0)):
                entry = body.rindex(b"uiresources/p7/"+filename, 0, blob)
                offset = body.index(b"\xff"*8 + b"?\xb3M\xd3", entry, entry+100) + 12 + delta
                value, = struct.unpack_from("<Q", body, offset)
                struct.pack_into("<Q", body, offset, value + len(script))
            for offset in (8, blob-4):
                value, = struct.unpack_from("<I", body, offset)
                struct.pack_into("<I", body, offset, value + len(script))
            at = body.index(b"</body>", blob)
            body[at:at] = script
            end = (f.seek(0, 2)+31) & ~31
            f.seek(end)
            f.write(body)
            row[5:8] = end, len(body), zlib.crc32(body)
            ENTRY.pack_into(index, pos, *row)
            ix.write_bytes(index)
            return
    raise ValueError("Unsupported App Store UI resource")
