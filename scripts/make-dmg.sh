#!/usr/bin/env bash
# Builds build/Seine-VERSION.dmg from build/Seine.app: the app, an Applications link and the
# drag-to-install background. Run ./build-app.sh first.
#
#   VERSION=1.2.0   names the file Seine-1.2.0.dmg and the disk "Seine 1.2.0"
#                   (default: the version build-app.sh put in the app)
#
# Uses dmgbuild, which writes the window layout itself, so it works without a Finder session
# (in CI too). It is installed into build/dmgbuild-venv on first use.
set -euo pipefail

cd "$(dirname "$0")/.."

dmgbuild_version="1.6.7"
app="build/Seine.app"
[ -d "$app" ] || { echo "make-dmg: $app is missing; run ./build-app.sh first" >&2; exit 1; }

venv="build/dmgbuild-venv"
if [ ! -x "$venv/bin/dmgbuild" ]; then
    python3 -m venv "$venv"
    "$venv/bin/pip" install --quiet "dmgbuild==$dmgbuild_version"
fi

VERSION="${VERSION:-$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")}"
volume_name="Seine $VERSION"
dmg="build/Seine-$VERSION.dmg"
# One DMG at a time, so the feed and the release never pick up an older one.
rm -f build/Seine.dmg build/Seine-*.dmg
"$venv/bin/dmgbuild" -s scripts/dmg-settings.py -D app="$app" "$volume_name" "$dmg"
echo "Built $dmg"
