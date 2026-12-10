#!/usr/bin/env bash
# Writes build/appcast.xml, the feed the app's updater (Sparkle) reads, for build/Seine-VERSION.dmg, and
# signs both the DMG and the feed, so the app only installs updates made by this script.
# Run ./build-app.sh and scripts/make-dmg.sh first.
#
#   SPARKLE_PRIVATE_KEY   the private EdDSA key; without it the key is read from 1Password (needs `op`)
#   SPARKLE_KEY_ITEM      the 1Password reference of that key, such as op://Vault/item/password
#   NOTES_HTML            a file with the release notes as HTML, shown in the update window
#                         (default: the feat and fix commits since the previous release)
#   DOWNLOAD_URL          where the DMG is published (default: the GitHub release of the version)
#
# Each release attaches its appcast.xml; the app reads the one of the latest release.
set -euo pipefail

cd "$(dirname "$0")/.."

app="build/Seine.app"
feed="build/appcast.xml"
repo="SherinBloemendaal/seine"
plist="$app/Contents/Info.plist"
[ -f "$plist" ] || { echo "make-appcast: $app is missing; run ./build-app.sh first" >&2; exit 1; }
# An app without the public key cannot check any update, so a feed for it is of no use.
plutil -extract SUPublicEDKey raw "$plist" >/dev/null 2>&1 \
    || { echo "make-appcast: $app has no SUPublicEDKey; build it with RELEASE=1 ./build-app.sh" >&2; exit 1; }
short_version="$(plutil -extract CFBundleShortVersionString raw "$plist")"
dmg_name="Seine-$short_version.dmg"
dmg="build/$dmg_name"
[ -f "$dmg" ] || { echo "make-appcast: $dmg is missing; run scripts/make-dmg.sh first" >&2; exit 1; }

# The copy of Sparkle's tools that swift build downloaded, checked against the package's checksum.
sign_update="$(find .build/artifacts -path '*/Sparkle/bin/sign_update' -type f | head -n 1)"
[ -x "$sign_update" ] || { echo "make-appcast: sign_update not found; run ./build-app.sh first" >&2; exit 1; }

# The key lives only in 1Password; CI gets a copy as the SPARKLE_PRIVATE_KEY secret.
if [ -z "${SPARKLE_PRIVATE_KEY:-}" ]; then
    [ -n "${SPARKLE_KEY_ITEM:-}" ] || { echo "make-appcast: set SPARKLE_PRIVATE_KEY, or SPARKLE_KEY_ITEM to the key's 1Password reference" >&2; exit 1; }
    SPARKLE_PRIVATE_KEY="$(op read "$SPARKLE_KEY_ITEM")"
fi
[ -n "$SPARKLE_PRIVATE_KEY" ] || { echo "make-appcast: the Sparkle private key is empty" >&2; exit 1; }

sign() {
    printf '%s' "$SPARKLE_PRIVATE_KEY" | "$sign_update" --ed-key-file - "$@"
}

escape() {
    sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'
}

build_version="$(plutil -extract CFBundleVersion raw "$plist")"
minimum_system="$(plutil -extract LSMinimumSystemVersion raw "$plist")"
download_url="${DOWNLOAD_URL:-https://github.com/$repo/releases/download/v$short_version/$dmg_name}"

if [ -n "${NOTES_HTML:-}" ]; then
    # What's new: the written release notes (release-notes/<tag>.md), already turned into HTML.
    [ -s "$NOTES_HTML" ] || { echo "make-appcast: $NOTES_HTML is missing or empty" >&2; exit 1; }
    notes="$(cat "$NOTES_HTML")"
    case "$notes" in
        *"]]>"*) echo "make-appcast: $NOTES_HTML contains ]]>, which would end the feed's description early" >&2; exit 1 ;;
    esac
else
    # What's new: the feat and fix commits since the previous release, without their prefix.
    previous="$(git describe --tags --abbrev=0 --match 'v*' "v$short_version^" 2>/dev/null || true)"
    range="${previous:+$previous..}v$short_version"
    items="$(git log --format=%s "$range" 2>/dev/null \
        | grep -E '^(feat|fix)(\(.+\))?: ' \
        | sed -E 's/^[a-z]+(\([^)]*\))?: //' \
        | escape \
        | perl -pe 's|^(.)(.*)$|<li>\u$1$2</li>|' || true)"
    [ -n "$items" ] || items="<li>Small improvements.</li>"
    notes="<ul>
$items
</ul>"
fi

signature="$(sign -p "$dmg")"
length="$(stat -f %z "$dmg")"

cat > "$feed" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
    <channel>
        <title>Seine</title>
        <link>https://github.com/$repo</link>
        <item>
            <title>Seine $short_version</title>
            <pubDate>$(LC_ALL=C date -u "+%a, %d %b %Y %H:%M:%S +0000")</pubDate>
            <sparkle:version>$build_version</sparkle:version>
            <sparkle:shortVersionString>$short_version</sparkle:shortVersionString>
            <sparkle:minimumSystemVersion>$minimum_system</sparkle:minimumSystemVersion>
            <sparkle:fullReleaseNotesLink>https://github.com/$repo/releases/tag/v$short_version</sparkle:fullReleaseNotesLink>
            <description><![CDATA[
<h2>What's new in Seine $short_version</h2>
$notes
            ]]></description>
            <enclosure url="$download_url" length="$length" type="application/x-apple-diskimage"
                       sparkle:edSignature="$signature"/>
        </item>
    </channel>
</rss>
EOF

sign "$feed"
echo "Built $feed ($short_version)"
