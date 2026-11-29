"""Verify installation and rollback on a disposable view of a user's Steam game."""
import re
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True
import recipe

def main():
    # Share unmodified data; changes must never target a hard link to stock.
    def stage_file(src, dst):
        if Path(src).relative_to(recipe.STEAM) in recipe.FILES:
            recipe.clone(src, dst)
        else:
            os.link(src, dst)
    with tempfile.TemporaryDirectory(prefix=".control-verify-", dir=recipe.STEAM.parent) as tmp:
        app = Path(tmp) / "Game.app"
        shutil.copytree(recipe.STEAM, app, symlinks=True, copy_function=stage_file)
        original = recipe.states(app)
        recipe.checked(sys.executable, recipe.ROOT / "recipe.py", "install", "--app", app)
        dependencies = subprocess.check_output(["/usr/bin/otool", "-L", app / recipe.GAME], text=True)
        if "@executable_path/ControlMetalFX.dylib" not in dependencies:
            raise ValueError("Missing native mod dependency")
        signature = subprocess.run(["/usr/bin/codesign","-dv","--verbose=4",app],
                                   capture_output=True, text=True, check=True).stderr
        flags = re.search(r"CodeDirectory .*?flags=0x([0-9a-fA-F]+)", signature)
        if not flags or not (int(flags[1], 16) & 0x10000):
            raise ValueError("Missing hardened runtime flag")
        recipe.checked(sys.executable, recipe.ROOT / "recipe.py", "restore", "--app", app)
        if recipe.states(app) != original:
            raise ValueError("Restored files differ from the originals")
        print("Verified the native mod dependency, hardened runtime, original signature and file hashes.")

if __name__ == "__main__":
    main()
