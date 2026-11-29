"""Launch the signed App Store game with a temporary, private menu overlay."""
import os
import secrets
import socket
import subprocess
import tempfile
from pathlib import Path
import recipe
from menu_resource import cheats_tab_insertion

INSTALL_DIR = Path.home() / "Library/Application Support/Control Mac Enhanced/App Store"
INSTALLED_LIB = INSTALL_DIR/"ControlMetalFX.dylib"

def validate(app):
    app = app.expanduser().resolve(strict=True)
    recipe.checked('/usr/bin/codesign','--verify','--strict',
                   '-R=anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.9] and identifier "com.remedygames.control-ue"',app)
    executable = app / recipe.GAME
    uuid = subprocess.check_output(['dwarfdump','--uuid',executable],text=True).split()[1]
    if uuid != 'DB36B7EC-1D93-3FF4-9737-46E9D6F7082F':
        raise ValueError('Unsupported App Store executable')
    return app

def enable(app):
    app = validate(app)
    INSTALL_DIR.mkdir(parents=True,exist_ok=True)
    with tempfile.TemporaryDirectory(dir=INSTALL_DIR) as build:
        result=Path(build)/INSTALLED_LIB.name
        env=dict(os.environ,CONTROL_GAME_LIBS=str(app/recipe.MAC),CONTROL_MOD_OUTPUT=str(result),CONTROL_STORE_BUILD='1')
        subprocess.run(['/bin/bash',recipe.ROOT/'source/build.sh'],env=env,check=True)
        os.replace(result,INSTALLED_LIB)

def disable(app):
    recipe.guard_closed(app)
    if INSTALLED_LIB.exists():
        INSTALLED_LIB.unlink()

def overlay_menu(resources, stock, menu, hud_script):
    # Coherent can load loose HTML independently of the packed menu.
    relative = Path("data/uiresources/p7/menu.html")
    directory = resources
    original = stock
    for component in relative.parts:
        for item in original.iterdir():
            target = directory / item.name
            if item.name != component and not target.exists() and not target.is_symlink():
                target.symlink_to(item)
        directory /= component
        original /= component
        if original.is_dir():
            directory.mkdir()
    # The loose UI has its own Options tab list, independent of the pack.
    bundle = directory.with_name("menu.bundle.js")
    js = original.with_name(bundle.name).read_bytes()
    at, tab = cheats_tab_insertion(js)
    bundle.unlink()  # remove the temporary overlay symlink before writing
    bundle.write_bytes(js[:at] + tab + js[at:])
    html = original.read_bytes()
    if html.count(b"</body>") != 1:
        raise ValueError("Unrecognized App Store menu HTML")
    directory.write_bytes(html.replace(b"</body>", b"<script>" + menu.encode() + b"</script></body>"))

    hud = directory.with_name("hud.html")
    html = original.with_name("hud.html").read_bytes()
    if not hud.is_symlink() or html.count(b"</body>") != 1:
        raise ValueError("Unexpected HUD overlay")
    hud.unlink()
    hud.write_bytes(html.replace(b"</body>", hud_script+b"</body>"))

def launch(app):
    app = validate(app)
    if not INSTALLED_LIB.is_file():
        raise ValueError("Enable the App Store build first.")
    recipe.guard_closed(app)
    executable=app / recipe.GAME
    cache = Path.home()/'Library/Containers/com.remedygames.control-ue/Data/Library/Caches'
    cache.mkdir(exist_ok=True, parents=True)
    with tempfile.TemporaryDirectory(prefix='ControlMacEnhanced-',dir=cache) as temp, socket.socket() as listener:
        root = Path(temp)
        lib = root/'ControlMetalFX.dylib'
        recipe.clone(INSTALLED_LIB,lib)
        env = dict(os.environ)
        listener.bind(('127.0.0.1',0))
        listener.listen(8)
        token=secrets.token_hex(24)
        endpoint=f'http://127.0.0.1:{listener.getsockname()[1]}/{token}'
        menu=(recipe.ROOT/'source/graphics_menu.js').read_text().replace('__CONTROL_METALFX_ENDPOINT__',endpoint)
        resources=root/"Resources"
        packs=resources/"data_packfiles"
        packs.mkdir(parents=True)
        hud_script = b"<script>"+(recipe.ROOT/"source/store_hud.js").read_text().replace("__CONTROL_METALFX_ENDPOINT__",endpoint).encode()+b"</script>"
        overlay_menu(resources, app/recipe.RES, menu, hud_script)
        for item in (app/recipe.PACK).iterdir():
            if item.name not in (recipe.INDEX.name,recipe.ARCHIVE.name):
                (packs/item.name).symlink_to(item)
        for member in (recipe.INDEX,recipe.ARCHIVE):
            recipe.clone(app/member,packs/member.name)
        recipe.install_in_trial(app/recipe.PACK,packs,menu.encode())
        from menu_resource import install_store_hud
        install_store_hud(app/recipe.PACK, packs, hud_script)
        env.update(DYLD_INSERT_LIBRARIES=str(lib),CONTROL_STORE_RESOURCES=str(resources),
                   CONTROL_METALFX_MENU_TOKEN=token,
                   CONTROL_METALFX_MENU_FD=str(listener.fileno()))
        return subprocess.call([executable],cwd=executable.parent,env=env,pass_fds=(listener.fileno(),))

if __name__=='__main__':
    import sys
    import argparse
    parser=argparse.ArgumentParser()
    parser.add_argument("action", choices=["enable","disable","launch"])
    parser.add_argument("app", type=Path)
    args=parser.parse_args()
    try:
        sys.exit({"enable":enable,"disable":disable,"launch":launch}[args.action](args.app))
    except (OSError,ValueError,subprocess.CalledProcessError) as exc:
        sys.exit(str(exc))
