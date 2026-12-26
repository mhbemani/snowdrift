#!/bin/zsh
# Runs the headless checks on the test laptop (after ./sync.sh). PowerShell, because cmd doesn't wait
# for a GUI-subsystem exe or show its output; piping makes it do both.
set -eo pipefail
cd "$(dirname "$0")"
ssh -o BatchMode=yes omen 'powershell -NoProfile -Command "$ErrorActionPreference=\"Stop\"; cd F:\snowdrift; $e=\".\target\release\snowdrift.exe\"; & $e --selftest | Out-String; if ($LASTEXITCODE) { exit 1 }; & $e --track-test | Out-String; if ($LASTEXITCODE) { exit 1 }; & $e --render-test F:\snowdrift\render.bmp | Out-String; if ($LASTEXITCODE) { exit 1 }; \"all checks passed\""' 2>&1 | sed -E '/post-quantum|store now|upgraded/d'
