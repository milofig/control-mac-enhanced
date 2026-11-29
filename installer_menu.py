"""Terminal interface for Control: Mac Enhanced."""
import curses
import argparse
import plistlib
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent
STEAM = Path.home() / "Library/Application Support/Steam/steamapps/common/Control/Game.app"
STORE = "com.remedygames.control-ue"
STEAM_ID = STORE + "-steam"

def edition(app):
    try:
        with (app / "Contents/Info.plist").open("rb") as stream:
            return plistlib.load(stream).get("CFBundleIdentifier")
    except (OSError, ValueError):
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
        count = max(1, height - 9)
        first = max(0, index - count + 1)
        for i in range(first, min(len(options), first + count)):
            line(6+i-first, ("  > " if i == index else "    ") + options[i],
                 curses.A_REVERSE if i == index else 0)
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
        names = ["Mac App Store" if edition(p) == STORE else "Steam" for p in apps]
        i = prompt("Choose your installation", (args.action.capitalize() + " mod") if args.action else "", names + ["Browse for Control…", "Quit"])
        if i is None or i == len(names)+1:
            return
        if i == len(names):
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
                options = ["Enable App Store graphics trial", "Launch enhanced", "Disable mod", "Launch original", "Back"]
            else:
                options = ["Enable mod", "Disable mod and restore original", "Preview stock installation", "Launch from Steam", "Back"]
            if args.action:
                action = 0 if args.action == "enable" else (2 if store else 1)
            else:
                action = prompt("Mac App Store · development build" if store else "Steam", str(app), options)
            if action is None or action == len(options)-1:
                break
            if store:
                cmd = ([sys.executable, "-B", ROOT/"store_trial.py", ["enable","launch","disable"][action], app] if action < 3 else ["open", app])
            elif action == 3:
                cmd = ["open", "steam://rungameid/870780"]
            else:
                cmd = [sys.executable, ROOT/"recipe.py", ["install","restore","preview"][action], "--app", app]
            result = subprocess.run(cmd)
            input(("Done." if result.returncode == 0 else f"Exited with status {result.returncode}.") + " Press Return.")
            if args.action:
                return

if __name__ == "__main__":
    try:
        main()
    except (KeyboardInterrupt, EOFError):
        pass
