#!/bin/zsh
# Compare the packaged app with Smart Battery Saver on and off, without changing
# the installed app, the user's preferences, or the Mac's power settings.
set -euo pipefail

seconds=${2:-60}
if (( $# < 1 || $# > 2 )) || [[ ! -x "$1/Contents/MacOS/Snowdrift" || $seconds != <1-3600> ]]; then
  echo 'Usage: bench-battery.sh /path/to/Snowdrift.app [seconds per run, 1–3600]' >&2
  exit 2
fi

domain="com.mhbemani.snowdrift.bench-$(uuidgen)"
tmp=$(mktemp -d)
cleanup() {
  defaults delete "$domain" 2>/dev/null || true
  rm -rf "$tmp"
}
trap cleanup EXIT
app="$tmp/Snowdrift.app"
ditto "$1" "$app"
plutil -replace CFBundleIdentifier -string "$domain" "$app/Contents/Info.plist"
codesign --force --options runtime --timestamp=none --sign - "$app"
defaults write "$domain" santaVisits -bool NO

for saver in YES NO; do
  defaults write "$domain" smartBatterySaver -bool "$saver"
  "$app/Contents/MacOS/Snowdrift" --bench "$seconds" --log
done
