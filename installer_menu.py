"""Terminal interface for Control: Mac Enhanced."""
import argparse
import curses
import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path
from textwrap import wrap
from time import monotonic

ROOT = Path(__file__).resolve().parent
STEAM = Path.home() / "Library/Application Support/Steam/steamapps/common/Control/Game.app"
STORE = "com.remedygames.control-ue"
STEAM_ID = STORE + "-steam"

VERSION = "1.8.0"
REPO = "milofig/control-mac-enhanced"
RELEASES = f"https://github.com/{REPO}/releases"

def fetch(url, destination, timeout):
    subprocess.run(["/usr/bin/curl", "--fail", "--location", "--silent", "--show-error",
                    "--proto", "=https", "--proto-redir", "=https", "--max-time", str(timeout),
                    "--output", str(destination), url], check=True)

def check_updates():
    detail = f"Installer version {VERSION}"
    try:
        with tempfile.TemporaryDirectory() as directory:
            metadata = Path(directory) / "release.json"
            print("Checking GitHub for updates…", flush=True)
            fetch(f"https://api.github.com/repos/{REPO}/releases/latest", metadata, 15)
            release = json.loads(metadata.read_bytes())
            tag = release["tag_name"]
            if not re.fullmatch(r"v[0-9]+\.[0-9]+\.[0-9]+", tag):
                raise ValueError("Unexpected release version")
            newest = tuple(map(int, tag[1:].split(".")))
            if newest <= tuple(map(int, VERSION.split("."))):
                detail = f"This installer is up to date ({VERSION})."
            else:
                name = f"Control-Mac-Enhanced-{tag}-Standalone.dmg"
                urls = {a["name"]:a["browser_download_url"] for a in release["assets"]}
                for asset in (name, name+".sha256"):
                    if urls.get(asset) != f"{RELEASES}/download/{tag}/{asset}":
                        raise ValueError("Release download or checksum is unavailable")
                action = prompt(f"Mac Enhanced {tag[1:]} is available", detail, [
                    ("Download installer", "Save the verified DMG in Downloads."),
                    ("Open release notes", "View the changes on GitHub."), ("Back", "Return to the installer.")])
                if action == 1:
                    subprocess.run(["/usr/bin/open", f"{RELEASES}/tag/{tag}"])
                if action != 0:
                    return
                downloads = Path.home() / "Downloads"
                downloads.mkdir(exist_ok=True)
                checksum = Path(directory) / "checksum"
                fetch(urls[name+".sha256"], checksum, 20)
                fields = checksum.read_text().split()
                if len(fields)!=2 or fields[1]!=name or not re.fullmatch("[0-9a-f]{64}", fields[0]):
                    raise ValueError("Invalid release checksum")
                with tempfile.TemporaryDirectory(dir=downloads) as scratch:
                    dmg = Path(scratch) / name
                    print(f"Downloading {name}…", flush=True)
                    fetch(urls[name], dmg, 300)
                    if hashlib.sha256(dmg.read_bytes()).hexdigest()!=fields[0]:
                        raise ValueError("Downloaded installer failed its checksum")
                    target = downloads / name
                    try:
                        os.link(dmg, target)
                    except FileExistsError:
                        if hashlib.sha256(target.read_bytes()).hexdigest()!=fields[0]:
                            raise ValueError(f"A different file already exists at {target}")
                    subprocess.run(["/usr/bin/open", "-R", str(target)])
                    detail = f"Verified installer saved to {target}."
    except (OSError, ValueError, KeyError, TypeError, subprocess.CalledProcessError) as error:
        detail = f"Update check or download failed: {error}"
    input(detail + " Press Return.")

def edition(app):
    plist = app / "Contents/Info.plist"
    if not plist.is_file():
        return None
    result = subprocess.run(["/usr/bin/plutil", "-extract", "CFBundleIdentifier",
                             "raw", "-expect", "string", "-o", "-", str(plist)],
                            capture_output=True)
    if result.returncode == 0:
        return result.stdout.decode("utf-8", errors="replace").strip()
    return None

def discover():
    candidates = [STEAM] + [folder / "Control Ultimate Edition.app" for folder in
                           (Path("/Applications"), Path.home() / "Applications")]
    return list(dict.fromkeys(p.resolve() for p in candidates if edition(p) in (STORE, STEAM_ID)))

def choose(window, heading, detail, options):
    index = 0
    while True:
        window.erase()
        height, width = window.getmaxyx()
        def line(y, text, style=0):
            if y < height - 1 and width > 2:
                window.addnstr(y, 1, text, width - 2, style)
        line(1, "CONTROL ULTIMATE EDITION  /  MAC ENHANCED", curses.A_BOLD)
        line(3, heading, curses.A_BOLD)
        line(4, detail)
        help_lines = wrap(options[index][1], width=max(1, width - 4))
        help_count = min(len(help_lines), max(0, height - 10))
        count = max(1, height - 9 - help_count)
        first = max(0, index - count + 1)
        visible = options[first:first + count]
        for row, (label, _) in enumerate(visible):
            selected = first + row == index
            line(6 + row, ("  > " if selected else "    ") + label,
                 curses.A_REVERSE if selected else 0)
        for row, help_line in enumerate(help_lines[:help_count]):
            line(7 + len(visible) + row, "  " + help_line)
        line(height-2, "Up/Down  Select     Return  Open     Esc  Back")
        window.refresh()
        key = window.getch()
        if key in (27, ord("q"), ord("Q")):
            return None
        if key in (curses.KEY_UP, ord("k")):
            index = (index - 1) % len(options)
        elif key in (curses.KEY_DOWN, ord("j")):
            index = (index + 1) % len(options)
        elif key in (10, 13, curses.KEY_ENTER):
            return index

def prompt(*args):
    def run(window):
        try:
            curses.curs_set(0)
        except curses.error:
            pass
        return choose(window, *args)
    return curses.wrapper(run)

def run_with_progress(command, status, *, waits_for_game=False):
    interactive = sys.stdout.isatty()
    started = monotonic()
    frames = "|/-\\"
    frame = 0
    game_running = False
    pending = ""
    print(f"{status}…", flush=True)
    with tempfile.TemporaryDirectory(prefix="control-progress-") as directory:
        log = Path(directory) / "output"
        with log.open("wb") as output, log.open(encoding="utf-8", errors="replace") as reader:
            with subprocess.Popen(command, stdout=output, stderr=subprocess.STDOUT) as process:
                while True:
                    if interactive and not game_running:
                        print("\r\033[K", end="", flush=True)
                    pending += reader.read()
                    messages = pending.split("\n")
                    pending = messages.pop()
                    for message in messages:
                        print(message)
                        if waits_for_game and message == "Game process started.":
                            game_running = True
                            print("Close Control to return to this menu.")
                    if process.poll() is not None:
                        print(pending + reader.read(), end="", flush=True)
                        return process.returncode
                    if interactive and not game_running:
                        elapsed = int(monotonic() - started)
                        print(f"  {frames[frame % len(frames)]}  {status}…  {elapsed}s", end="", flush=True)
                    frame += 1
                    try:
                        process.wait(timeout=0.2)
                    except subprocess.TimeoutExpired:
                        pass

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--action", choices=("enable","disable"))
    parser.add_argument("app", nargs="?", type=Path)
    args = parser.parse_args()
    apps = discover()
    if args.app:
        custom = args.app.expanduser().resolve()
        if edition(custom) in (STORE, STEAM_ID) and custom not in apps:
            apps.insert(0, custom)
    while True:
        choices = [
            ("Control from the Mac App Store",
             "For a copy bought in the Mac App Store. Once enabled, open Control Mac Enhanced Edition from Applications.")
            if edition(app) == STORE else
            ("Control from Steam",
             "For a copy installed through Steam. After enabling the mod, launch Control with Steam's Play button.")
            for app in apps
        ]
        choices += [
            ("Browse for Control…", "Find the game yourself if it is in a different folder or on another drive."),
            ("Check for updates", "Check GitHub for a newer stable installer and download it to Downloads."),
            ("Open GitHub releases", "Open release notes and downloads in your browser."),
            ("Quit installer", "Close this menu."),
        ]
        detail = f"{args.action.capitalize()} mod" if args.action else "Choose where you installed Control."
        i = prompt("Choose your copy of Control", detail, choices)
        if i is None or i == len(apps) + 3:
            return
        if i == len(apps) + 1:
            check_updates()
            continue
        if i == len(apps) + 2:
            subprocess.run(["/usr/bin/open", RELEASES])
            continue
        if i == len(apps):
            print("Waiting for you to select your Control app…", flush=True)
            pick = subprocess.run(["osascript", "-e", 'POSIX path of (choose file with prompt "Choose Control Ultimate Edition" of type {"com.apple.application-bundle"})'], capture_output=True, text=True)
            if pick.returncode:
                continue
            app = Path(pick.stdout.strip()).resolve()
            if edition(app) not in (STORE, STEAM_ID):
                input("That bundle is not Control Ultimate Edition. Press Return.")
                continue
            if app not in apps:
                apps.append(app)
        else:
            app = apps[i]
        store = edition(app) == STORE
        while True:
            if store:
                options = [
                    ("Enable mod",
                     "Install Mac Enhanced and add its launcher to Applications. Open that launcher to play with the mod."),
                    ("Play with mod", "Open the game with Mac Enhanced. Enable the mod first."),
                    ("Disable mod", "Remove Mac Enhanced and its Applications launcher."),
                    ("Play original game", "Open the unmodified Mac App Store game. The mod stays installed for later."),
                    ("Back", "Return to the list of Control installations."),
                ]
            else:
                options = [
                    ("Enable or update mod", "Install or update Mac Enhanced in your Steam copy. Use Steam's Play button after setup."),
                    ("Disable mod", "Restore the original Steam game files saved when you enabled the mod."),
                    ("Check compatibility", "Check whether your Steam build is supported or Mac Enhanced is already enabled."),
                    ("Play from Steam", "Open the game through Steam using its current mod state."),
                    ("Back", "Return to the list of Control installations."),
                ]
            if args.action:
                action = 0 if args.action == "enable" else (2 if store else 1)
            else:
                action = prompt("Mac App Store" if store else "Steam", str(app), options)
            if action is None or action == len(options)-1:
                break
            if store:
                cmd = ([sys.executable, "-B", ROOT/"store_trial.py", ["enable","launch","disable"][action], app] if action < 3 else ["open", app])
                status = ("Enabling the Mac App Store mod", "Preparing to launch Mac Enhanced",
                          "Removing the Mac App Store mod", "Opening the original game")[action]
            elif action == 3:
                cmd = ["open", "steam://rungameid/870780"]
                status = "Opening Control in Steam"
            else:
                cmd = [sys.executable, ROOT/"recipe.py", ["install","restore","preview"][action], "--app", app]
                status = ("Enabling the Steam mod", "Restoring the original Steam game",
                          "Checking Steam compatibility")[action]
            result = run_with_progress(cmd, status, waits_for_game=store and action == 1)
            input(("\nDone." if result == 0 else f"\nFailed (exit status {result}).") + " Press Return.")
            if args.action:
                return

if __name__ == "__main__":
    try:
        main()
    except (KeyboardInterrupt, EOFError):
        pass
