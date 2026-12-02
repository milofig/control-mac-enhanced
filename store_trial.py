"""Launch the signed App Store game with a temporary, private menu overlay."""
from contextlib import contextmanager
import json
import os
import plistlib
import secrets
import shutil
import socket
import struct
import uuid
import subprocess
import tempfile
from pathlib import Path
import recipe
from menu_resource import cheats_tab_insertion

INSTALL_DIR = Path.home() / "Library/Application Support/Control Mac Enhanced/App Store"
INSTALLED_LIB = INSTALL_DIR/"ControlMetalFX.dylib"
LAUNCHER_NAME = "Control Mac Enhanced Edition"
LAUNCHER_ID = "io.controlmacenhanced.launcher"
LAUNCHER_FILES = (
    "store_trial.py", "recipe.py", "source/menu_resource.py",
    "source/graphics_menu.js", "source/store_hud.js", "source/store_splash.js", "source/store_rate.js",
)


def launcher_locations():
    return [root / f"{LAUNCHER_NAME}.app" for root in
            (Path("/Applications"), Path.home() / "Applications")]


def managed_launcher(bundle):
    if bundle.is_symlink() or not bundle.is_dir():
        return False
    try:
        with (bundle / "Contents/Info.plist").open("rb") as stream:
            info = plistlib.load(stream)
    except (OSError, ValueError):
        return False
    return (info.get("CFBundleIdentifier") == LAUNCHER_ID
            and info.get("ControlEnhancedLauncher") is True)


def install_launcher(app):
    locations = launcher_locations()
    personal = locations[-1]
    personal.parent.mkdir(exist_ok=True)
    usable = [path for path in locations if os.access(path.parent, os.W_OK)
              and (managed_launcher(path) or not (path.exists() or path.is_symlink()))]
    if not usable:
        raise ValueError(f"No free location for {LAUNCHER_NAME}.app in Applications.")
    target = next((path for path in usable if managed_launcher(path)), usable[0])
    with tempfile.TemporaryDirectory(prefix=".control-enhanced-", dir=target.parent) as work:
        stage = Path(work) / target.name
        contents = stage / "Contents"
        resources = contents / "Resources"
        binary = contents / "MacOS/Launch"
        binary.parent.mkdir(parents=True)
        for name in LAUNCHER_FILES:
            dest = resources / name
            dest.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(recipe.ROOT / name, dest)
        for name in ("Assets.car", "ControlEnhanced.icns"):
            shutil.copyfile(recipe.ROOT / "source/launcher-icon" / name, resources / name)
        (resources / "game-path").write_text(str(app), encoding="utf-8")
        standalone = (recipe.ROOT / "runtime").is_dir()
        if standalone:
            shutil.copytree(recipe.ROOT / "runtime", resources / "runtime", symlinks=True)
        binary.write_text("""#!/bin/bash
set -eu
resources="$(cd "$(dirname "$0")/../Resources" && pwd)"
exec PYTHON_COMMAND -B "$resources/store_trial.py" finder "$(cat "$resources/game-path")"
""".replace("PYTHON_COMMAND", '"$resources/runtime/bin/python3"' if standalone else "/usr/bin/python3"), encoding="utf-8")
        binary.chmod(0o755)
        (contents / "Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": LAUNCHER_ID,
            "CFBundleName": LAUNCHER_NAME,
            "CFBundleDisplayName": LAUNCHER_NAME,
            "CFBundleExecutable": "Launch",
            "CFBundleIconFile": "ControlEnhanced",
            "CFBundleIconName": "ControlEnhanced",
            "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "1",
            "ControlEnhancedLauncher": True,
            "LSUIElement": True,
        }))
        recipe.checked("/usr/bin/codesign", "--force", "--sign", "-", stage)
        recipe.verify(stage)
        old = Path(work) / "previous.app"
        if managed_launcher(target):
            target.rename(old)
        elif target.exists() or target.is_symlink():
            raise ValueError(f"Applications already contains {target.name}.")
        try:
            stage.rename(target)
        except OSError:
            if old.exists():
                old.rename(target)
            raise
    print(f"Finder launcher installed at {target}")


def launch_from_finder(app):
    try:
        return launch(app)
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        subprocess.run(["/usr/bin/osascript", "-e",
                        'on run argv\n display alert "Control Mac Enhanced Edition" message item 1 of argv\nend run',
                        str(exc)], check=False)
        return 1

def validate(app):
    app = app.expanduser().resolve(strict=True)
    recipe.checked('/usr/bin/codesign','--verify','--strict',
                   '-R=anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.9] and identifier "com.remedygames.control-ue"',app)
    executable = app / recipe.GAME
    with executable.open("rb") as stream:
        header = stream.read(32)
        if len(header) != 32 or header[:8] != bytes.fromhex("cffaedfe0c000001"):
            raise ValueError("Unsupported App Store executable architecture")
        command_count, command_bytes = struct.unpack_from("<II", header, 16)
        if command_bytes > 1024 * 1024:
            raise ValueError("Invalid executable load commands")
        commands = stream.read(command_bytes)
    offset = 0
    for _ in range(command_count):
        if offset + 8 > len(commands):
            break
        kind, size = struct.unpack_from("<II", commands, offset)
        if size < 8 or offset + size > len(commands):
            break
        if kind == 0x1b and size == 24:
            if uuid.UUID(bytes=commands[offset+8:offset+24]).hex == "db36b7ec1d933ff4973746e9d6f7082f":
                return app
            break
        offset += size
    raise ValueError("Unsupported App Store executable")

def enable(app):
    print("Checking your Mac App Store copy…", flush=True)
    app = validate(app)
    recipe.guard_closed(app)
    INSTALL_DIR.mkdir(parents=True,exist_ok=True)
    with tempfile.TemporaryDirectory(dir=INSTALL_DIR) as build:
        result=Path(build)/INSTALLED_LIB.name
        print("Preparing the mod library…", flush=True)
        recipe.prepare_library(app, result, "AppStore")
        previous = Path(build) / "previous.dylib"
        if INSTALLED_LIB.is_file():
            shutil.copy2(INSTALLED_LIB, previous)
        os.replace(result, INSTALLED_LIB)
        try:
            print("Installing and verifying the Applications launcher…", flush=True)
            install_launcher(app)
        except (OSError, ValueError, subprocess.CalledProcessError):
            if previous.is_file():
                os.replace(previous, INSTALLED_LIB)
            else:
                INSTALLED_LIB.unlink()
            raise

def disable(app):
    recipe.guard_closed(app)
    for bundle in launcher_locations():
        if managed_launcher(bundle):
            shutil.rmtree(bundle)
    INSTALLED_LIB.unlink(missing_ok=True)

def overlay_menu(resources, stock, menu, hud_script, splash_script):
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

    splash=directory.with_name("splash.html")
    html=original.with_name("splash.html").read_bytes()
    if not splash.is_symlink() or html.count(b"</body>")!=1:
        raise ValueError("Unexpected splash overlay")
    splash.unlink()
    splash.write_bytes(html.replace(b"</body>",splash_script+b"</body>"))


@contextmanager
def skip_startup_movies(settings):
    # The signed build reads this setting before opening its first window.
    # Restore just this field so graphics changes made during play survive.
    key = "m_bSkipIntroVideos"
    def read():
        return json.loads(settings.read_bytes()) if settings.exists() else {}
    def write(values):
        with tempfile.NamedTemporaryFile(dir=settings.parent, delete=False) as tmp:
            tmp.write(json.dumps(values, indent=2).encode())
        os.replace(tmp.name, settings)
    values = read()
    absent = key not in values
    previous = values.get(key)
    changed = previous is not True
    if changed:
        settings.parent.mkdir(parents=True, exist_ok=True)
        values[key] = True
        write(values)
    try:
        yield
    finally:
        if changed and settings.is_file():
            values = read()
            if values.get(key) is True:
                if absent:
                    del values[key]
                else:
                    values[key] = previous
                write(values)


@contextmanager
def preserve_stock_rate(settings, record):
    """Undo a confirmed temporary Unlimited selection when the game exits."""
    try:
        yield
    finally:
        if record.is_file() and settings.is_file():
            current = json.loads(settings.read_bytes())
            selected = int(record.read_text())
            if current.get("m_eVSync") and current.get("m_eFrameRate") == 0 and selected != 0:
                current["m_eFrameRate"] = selected
                with tempfile.NamedTemporaryFile(dir=settings.parent, delete=False) as tmp:
                    tmp.write(json.dumps(current, indent=2).encode())
                os.replace(tmp.name, settings)


def launch(app, *, announce=False):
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
        settings=cache.parent/"Application Support/com.remedygames.control-ue/renderer.ini"
        record=root/"native-rate"
        menu="\n".join((recipe.ROOT/"source"/name).read_text() for name in ("graphics_menu.js", "store_rate.js"))
        menu=menu.replace("__CONTROL_METALFX_ENDPOINT__",endpoint)
        resources=root/"Resources"
        packs=resources/"data_packfiles"
        packs.mkdir(parents=True)
        hud_script = b"<script>"+(recipe.ROOT/"source/store_hud.js").read_text().replace("__CONTROL_METALFX_ENDPOINT__",endpoint).encode()+b"</script>"
        splash_script=b"<script>"+(recipe.ROOT/"source/store_splash.js").read_bytes().replace(b"__CONTROL_METALFX_ENDPOINT__",endpoint.encode())+b"</script>"
        overlay_menu(resources, app/recipe.RES, menu, hud_script, splash_script)
        for item in (app/recipe.PACK).iterdir():
            if item.name not in (recipe.INDEX.name,recipe.ARCHIVE.name):
                (packs/item.name).symlink_to(item)
        for member in (recipe.INDEX,recipe.ARCHIVE):
            recipe.clone(app/member,packs/member.name)
        recipe.install_in_trial(app/recipe.PACK,packs,menu.encode())
        from menu_resource import install_store_page
        install_store_page(app/recipe.PACK, packs, "hud", hud_script)
        install_store_page(app/recipe.PACK, packs, "splash", splash_script)
        env.update(RMD_METAL_FRAMEPACING_MODE="0",DYLD_INSERT_LIBRARIES=str(lib),CONTROL_STORE_RESOURCES=str(resources),
                   CONTROL_STORE_RATE_RECORD=str(record),CONTROL_METALFX_MENU_TOKEN=token,
                   CONTROL_METALFX_MENU_FD=str(listener.fileno()))
        with preserve_stock_rate(settings,record), skip_startup_movies(settings), subprocess.Popen([executable], cwd=executable.parent, env=env,
                              pass_fds=(listener.fileno(),)) as game:
            if announce:
                print("Game process started.", flush=True)
            return game.wait()

if __name__=='__main__':
    import sys
    import argparse
    parser=argparse.ArgumentParser()
    parser.add_argument("action", choices=["enable","disable","launch","finder"])
    parser.add_argument("app", type=Path)
    args=parser.parse_args()
    try:
        if args.action == "launch":
            sys.exit(launch(args.app, announce=True))
        sys.exit({"enable":enable,"disable":disable,"finder":launch_from_finder}[args.action](args.app))
    except (OSError,ValueError,subprocess.CalledProcessError) as exc:
        sys.exit(str(exc))
