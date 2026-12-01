#!/bin/bash
# Run on the build Mac with the supported game libraries and the macOS 27.2 SDK.
set -euo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd)"
output="${1:?Provide the absolute destination DMG path}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
payload="$work/disk/Mod Files"
mkdir -p "$payload"
(cd "$repo" && git archive HEAD) | tar -xf - -C "$payload"
rm -rf "$payload/packaging"
cat > "$work/disk/Install.command" <<'LAUNCH'
#!/bin/bash
set -eu
cd "$(dirname "$0")/Mod Files"
exec /bin/bash "Control Mac Enhanced.command" "$@"
LAUNCH
chmod +x "$work/disk/Install.command"
cd "$work"
base='https://github.com/astral-sh/python-build-standalone/releases/download/20261124/cpython-3.13.18%2B20261124-aarch64-apple-darwin'
curl -fsSL "$base-install_only_stripped.tar.gz" -o python.tgz
curl -fsSL "$base-pgo%2Blto-full.tar.zst" -o full.tar.zst
shasum -a 256 -c <<'SUMS'
296f0903cccda15a5c9d3d8393cd2204718aeffd9b095a00f812d75c7b1c0967  python.tgz
cbb424442f2f04454984a85c260ec56dcb99b1af3fdafa16c03f492d92212f35  full.tar.zst
SUMS
tar -xzf python.tgz
runtime="$payload/runtime"
mkdir -p "$runtime/bin" "$runtime/lib/python3.13/lib-dynload" "$payload/prebuilt"
cp python/bin/python3.13 "$runtime/bin/python3"
rsync -a --exclude site-packages --exclude __pycache__ --exclude 'config-*' --exclude lib-dynload --exclude ensurepip --exclude tkinter --exclude idlelib python/lib/python3.13/ "$runtime/lib/python3.13/"
tar -xf full.tar.zst -C "$runtime" --strip-components 1 python/licenses
cd "$payload/source"
for edition in Steam AppStore; do
    if [[ "$edition" == Steam ]]; then
        libs="${STEAM_GAME_LIBS:-$HOME/Library/Application Support/Steam/steamapps/common/Control/Game.app/Contents/MacOS}"
        store=0
    else
        libs="${APP_STORE_GAME_LIBS:-/Applications/Control Ultimate Edition.app/Contents/MacOS}"
        store=1
    fi
    MACOSX_DEPLOYMENT_TARGET=27.2 CONTROL_MOD_OUTPUT=ControlMetalFX.dylib CONTROL_STORE_BUILD="$store" CONTROL_GAME_LIBS="$libs" bash build.sh
    mv ControlMetalFX.dylib "$payload/prebuilt/$edition.dylib"
done
cd "$payload"
"$runtime/bin/python3" -B - <<'PY'
import hashlib, json
from pathlib import Path
def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()
libs = Path('prebuilt')
(libs/'checksums.json').write_text(json.dumps({f.name:digest(f) for f in sorted(libs.glob('*.dylib'))}, indent=2)+'\n')
paths = sorted(f for f in Path('.').rglob('*') if f.is_file() and f.name != 'SHA256SUMS')
Path('SHA256SUMS').write_text(''.join(f'{digest(f)}  {f}\n' for f in paths))
PY
hdiutil create -quiet -srcfolder "$work/disk" -volname 'Control Mac Enhanced Standalone' -format UDZO "$output"
