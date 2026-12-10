#!/usr/bin/env bash
# Builds Seine.app into ./build. Ad-hoc signed by default, so it runs without a developer certificate.
#
#   SIGN_IDENTITY   the code signing identity, such as "Developer ID Application: Name (TEAMID)" from a
#                   keychain in the search list. Then everything is signed with the hardened runtime and a
#                   secure timestamp, as notarization requires. Default "-": an ad-hoc signature.
#   VERSION=1.2.0   sets the version shown in Finder and About (default: the one in Resources/Info.plist)
#   UNIVERSAL=1     builds for Apple Silicon and Intel in one app (used for releases)
#   RELEASE=1       refuses to build without SUPublicEDKey in Resources/Info.plist: an app released
#                   without the update key can never install an update
set -euo pipefail

cd "$(dirname "$0")"

info="Resources/Info.plist"

# The public half of the Sparkle update key. A build for this Mac works without it (the updater
# stays off); a release must have it.
if ! plutil -extract SUPublicEDKey raw "$info" >/dev/null 2>&1; then
    if [ "${RELEASE:-0}" = "1" ]; then
        echo "build-app: $info has no SUPublicEDKey. A release build needs the public Sparkle key;" >&2
        echo "build-app: see \"Update signing key\" in README.md." >&2
        exit 1
    fi
    echo "build-app: warning: $info has no SUPublicEDKey, so this build cannot update itself" >&2
fi

arch_flags=()
if [ "${UNIVERSAL:-0}" = "1" ]; then
    arch_flags=(--arch arm64 --arch x86_64)
fi

swift build -c release --product Seine ${arch_flags[@]+"${arch_flags[@]}"}
bin_path="$(swift build -c release --product Seine ${arch_flags[@]+"${arch_flags[@]}"} --show-bin-path)"
binary="$bin_path/Seine"

app="build/Seine.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Frameworks"
cp "$binary" "$app/Contents/MacOS/Seine"
# Sparkle (the updater) ships as a framework; ditto keeps its symlinks intact.
ditto "$bin_path/Sparkle.framework" "$app/Contents/Frameworks/Sparkle.framework"
# The app finds the framework through this search path. Package.swift may already set it, and
# adding it twice is an error.
load_commands="$(otool -l "$app/Contents/MacOS/Seine")"
if ! grep -q "path @executable_path/../Frameworks " <<<"$load_commands"; then
    install_name_tool -add_rpath "@executable_path/../Frameworks" "$app/Contents/MacOS/Seine"
fi
# Resource bundles SwiftPM made for the targets (translations and other resources), if any.
for bundle in "$bin_path"/*.bundle; do
    [ -d "$bundle" ] || continue
    ditto "$bundle" "$app/Contents/Resources/$(basename "$bundle")"
done
cp "$info" "$app/Contents/Info.plist"
cp Resources/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"

if [ -n "${VERSION:-}" ]; then
    plutil -replace CFBundleShortVersionString -string "$VERSION" "$app/Contents/Info.plist"
    plutil -replace CFBundleVersion -string "$VERSION" "$app/Contents/Info.plist"
fi
version="$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"

# Sign what is nested before the app: signing the app seals everything inside it. Sparkle's
# helpers go innermost first, as its documentation describes for signing it by hand. Sparkle comes
# ad-hoc signed; with a Developer ID every part is re-signed by the same team, which also lets the
# hardened runtime load the framework without weakening library validation.
identity="${SIGN_IDENTITY:--}"
sign_flags=(--force --sign "$identity")
if [ "$identity" != "-" ]; then
    sign_flags+=(--options runtime --timestamp)
fi
sparkle="$app/Contents/Frameworks/Sparkle.framework/Versions/B"
codesign "${sign_flags[@]}" "$sparkle/XPCServices/Installer.xpc"
codesign "${sign_flags[@]}" --preserve-metadata=entitlements "$sparkle/XPCServices/Downloader.xpc"
codesign "${sign_flags[@]}" "$sparkle/Autoupdate"
codesign "${sign_flags[@]}" "$sparkle/Updater.app"
codesign "${sign_flags[@]}" "$app/Contents/Frameworks/Sparkle.framework"
codesign "${sign_flags[@]}" "$app"
codesign --verify --deep --strict "$app"
if [ "$identity" = "-" ]; then
    echo "Built $app ($version), ad-hoc signed"
else
    echo "Built $app ($version), signed by $identity"
fi
