#!/bin/bash
set -eu
.venv/bin/python generate.py
cp .venv/lib/python*/site-packages/localdive*.dist-info/licenses/LICENSE Notices/localdive-LICENSE
export PYINSTALLER_CONFIG_DIR="$PWD/build/cache"
.venv/bin/pyinstaller --noconfirm --paths upstream/freefall/src --log-level WARN --onedir worker.py
