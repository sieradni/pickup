<p align="center"><img src="assets/icon.png" width="120" alt="Pickup"></p>

# Pickup

Sleep tracking that starts when your phone goes down and ends when you pick it up.

## Install

SideStore → Sources → **+** → paste:

```
https://raw.githubusercontent.com/sieradni/pickup/main/source.json
```

That installs `Pickup.ipa`, which carries **no HealthKit entitlement**. It signs
and installs on a free Apple ID. Nights come from motion history and phone use,
and Now, Trends, Log and the nightly editor are complete on their own. The
Settings sheet shows no Health rows, because there is nothing behind them.

`PickupHealth.ipa`, attached to the same release, adds Health read and write:
sleep stages, nights you never tracked, and every detected night written back.
Install it manually from the release page if your Apple ID can provision
HealthKit — in practice a paid developer account, with SideStore requesting the
capability for this app. Free Apple IDs cannot register HealthKit, and a build
that declares the entitlement fails to install on a profile that lacks it. That
is why it is a separate build and not the default.

Both builds are ad-hoc signed here and re-signed by SideStore on install. Either
one stops launching after 7 days unless SideStore refreshes it.

## How a night is measured

| Signal | Used for |
| --- | --- |
| Motion history: the phone stops moving | bedtime, including nights you never opened the app for |
| Motion history: the phone starts moving again | wake time |
| Marked bedtime, or the last time the phone was used | bedtime when motion is unavailable |
| A background probe aimed at your usual wake time, else the next app open | wake time when motion is unavailable |
| Apple Health sleep samples (Health build only) | stages and correcting the window |

A night is only counted when the phone went down at night and came back after at
least three hours. A night you marked is never overruled by an inferred one.
Motion history is read each launch, since iOS keeps seven days of it. Anything
the app gets wrong is two taps from correct, and a night can be typed in by
hand from Log: the + button, or any day shown as having no night, opens the
editor for bed, wake, time asleep and a note.

The regularity figure is the Sleep Regularity Index: the chance that any
5-minute window 24 hours apart holds the same sleep/wake state. It rides out
split sleeps and shifted schedules instead of assuming a normal night.

Data stays on the phone, plus Health if you install the Health build and allow
it. Nights the app writes are tagged with their own identifier, so the app never
reads its own writes back as Health data, and editing or deleting a night there
updates the Health copy it owns.

## Build

Xcode 16 and [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```
brew install xcodegen
xcodegen generate
open Pickup.xcodeproj
```

| Configuration | Entitlements | Info.plist | What it is |
| --- | --- | --- | --- |
| `Release` | none | `Support/Info.plist` | the free-signed build, no HealthKit |
| `ReleaseHealth` | `Support/PickupHealth.entitlements`, `HEALTHKIT` flag | `Support/InfoHealth.plist` | Health read and write |

Every push to `main` runs `xcodebuild test` for the check suite, the design
guard, and both configurations, then publishes `Pickup.ipa` and
`PickupHealth.ipa` to the `v<version>` release and syncs `source.json` to the
free-signed build. Bump `MARKETING_VERSION` in `project.yml` to ship.

```
Pickup/Core   models, persistence, motion and pickup detection, Health, statistics
Pickup/UI     screens and the timeline renderer
PickupChecks  executed checks for the detection, colour and provenance rules
Support       Info.plists and entitlements for each configuration
scripts       release manifest sync, design guard
```
