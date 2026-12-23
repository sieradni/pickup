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
and Now, Trends, Log and the editor are complete on their own. The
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

## How sleep is measured

| Signal | Used for |
| --- | --- |
| Motion history: the phone lies still | bedtime, including nights you never opened the app for |
| Motion history: the phone is picked up and used | wake time |
| Motion history: handling or steps inside a night | awake time inside it, so a trip out of bed does not cut the night in two |
| A daytime rest of 45 minutes to three hours, or of five hours and more | one question on Now: were you asleep? |
| Pickup opened, or the phone unlocked at the background probe, inside a sleep | a short awake period, after the first half hour |
| The Going to sleep button, or the last time the app was used | bedtime when motion is unavailable |
| A background probe near your usual wake, else the next time you open the app | wake time when motion is unavailable |
| Apple Health sleep samples (Health build only) | stages and correcting the window |

**You do not have to open the app.** iOS keeps seven days of motion history, and
Pickup reads it whenever it runs: at a background probe near your usual wake
time, and each time you open it. Opening it at 14:00, or five days later, records
the same nights as opening it the moment you got up. Motion access is asked for
by a card on Now, and never before you press its button.

**A night** starts when the phone goes still from 19:00 on and lasts at least
three hours. Scrolling in bed is not sleep: the phone has to lie still, not just
stay in one place. An evening on the sofa is left out, unless the stillness runs
on into your usual bedtime. Being up for as long as 45 minutes before 06:00
stays inside the night as awake time, and as long as 90 minutes if the phone
never left the bedside. After 06:00 a pickup ends the night, unless the phone
soon goes still again for another hour and a half: that is a lie-in.

**By day** a still phone proves little. A desk, a sofa and a nap look the same,
so the longest rest of the day becomes one question. Nothing is stored, counted
or sent to Health until you say yes, and no means that day is not asked about
again. A sleep of five hours or more that starts by day, as after a night shift,
is asked about too when the day has no night. After three such days in two weeks
it counts as your habit and is recorded without asking.

**Without motion access** the times come from the button and from when the
app is open. If you open it long after your usual wake, that moment is not taken
for the wake: Pickup uses your usual time and labels the night *Estimated*.

**The Going to sleep button** is optional. It fixes the bedtime, and the wake still comes
from motion when you forget to press it again. Pressing it a second time within
20 minutes cancels it and records nothing.

iOS does not show a background app what other apps do, so awake time is a lower
bound, not a full record. The background probe runs when iOS allows it; when it
does not, the night is recorded the next time you open the app.

### Correcting it

Now shows what was recorded and how the app knows, with *Looks right* and
*Adjust*. A time you entered or corrected is never overruled. Sessions can be
added from Now or Log on any date, starting from the app's best guess. Changing a
time in the editor puts it on the right side of midnight, and the session becomes
a night or a nap by its length. Deleting can be undone for a few seconds, and a
deleted window is not detected again. The menu in Log clears everything the app
detected, or only the naps.

**Morning summary**, off until you turn it on in Settings, sends one quiet
notification once a night has been recorded in the background.

Trends counts days rather than nights: the daily average, the shortfall and the
regularity all include naps.

The regularity figure is the Sleep Regularity Index: the chance that any
5-minute window 24 hours apart holds the same sleep/wake state. It rides out
split sleeps, naps and shifted schedules instead of assuming a normal night.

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
`PickupHealth.ipa` to a `v<version>` release and syncs `source.json` to the
free-signed build.

A push to a `preview/` branch runs the same checks and builds, then walks through
the app in a simulator on made-up sleep and keeps a picture of every screen as
the `screens` artifact. It publishes nothing.

The version is bumped by the pipeline, so a push never republishes one that has
already shipped: `scripts/version.py` takes the higher of `MARKETING_VERSION`
in `project.yml` and the newest release tag, and increments the patch. Push a
version newer than the last release to name one yourself — raise the minor or
major in `project.yml` before pushing — and expect every other push to ship a
patch. The pipeline commits its bump back to `main` with `[skip ci]`.

```
Pickup/Core   models, persistence, motion and pickup detection, Health, statistics
Pickup/UI     screens and the timeline renderer
PickupChecks  executed checks for the store, detection, colour, provenance and user-scenario rules
PickupTour    a walk through every screen, for pictures
Support       Info.plists and entitlements for each configuration
scripts       release manifest sync, design guard
```
