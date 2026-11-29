<p align="center"><img src="assets/icon.png" width="120" alt="Pickup"></p>

# Pickup

Sleep tracking that starts when your phone goes down and ends when you pick it up.

## Install

SideStore → Sources → **+** → paste:

```
https://raw.githubusercontent.com/sieradni/pickup/main/source.json
```

iOS 17+. SideStore re-signs the build with your own certificate, so Health access works. Refresh before the 7-day expiry like any sideloaded app.

## How a night is measured

| Signal | Used for |
| --- | --- |
| Motion history: the phone stops moving | bedtime, including nights you never opened the app for |
| Motion history: the phone starts moving again | wake time |
| Marked bedtime, or the last time the phone was used | bedtime when motion is unavailable |
| A background probe aimed at your usual wake time, else the next app open | wake time when motion is unavailable |
| Apple Health sleep samples | stages and correcting the window |

A night is only counted when the phone went down at night and came back after at least three hours. A night you marked is never overruled by an inferred one. Motion history is read each launch, since iOS keeps seven days of it. Anything the app gets wrong is two taps from correct.

The regularity figure is the Sleep Regularity Index: the chance that any 5-minute window 24 hours apart holds the same sleep/wake state. It rides out split sleeps and shifted schedules instead of assuming a normal night.

Data stays on the phone, plus Health if you allow it.

## Build

Xcode 16 and [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```
brew install xcodegen
xcodegen generate
open Pickup.xcodeproj
```

Every push to `main` builds on GitHub Actions, publishes `Pickup.ipa` to the `v<version>` release, and syncs `source.json`. Bump `MARKETING_VERSION` in `project.yml` to ship.

```
Pickup/Core   models, persistence, motion and pickup detection, Health, statistics
Pickup/UI     screens and the timeline renderer
Support       Info.plist and entitlements
scripts       release manifest sync
```
