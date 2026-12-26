#!/bin/zsh
# Copies the Windows sources to the test laptop (F:\snowdrift\src) and builds there.
set -eo pipefail
cd "$(dirname "$0")"
ssh -o BatchMode=yes omen 'powershell -NoProfile -Command "New-Item -ItemType Directory -Force F:\snowdrift\src\src,F:\snowdrift\src\assets | Out-Null"' 2>/dev/null
scp -q -o BatchMode=yes Cargo.toml build.rs build.ps1 omen:F:/snowdrift/src/
scp -q -o BatchMode=yes src/*.rs omen:F:/snowdrift/src/src/
scp -q -o BatchMode=yes assets/* omen:F:/snowdrift/src/assets/
ssh -o BatchMode=yes omen 'powershell -NoProfile -ExecutionPolicy Bypass -File F:\snowdrift\src\build.ps1' 2>&1 | sed -E '/post-quantum|store now|upgraded/d'
