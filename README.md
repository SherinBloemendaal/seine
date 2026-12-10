<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/banner-dark.svg">
  <img alt="Seine: see every device on your network" src="assets/banner-light.svg" width="100%">
</picture>

<br>

<a href="https://github.com/SherinBloemendaal/seine/actions/workflows/ci.yml"><img src="https://github.com/SherinBloemendaal/seine/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
<a href="https://github.com/SherinBloemendaal/seine/releases/latest"><img src="https://img.shields.io/github/v/release/SherinBloemendaal/seine?style=flat-square&color=0A5FD9" alt="Latest release"></a>
<a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-yellow.svg?style=flat-square" alt="License: MIT"></a>
<img src="https://img.shields.io/badge/swift-6.2%2B-F05138.svg?style=flat-square" alt="Swift 6.2+">
<img src="https://img.shields.io/badge/platform-macOS%2026%2B-555555.svg?style=flat-square" alt="macOS 26+">

**Seine** is a small, native macOS app that finds every device on your network and tells you what it is.<br>
Website: [sherin.dev/seine](https://sherin.dev/seine/) · Repo: [github.com/SherinBloemendaal/seine](https://github.com/SherinBloemendaal/seine)

[Install](#-install) · [Highlights](#-highlights) · [How it works](#-how-it-works) · [Tools](#-tools) · [Privacy](#-privacy) · [Shortcuts](#%EF%B8%8F-shortcuts) · [Building](#-building) · [Releasing](#-releasing)

</div>

<br>

## ✨ Highlights

- **Every device, in seconds.** Seine asks every address of your network at once and lists what answers: name, IP address, MAC address, manufacturer and response time.
- **It knows what it found.** A router, a Mac, a phone, a TV, a speaker, a printer, a NAS: Seine works out the kind from the name, the services a device announces and its open ports.
- **It remembers.** Devices stay in the list when they are switched off, with the name you gave them. A device that was never seen before is marked as new.
- **A pane of details.** Click a device for its details, a live ping, a port scan and Wake-on-LAN, in a pane of glass over the list.
- **Notifications.** For a new device on the network, and per device when it goes offline, comes online or changes its IP address.
- **In the menu bar.** What is online, what is new and your favourites at a glance, with a background scan every few minutes if you want one.
- **Tools.** Network info, ping, traceroute, DNS lookup and Wake-on-LAN for any host. See [Tools](#-tools).
- **Native.** SwiftUI with Liquid Glass, for Apple Silicon and Intel, in English and Dutch following the language of macOS.

## 📦 Install

```bash
curl -fsSL https://sherin.dev/seine/install.sh | bash
```

Pin a release with `bash -s`:

```bash
curl -fsSL https://sherin.dev/seine/install.sh | bash -s v0.1.0
```

The script downloads `Seine.zip` from the GitHub release, checks it against `SHA256SUMS`, and installs `Seine.app` into `/Applications` (or `~/Applications` when `/Applications` is not writable; override with `SEINE_INSTALL`). It needs macOS 26 or later and stops on an older system. Run it again to upgrade in place. To uninstall, move `Seine.app` to the Trash.

### Download

Every [release](https://github.com/SherinBloemendaal/seine/releases/latest) has `Seine-<version>.dmg`: open it and drag Seine onto the Applications folder. It runs on Apple Silicon and Intel Macs with macOS 26 or later. The release also has `Seine.zip` (the app on its own) and `SHA256SUMS`, which covers both downloads and the update feed.

### First start

macOS asks once whether Seine may find devices on your local network. Without that permission a scan finds nothing; Seine then says so and points to **System Settings → Privacy & Security → Local Network**.

### Updates

Seine looks for a new release once a day and offers to install it, with **Seine → Check for Updates…** to look right away. Updates come through [Sparkle](https://sparkle-project.org): each one is signed, and Seine installs only updates signed with the release key.

## 🧭 How it works

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/how-it-works-dark.svg">
  <img alt="How a scan goes: every address is asked at once, each answer is recognised, known devices are remembered and new ones marked, and each device can be looked at closer" src="assets/how-it-works-light.svg" width="100%">
</picture>

1. **Scan.** Seine pings every address of the network your Mac is on and reads the Mac's own table of neighbours (ARP), so a device that ignores pings is found too. Bonjour adds what devices announce about themselves.
2. **Recognise.** The name comes from DNS, Bonjour or NetBIOS. Seine also asks every device it finds for its name and services, which is how phones and tablets with a private MAC address get a name, and televisions, speakers and routers give their maker and model over UPnP. The kind of device follows from all of that, plus a short list of well-known ports. The details of a device say what the guess rests on.
3. **Remember.** The devices of every network you scanned are kept on your Mac. A device is recognised by its MAC address, so it keeps its name and its place when its IP address changes.
4. **Look closer.** Click a device for its details. From there you ping it, scan its ports, trace the route to it, open its web page or wake it.

The range is the network of the connection you picked in the sidebar. **Settings → Scanning** takes another range, the methods to use, the timeout per address and how many addresses are asked at once.

## 🧰 Tools

| Tool         | What it does                                                                                          |
| ------------ | ----------------------------------------------------------------------------------------------------- |
| Network Info | Your Mac's address, router, Wi-Fi channel and signal, DNS and DHCP, and whether the internet answers. |
| Ping         | A continuous or counted ping of any host, with minimum, average, maximum, loss and a chart.           |
| Traceroute   | Every router between your Mac and a host, with three timings per hop.                                 |
| DNS Lookup   | A, AAAA, MX, TXT and PTR records, from the system's resolver or a server you pick.                    |
| Wake-on-LAN  | Sends a magic packet to a sleeping device and waits until it answers.                                 |
| Port scan    | In the details of a device: common ports, ports 1 to 1,024, all ports or a list of your own.          |

## 🔒 Privacy

Seine works on your own network and keeps what it finds on your Mac, in `~/Library/Application Support/Seine`. It has no account and no analytics.

| What leaves your network                            | When                                                             |
| --------------------------------------------------- | ---------------------------------------------------------------- |
| One ping to `1.1.1.1`                               | When you open Network Info, to see whether the internet answers. |
| One DNS question to `1.1.1.1` (or `208.67.222.222`) | Only when you press **Show Public IP**.                          |
| The check for a new release                         | Once a day, unless you switch it off in Settings.                |
| What you ask for yourself                           | A ping, traceroute or DNS lookup of a host outside your network. |

## ⌨️ Shortcuts

| Action             | Shortcut |
| ------------------ | -------- |
| Scan the network   | ⌘R       |
| Search the devices | ⌘F       |
| Close the details  | Esc      |
| Show All Devices   | ⌘1       |
| Show Online        | ⌘2       |
| Show Offline       | ⌘3       |
| Show New           | ⌘4       |
| Network Info       | ⌘5       |
| Ping               | ⌘6       |
| Traceroute         | ⌘7       |
| DNS Lookup         | ⌘8       |
| Wake-on-LAN        | ⌘9       |
| Settings           | ⌘,       |

## 🔨 Building

Requires macOS 26 or later and Xcode 26 (Swift 6.2 or later). The one dependency is [Sparkle](https://github.com/sparkle-project/Sparkle), for in-app updates; SwiftPM fetches it and `build-app.sh` puts it in the app.

```bash
./build-app.sh               # build/Seine.app for this Mac
UNIVERSAL=1 ./build-app.sh   # Apple Silicon and Intel in one app
scripts/make-dmg.sh          # build/Seine-<version>.dmg from build/Seine.app
swift test                   # run the tests
```

A local build is signed ad hoc, so it runs without an Apple developer certificate. A build without `SUPublicEDKey` in `Resources/Info.plist` works but cannot update itself; `RELEASE=1 ./build-app.sh` refuses to build without it.

<details>
<summary><b>Project layout</b></summary>

<br>

| Path                      | What it holds                                                                            |
| ------------------------- | ---------------------------------------------------------------------------------------- |
| `Sources/SeineKit`        | Finding devices and what they are, ping, port scan, traceroute, DNS, Wake-on-LAN. No UI. |
| `Sources/Seine`           | The SwiftUI app.                                                                         |
| `Tests/SeineKitTests`     | Tests for SeineKit.                                                                      |
| `Tests/SeineTests`        | Tests for the app.                                                                       |
| `Resources/`              | `Info.plist`, the app icon and the DMG background.                                       |
| `install.sh`              | The install script.                                                                      |
| `art/`                    | The app icon and the DMG background, as SVG.                                             |
| `assets/`                 | The pictures in this README.                                                             |
| `build-app.sh`            | Builds and signs `build/Seine.app`.                                                      |
| `scripts/make-art.sh`     | Turns `art/` into `Resources/AppIcon.icns` and the DMG background.                       |
| `scripts/make-dmg.sh`     | Builds `Seine-<version>.dmg` with [dmgbuild](https://github.com/dmgbuild/dmgbuild).      |
| `scripts/make-appcast.sh` | Signs the DMG and writes the signed Sparkle feed `appcast.xml`.                          |
| `release-notes/`          | The notes of every release; the rules are in `.agents/release-notes.md`.                 |

</details>

## 🚀 Releasing

Releases are built by GitHub Actions. For version `X.Y.Z`:

1. Write `release-notes/vX.Y.Z.md`, following [.agents/release-notes.md](.agents/release-notes.md).
2. Set `CFBundleShortVersionString` and `CFBundleVersion` in `Resources/Info.plist` to `X.Y.Z`.
3. Commit both as `chore(release): release X.Y.Z`.
4. Tag that commit `vX.Y.Z` and push the commit and the tag.

```bash
git commit -m "chore(release): release X.Y.Z"
git tag vX.Y.Z
git push origin main vX.Y.Z
```

The [Release workflow](.github/workflows/release.yml) then tests, builds a universal `Seine.app`, and publishes `Seine-X.Y.Z.dmg` and `Seine.zip` with `SHA256SUMS`, plus `appcast.xml`: the update feed the app reads, signed by `scripts/make-appcast.sh`. The feed points at the DMG; `Seine.zip` is what the install script downloads. The notes file becomes the text of the GitHub release and of the app's update window. A tag with a suffix, like `v1.2.0-beta.1`, is published as a prerelease, which the installed apps do not pick up.

### Update signing key

Seine installs only updates signed with one EdDSA key, which is never replaced: without it no further update can be published.

| Where                                     | What                                                 |
| ----------------------------------------- | ---------------------------------------------------- |
| `SUPublicEDKey` in `Resources/Info.plist` | The public key. A release build fails without it.    |
| Repository secret `SPARKLE_PRIVATE_KEY`   | A copy of the private key, for the Release workflow. |

`scripts/make-appcast.sh` reads the key from `SPARKLE_PRIVATE_KEY`, or from 1Password when `SPARKLE_KEY_ITEM` holds its reference.

### Developer ID and notarization

With the six `APPLE_…` repository secrets the Release workflow signs the app and the DMG with a Developer ID, with the hardened runtime, and has Apple notarize the DMG; Apple's ticket is stapled to the DMG and to the app in `Seine.zip`. Without any of them the release is ad-hoc signed and not notarized. With only some of them it fails. The secrets and what each holds are listed at the top of the [Release workflow](.github/workflows/release.yml).

## 📄 License

MIT. See [LICENSE](LICENSE).
