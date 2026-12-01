#!/bin/bash
set -eu
cd "$(dirname "$0")"
python=/usr/bin/python3
if [[ -d runtime ]]; then python=./runtime/bin/python3; fi
exec "$python" -B installer_menu.py --action disable "$@"
