# Friction: a screen dimmer for Mac

Friction is a menu-bar app that dims and blurs your Mac's screen during blocks of time you've planned to spend away from the computer, such as a workout or an errand. It doesn't lock the Mac. It makes the screen unpleasant enough that stepping away is easier than staying. It's a "brain hack" that I've found effective for getting in blocks of exercise during the work week.

You plan a block by putting an event on your calendar and starting its title with a marker you choose, which can be any emoji or word. For example, with 🛑 as the marker, an event titled "🛑 Workout" is a block. Friction warns you before it starts, fades the screen when it does, and gives you a small, limited budget of ways out.

Inspired by [Brick](https://getbrick.com/), which similarly adds friction (for example, to mindless scrolling at bedtime) to effectively change behavior.

The Friction app is a personal project by Ben Buckman. It isn't affiliated with any other app of the same name, or with any other company/employer.

The app's code is written by Claude Code with Ben at the keyboard.

## Why it works this way

On iPhone, apps can block other apps through Apple's Screen Time interfaces. Those interfaces don't exist for blocking on the Mac: `ManagedSettingsStore`, `AuthorizationCenter`, and `DeviceActivityCenter` are unavailable there. So a Mac app has to make its own friction. Friction dims the screen, because that works over every app, including full-screen ones.

It's friction, not security. You administer your own Mac, so you can always get around it. Friction's job is to make getting around it a deliberate act, and to keep a record when you do.

## Planning a block

Put an event on a calendar that Friction follows, with a title that starts with your marker. The marker is a setting. It can be any emoji or word, such as `[block]`. These examples use the default, 🛑:

- `🛑 🏃 Run`
- `🛑 yoga`
- `🛑 Errands`

Friction reads your calendars through macOS, so it works with any account the Calendar app shows, such as iCloud or Google. In **Settings → Calendar** you choose:

- **Which calendars to follow.** Each Mac chooses its own. If one Mac follows a calendar the others don't, a block there dims only that Mac.
- **The marker.** An emoji or a word.
- **How long a block dims.** The whole event, or only its first N minutes, which is often enough to get you out of the chair.
- **When to warn you.** A list of minutes before each block, `15, 10, 5, 1` by default.

All-day, canceled, and declined events don't count. One event that appears on two followed calendars counts once.

## During a block

At the start time, the dimming fades in over 2 minutes. A card at the top of the screen shows what's happening and offers the ways out:

- **Snooze 30 minutes,** twice a day.
- **Undim this block,** once a week, when the day's snoozes are used up.
- **I did my workout,** on an exercise or meditation block, on the honor system.

Each one asks for a reason, which goes in a log. When the budget is used up, the screen stays dim until the block's dimming ends.

## What makes it hard to dodge

- **Cooling off:** a block you delete less than an hour before it starts still runs. A block you move in that hour costs a snooze.
- **Locked settings:** from an hour before a block until its dimming ends, the settings can't be changed.
- **One budget across your Macs:** through iCloud, or over the local network with a pairing code, for a Mac without iCloud. A snooze on one Mac snoozes the others' blocks too.
- **Relaunch:** with **Keep Friction running** on, macOS restarts Friction within seconds if it quits.
- **A log:** every escape and every way around a block is recorded, with a weekly summary.

The rules are in [DESIGN.md](DESIGN.md).

## How it dims

Three layers, which you can combine and adjust in **Settings → Dimming**, with a preview:

| Layer | What it does | Default |
|---|---|---|
| Blur overlay | A click-through window that blurs everything behind it | On, 69% |
| Dark overlay | A click-through black window above the blur | On, 75% |
| Color curve | Scales each display's color output | Off |

The overlays are marked so that screenshots and screen shares leave them out, and the color curve isn't captured. That was checked with macOS's `screencapture` tool on a built-in display. It hasn't been checked with a video-call screen share or on an external display.

You can also dim by hand from the menu, for 15 minutes to 2 hours.

**About Friction**, in the menu, shows the version and the build. A release is named after its build, so that says which release a copy is.

## Requirements

- macOS 14 or later, on Apple silicon.
- Calendar access, which Friction asks for. It only reads your calendars.
- To build it: Xcode, [XcodeGen](https://github.com/yonaskolb/XcodeGen), and an Apple developer account for signing.

## Building it yourself

The project signs with the author's Apple developer team and bundle IDs. To build your own copy, change these first:

- In `project.yml`: `DEVELOPMENT_TEAM`, the bundle ID `net.benbuckman.friction`, and the iCloud store ID. To do without iCloud, remove the `ubiquity-kvstore-identifier` entitlement, and Friction keeps its escape budget on each Mac.
- In `LaunchAgents/` and `Sources/App/KeepRunning.swift`: the agent's label, if you change the bundle ID.

Then:

```sh
xcodegen generate
bin/test       # the unit tests
bin/install    # a release build, installed in /Applications
```

`bin/install` refuses to run during a block or the hour before it, because Friction would log the restart as a quit.

A copy you build this way doesn't check for updates. The repo has no downloadable builds: the author's own builds are kept privately.

## Updates

Friction can update itself, if you tell your build where your builds are published. It's off by default.

- **Setting it up:** create `Local.xcconfig` beside `Config.xcconfig`, and set `FRICTION_UPDATE_SOURCE` to a GitHub repo, as `owner/name`. The repo can be private, in which case each Mac needs GitHub's `gh` tool, signed in. Git ignores `Local.xcconfig`, so the setting stays on your Mac.
- **Publishing a build:** `bin/release` builds two copies and publishes them to that repo as a release:
  - **`-with-icloud`** shares the escape budget between your Macs through iCloud. It needs a provisioning profile, so it runs only on Macs registered in your developer account.
  - **`-no-icloud`** keeps the budget on each Mac, and runs on any Mac. It's for a Mac where iCloud key-value syncing is turned off, such as a managed one.
- **Updating:** each Mac then offers the newer build in **Settings → General → Updates**. Before installing a download, Friction checks that it was signed by the same developer team as the copy that's running. The restart is logged as an update, not as a quit.
- **A Mac that doesn't build Friction:** each release includes `install-friction.sh` for its first install.

The builds are signed for development and aren't notarized by Apple.

## Development

```
Sources/
  App/        the relaunch agent and the updater
  Blocks/     the block engine: cooling off, the escape budget, the log, warnings, the shared store
  Calendar/   reading calendars, and matching event titles
  Dimming/    the dimming layers and the status card
  Settings/   the Settings panes
Tests/        unit tests for the rules
bin/          test, install, release, and install-from-release
```

- **Tests:** `bin/test` runs the unit tests, which cover the rules: title matching, cooling off, the budget's day and week, warning lists, duplicate events, and the updater's checks. They run inside an empty app, so they don't dim the screen or touch your real log. The dimming, the calendar reading, and the relaunch agent aren't covered by tests.
- **CI:** GitHub Actions runs the tests on every push, with ad hoc signing.
- **Releases:** `bin/release` builds both copies and publishes them as a GitHub release.

## License

Friction is free for noncommercial use, under the [PolyForm Noncommercial License 1.0.0](LICENSE.md). For commercial use, ask first, by opening an issue on this repo.

Required Notice: Copyright 2026 Ben Buckman (https://github.com/benbuckman/mac-friction-app)
