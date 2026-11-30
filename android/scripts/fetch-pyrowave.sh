#!/bin/bash
# Fetches PyroWave (MIT, https://github.com/Themaister/pyrowave) at a pinned commit,
# plus the small part of Granite it needs, into android/third_party/pyrowave.
# The Gradle build compiles it (CMake + NDK) only when this checkout exists, so a
# build without it still works; the app then reports PyroWave as unavailable.
set -euo pipefail
PYROWAVE_COMMIT=a32b05e03d70826b19d4d11ff74fe166ed74371b
cd "$(dirname "$0")/.."
mkdir -p third_party
if [ ! -d third_party/pyrowave/.git ]; then
    git clone --quiet https://github.com/Themaister/pyrowave.git third_party/pyrowave
fi
cd third_party/pyrowave
git fetch --quiet origin "$PYROWAVE_COMMIT" 2>/dev/null || git fetch --quiet origin
git checkout --quiet "$PYROWAVE_COMMIT"
bash checkout_granite.sh > /dev/null
echo "PyroWave $PYROWAVE_COMMIT ready in android/third_party/pyrowave"
