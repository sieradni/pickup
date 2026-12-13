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

## How sleep is measured

| Signal | Used for |
| --- | --- |
| Motion history: the phone stops moving | bedtime, including nights you never opened the app for |
| Motion history: the phone starts moving again | wake time |
| Motion history: short movement inside a night | awake time inside the session, so a trip out of bed does not cut the night in two |
| A rest under three hours, by day | a possible nap, offered once, when it lasts at least 45 minutes |
| Pickup opened, or the phone unlocked at the background probe, inside a sleep | a short awake period inside the session, after the first half hour |
| Marked bedtime, or the last time the phone was used | bedtime when motion is unavailable |
| A background probe aimed at your usual wake time, else the next app open | wake time when motion is unavailable |
| Apple Health sleep samples (Health build only) | stages and correcting the window |

Sessions are first-class: a night, and as many naps as the day holds. One is
only a night when the phone went down in the evening and came back after at
least three hours; a shorter daytime rest is a nap. A session you marked is
never overruled by an inferred one, and sessions are told apart by their
windows rather than by the day, so a nap can sit beside the night it followed.
Motion history is read each launch, since iOS keeps seven days of it, and any
rest of twenty minutes or more is classified; a daytime rest is offered only
from forty-five minutes. Anything the app gets wrong is
two taps from correct, and a session can be typed in by hand from Log: the +
button, the add row under a day, or any day shown as having no sleep. Deleting
asks first and can be undone from any screen, and a removed window is
remembered, so neither Motion nor Health offers it back at the next launch. The
editor has a Night/Nap switch, bed, wake, time asleep and a note.

A night stays one record when it is interrupted. Movement of up to forty-five
minutes inside a night already under way — a trip to the bathroom — is kept as
awake time instead of splitting the sleep, so the hours before it are not
thrown away, as long as the phone settles again by 06:00. Movement after that,
or for longer than forty-five minutes, ends the night as it always did: a phone
left on a table after getting up is not more sleep. Phone use counts the same
way: when Pickup is opened, or the background probe finds the phone unlocked,
at least half an hour after bed and well before your usual wake, that moment
is an awake period inside the night rather than the wake that ends it. The
first half hour is taken as falling asleep, so it adds no awake time.
Opening the app at 03:00 keeps the night that began at 23:00, and the session
it closes says how long you were awake inside it. iOS does not show a
background app what other apps do, so this is a lower bound on awake time, not
a full record of it. A bedtime from 19:00 counts as a night, and a daytime rest
that ends after 21:00 is the evening, not a nap.

Motion writes nights; it asks about naps. A still phone by day is not proof of
sleep — a desk, a sofa and a nap look the same — so the day's longest rest of
forty-five minutes or more becomes one question on Now: add it, or say no and
that day is not asked about again. Nothing is stored, counted, sent to Health
or shown in the Log until it is added, so a day of short checks cannot fill the
log with naps. Naps you add yourself, and naps from Apple Health, are stored as
before, and a day can still hold as many naps as you enter. A short rest that
starts before midnight and ends after it is a nap on the day it ended, so a
late doze is not lost to the calendar.

Two shapes still fall outside these rules. A sleep that starts between 06:00
and 19:00 — a night shift, for example — is not recorded as a night unless you
enter it. And a phone that sits still on a table during the day can be offered
as a nap; one question a day keeps that cheap, and a no keeps it out.

Every session the app detected can be cleared in bulk: Log says how many there
are, and Clean up removes all of them or only the naps, after one question.
Sessions typed in by hand and sessions from Apple Health are kept, the removed
windows are not detected again, and one Undo restores the lot.

A new session opens on the app's own guess rather than a fixed 23:00: the middle
of your recent nights, your last night, or the last time you used the phone,
with one tap to swap between them and a nudge either way on each time. Now says
when a session was added automatically, offers to adjust or accept it, and stops
asking once it has been looked at.

The Now screen lists today's sessions in order and totals them, the Log shows
every session of a day, and Trends counts a day rather than a night: the daily
average, the deficit and the regularity index all include naps.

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
Support       Info.plists and entitlements for each configuration
scripts       release manifest sync, design guard
```
