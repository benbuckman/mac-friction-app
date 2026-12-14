# Friction

A Mac menu-bar app that dims the screen during calendar blocks. [README.md](README.md) is the overview, and [DESIGN.md](DESIGN.md) is the reference for its rules. When a rule changes, update DESIGN.md in the same commit.

## Commands

Run from the repo root.

| Command | What it does |
|---|---|
| `xcodegen generate` | Generates `Friction.xcodeproj` from `project.yml`. The project isn't committed. |
| `bin/test` | Runs the unit tests. `bin/test --ci` signs ad hoc, as CI does. |
| `bin/install` | Builds a release copy and installs it in `/Applications`. Refuses during a block or the hour before it, unless given `--force`. |
| `swift bin/make-icon.swift` | Draws the app icon at every size into `Sources/Assets.xcassets`. Only needed when the design changes. |
| `bin/release` | Publishes a GitHub release with both copies, with and without iCloud. Commit and push first. |

## Conventions

- **Swift:** the pure rules live in small enums and structs with tests: `BlockMatcher`, `Reconciler`, `BudgetClock`, `WarningList`, `SharedKeys`, `UpdateLogic`. Put new rules there, with tests, and keep EventKit, AppKit, and iCloud out of them.
- **Entitlements:** XcodeGen writes `Friction.entitlements` from `project.yml`, so change entitlements there. `Friction-NoICloud.entitlements` is written by hand.
- **Scripts in `bin/`:** bash that works with macOS's bash 3.2.
- **Docs and comments:** this repo may be public. Don't put personal details in it: names, employers, other projects, or schedules. The author's credit, in the README and the About window, is the one exception.

## Working on a Mac that runs Friction

The developer's Mac usually has Friction running, with its relaunch agent on.

- **Don't restart Friction during a block or the hour before it.** It logs the restart as a quit. `bin/install` checks this.
- **A test run doesn't touch the running copy.** The tests launch an empty app, not Friction.
- **A test run re-signs the Debug build** with Xcode's testing entitlements, which leave out calendar access. Build again before running that copy.
- **Don't cancel a block by deleting it from `blocks.json`.** If the calendar still has the event, Friction adds it back without its snooze. Mark it `ended` instead.
- **Friction holds its log and blocks in memory** and rewrites the files when they change. To edit a file by hand, write a clean heartbeat, edit, then stop Friction with `launchctl kill SIGKILL gui/$(id -u)/net.benbuckman.friction.agent`, so it reloads without logging a quit.
