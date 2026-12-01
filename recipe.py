#!/usr/bin/env python3
"""Install or restore the native Control graphics mod in its existing Steam bundle."""
import argparse
import ctypes
import fcntl
import hashlib
import json
import os
from pathlib import Path
import plistlib
import secrets
import shutil
import socket
import struct
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / "source"))
from menu_resource import install_in_trial

STEAM = Path.home() / "Library/Application Support/Steam/steamapps/common/Control/Game.app"
MAC = Path("Contents/MacOS")
RES = Path("Contents/Resources")
PACK = RES / "data_packfiles"
PREFIX = "ep100-000-generic-000"
GAME = MAC / "Game"
SEAL = Path("Contents/_CodeSignature/CodeResources")
INDEX = PACK / (PREFIX + ".bin")
ARCHIVE = PACK / (PREFIX + ".rmdp")
LIB = MAC / "ControlMetalFX.dylib"
CFG = RES / "ControlMetalFXMenu.plist"
# Install the executable last. Restore it first.
FILES = [LIB, CFG, ARCHIVE, INDEX, SEAL, GAME]
PIN = {
    GAME: "e7b87774ca8cdf307777813b13a07385a2b35d3651ae32c4fa3188b8ff596459",
    INDEX: "4eccdf69a0ece8689825ca486700a4ab212f2ba57c0c5bc60da85610c84d8b38",
    MAC / "coregame.dylib": "7d2af96551dd3a40498febfe4636eaa1bcad337e2c753918b02843838675cc0d",
    MAC / "renderer.dylib": "66c24436a2d22f49a6d8f8d239cc2bd61a0370107837affdfe26d2bd8e932fda",
    MAC / "app.dylib": "ba7e094385624a0f807b4d00a4c2d1a93130d656b8596ea23ae0a01dd0ec9f08",
    MAC / "ui.dylib": "4a3981196681da7b78cb34b68fe0d7c51c89d0ad7a3c19e4ee3d394901b87d38",
    MAC / "d3d.dylib": "2685756dc6d38d3188192bd0374123b572a826fd310e684e981f3a98b791890b",
}
libc = ctypes.CDLL(None, use_errno=True)
def clone(src, dst):
    # Fail on unsupported volumes. Never fall back to copying multi-GB files.
    if libc.clonefile(os.fsencode(src), os.fsencode(dst), 0):
        code = ctypes.get_errno()
        raise OSError(code, os.strerror(code), str(src))

def digest(path):
    if not path.exists():
        return None
    h = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(8 << 20), b""):
            h.update(block)
    return h.hexdigest()

def payload_id():
    # Track install inputs, including changes within a single release number.
    files = [ROOT / "recipe.py"] + sorted(
        f for f in (ROOT / "source").rglob("*")
        if f.suffix in {".sh", ".cpp", ".hpp", ".h", ".mm", ".js", ".py"})
    if (ROOT / "prebuilt").is_dir():
        files.append(ROOT / "prebuilt/Steam.dylib")
    h = hashlib.sha256()
    for path in files:
        h.update(path.relative_to(ROOT).as_posix().encode() + b"\0")
        h.update(bytes.fromhex(digest(path)))
    return h.hexdigest()

def write_manifest(backup, record):
    tmp = backup / "manifest.new"
    tmp.write_text(json.dumps(record, indent=2))
    os.replace(tmp, backup / "manifest.json")

def checked(*args):
    subprocess.run(list(map(str, args)), check=True)

def verify(app):
    checked("/usr/bin/codesign", "--verify", "--strict", app)

def verify_vendor(app):
    requirement = ('anchor apple generic and identifier "com.remedygames.control-ue-steam" '
                   'and certificate leaf[subject.OU] = "WPFU4HYKCV"')
    checked("/usr/bin/codesign", "--verify", "--strict", "-R=" + requirement, app)

def guard_closed(app):
    executable = (app / GAME).resolve()
    proc = ctypes.CDLL("/usr/lib/libproc.dylib")
    proc.proc_pidpath.argtypes = [ctypes.c_int, ctypes.c_void_p, ctypes.c_uint32]
    buf = ctypes.create_string_buffer(4096)
    for token in subprocess.check_output(["ps", "-axo", "pid="]).split():
        if proc.proc_pidpath(int(token), buf, len(buf)) > 0 and Path(os.fsdecode(buf.value)) == executable:
            raise ValueError("Quit this copy of Control before changing its installation.")

def add_library(exe):
    data = bytearray(exe.read_bytes())
    count, size = struct.unpack_from("<II", data, 16)
    end = 32 + size
    name = b"@executable_path/ControlMetalFX.dylib\0"
    length = (24 + len(name) + 7) & ~7
    # Pinned arm64 executable: first __TEXT section starts at file offset 4648.
    if end + length > 4648 or any(data[end:end+length]):
        raise ValueError("No room in this Mach-O header")
    command = struct.pack("<6I", 12, length, 24, 0, 0, 0) + name
    data[end:end+length] = command.ljust(length, b"\0")
    struct.pack_into("<II", data, 16, count + 1, size + length)
    exe.write_bytes(data)

def prepare_library(app, output, edition):
    prebuilt = ROOT / "prebuilt"
    if prebuilt.is_dir():
        import platform
        if platform.machine() != "arm64" or tuple(map(int, platform.mac_ver()[0].split(".")[:2])) < (27, 2):
            raise ValueError("This standalone installer requires Apple silicon and macOS 27.2 or later.")
        library = prebuilt / (edition + ".dylib")
        expected = json.loads((prebuilt / "checksums.json").read_text())[library.name]
        if digest(library) != expected:
            raise ValueError(f"Checksum mismatch for {library.name}")
        shutil.copy2(library, output)
        return
    env = dict(os.environ, CONTROL_GAME_LIBS=str(app / MAC), CONTROL_MOD_OUTPUT=str(output))
    if edition == "AppStore":
        env["CONTROL_STORE_BUILD"] = "1"
    subprocess.run(["/bin/bash", ROOT / "source/build.sh"], env=env, check=True)

def build_candidate(app, stage):
    # Signing requires the complete directory layout. Unchanged files get hard
    # links; only the four original files that can change get independent clones.
    def stage_file(src, dst):
        if Path(src).relative_to(app) in FILES:
            clone(src, dst)
        else:
            os.link(src, dst)
    shutil.copytree(app, stage, symlinks=True, copy_function=stage_file)
    prepare_library(app, stage / LIB, "Steam")
    entitlements = stage.parent / "local-entitlements.plist"
    result = subprocess.check_output(["/usr/bin/codesign", "-d", "--entitlements", "-", "--xml", str(app)])
    plistlib.loads(result)
    entitlements.write_bytes(result)
    key = secrets.token_hex(24)
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        port = probe.getsockname()[1]
        script = (ROOT / "source/graphics_menu.js").read_text().replace(
            "__CONTROL_METALFX_ENDPOINT__", f"http://127.0.0.1:{port}/{key}")
        install_in_trial(app / PACK, stage / PACK, script.encode())
        (stage / CFG).write_bytes(plistlib.dumps({"token": key, "port": port}))
        (stage / CFG).chmod(0o600)
    from stage_levitate import stage as stage_flight
    from stage_borrowed_inventory import stage as stage_inventory
    flight = stage.parent / "flight-image"
    revised = stage.parent / "inventory-image"
    stage_flight(stage / GAME, flight)
    stage_inventory(flight, revised)
    shutil.copymode(stage / GAME, revised)
    os.replace(revised, stage / GAME)
    add_library(stage / GAME)
    checked("/usr/bin/codesign", "--force", "--sign", "-", "--options", "runtime", "--entitlements",
            entitlements, stage)
    verify(stage)

def states(app):
    return {str(rel): digest(app / rel) for rel in FILES}

def recover(app, backup):
    record = json.loads((backup / "manifest.json").read_text())
    if record["app"] != str(app):
        raise ValueError("Backup belongs to a different installation.")
    before, after = record["before"], record["after"]
    live = states(app)
    # Check every destination and backup before changing anything. A Steam
    # update or a third-party edit must never be overwritten by an old backup.
    for rel in FILES:
        key = str(rel)
        valid = [before[key], after[key]]
        if "pending" in record:
            valid.append(record["pending"][key])
        if live[key] not in valid or digest(backup / rel) != before[key]:
            raise ValueError(f"Unexpected change at {rel}. Backup retained.")
    for rel in reversed(FILES):
        key = str(rel)
        if live[key] == before[key]:
            continue
        if before[key] is None:
            (app / rel).unlink()
        else:
            with tempfile.TemporaryDirectory(dir=backup) as tmp:
                replacement = Path(tmp) / "restore"
                clone(backup / rel, replacement)
                os.replace(replacement, app / rel)
    verify_vendor(app)
    shutil.rmtree(backup)

def check_stock(app):
    for rel, h in PIN.items():
        if digest(app / rel) != h:
            raise ValueError(f"Unsupported Steam build at {rel}.")
    if any(os.path.lexists(app / rel) for rel in (LIB, CFG)):
        raise ValueError("Mod filenames are already in use.")
    verify_vendor(app)

def check_enabled(app, backup):
    if not backup.exists():
        return False
    try:
        manifest = json.loads((backup / "manifest.json").read_text())
    except (OSError, ValueError) as error:
        raise ValueError("Could not read the Mac Enhanced backup record.") from error
    print("Checking the existing Mac Enhanced installation…", flush=True)
    if (not isinstance(manifest, dict) or manifest.get("app") != str(app)
            or states(app) != manifest.get("after")):
        raise ValueError("Mac Enhanced has an existing backup, but this copy no longer matches the recorded installation.")
    verify(app)
    return manifest

def upgrade(app, backup, manifest, incoming):
    print("Updating the existing Steam mod…", flush=True)
    with tempfile.TemporaryDirectory(prefix=".control-update-", dir=app.parent) as directory:
        stock = Path(directory) / "original/Game.app"
        def stock_file(src, dst):
            rel = Path(src).relative_to(app)
            if rel in FILES:
                if manifest["before"][str(rel)] is not None:
                    clone(backup / rel, dst)
            else:
                os.link(src, dst)
        shutil.copytree(app, stock, symlinks=True, copy_function=stock_file)
        if states(stock) != manifest["before"]:
            raise ValueError("Rollback files do not match the original Steam installation.")
        check_stock(stock)
        stage = Path(directory) / "Game.app"
        build_candidate(stock, stage)
        after = states(stage)
        guard_closed(app)
        # Keep both versions recognizable until all replacements have committed.
        write_manifest(backup, dict(manifest, pending=after))
        try:
            for rel in FILES:
                os.replace(stage / rel, app / rel)
            verify(app)
            write_manifest(backup, dict(manifest, after=after, payload=incoming))
        except BaseException:
            recover(app, backup)
            raise
    print("Updated. Launch Control using Play in Steam.")

def install(app, backup):
    if backup.exists():
        raise ValueError("A rollback snapshot already exists. Use Restore first.")
    check_stock(app)
    with tempfile.TemporaryDirectory(prefix=".control-build-", dir=app.parent) as tmp:
        stage = Path(tmp) / "Game.app"
        print("Preparing and checking the mod…", flush=True)
        build_candidate(app, stage)
        print("Backing up the original files…", flush=True)
        before, after = states(app), states(stage)
        snapshot = Path(tmp) / "rollback"
        snapshot.mkdir()
        for rel in FILES:
            if before[str(rel)] is not None:
                (snapshot / rel).parent.mkdir(parents=True, exist_ok=True)
                clone(app / rel, snapshot / rel)
        (snapshot / "manifest.json").write_text(json.dumps(
            {"app": str(app), "before": before, "after": after, "payload": payload_id()}, indent=2))
        guard_closed(app)
        os.rename(snapshot, backup)
        try:
            print("Applying the mod and verifying the installation…", flush=True)
            for rel in FILES:
                os.replace(stage / rel, app / rel)
            verify(app)
        except BaseException:
            recover(app, backup)
            raise

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("action", choices=["preview", "install", "restore"])
    parser.add_argument("--app", type=Path, default=STEAM)
    args = parser.parse_args()
    app = args.app.expanduser().resolve(strict=True)
    backup = app.with_name("." + app.name + ".ControlMetalFX-rollback")
    # Directory lock survives process crashes without leaving a lock file.
    descriptor = os.open(app.parent, os.O_RDONLY)
    try:
        fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
        record_path = backup / "manifest.json"
        if record_path.is_file() and "pending" in json.loads(record_path.read_text()):
            if args.action == "preview":
                print("Interrupted update. Choose Enable to finish or Disable to restore.")
                return
            guard_closed(app)
            recover(app, backup)
            if args.action == "restore":
                print("Restored the original signed game.")
                return
        if args.action == "preview":
            manifest = check_enabled(app, backup)
            if manifest:
                print("Compatible. Current mod is installed." if manifest.get("payload") == payload_id() else "Compatible. Mod update available. Choose Enable mod to update.")
                return
            check_stock(app)
            print("Supported, signed Steam installation:", app)
            for rel in FILES:
                print("Replace" if (app / rel).exists() else "Add", rel)
            print("Rollback snapshot:", backup)
            return
        guard_closed(app)
        if args.action == "install":
            manifest = check_enabled(app, backup)
            if manifest:
                incoming = payload_id()
                if manifest.get("payload") != incoming:
                    upgrade(app, backup, manifest, incoming)
                    return
                print("Already installed and up to date. Launch Control using Play in Steam.")
                return
            install(app, backup)
            print("Installed. Launch Control normally through Steam or Finder.")
        elif backup.exists():
            recover(app, backup)
            print("Restored the original signed game.")
        else:
            raise ValueError("No rollback snapshot for this installation.")
    finally:
        os.close(descriptor)

if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(str(error))
