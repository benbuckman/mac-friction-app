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
| `open -a /Applications/Friction.app friction://update` | Has the installed Friction check for and install the newest release, logged as an update. Use this to update a Mac, not `bin/install-from-release`. |
| `open -a /Applications/Friction.app friction://restart` | Restarts the installed Friction, logged as a restart, not a quit. Without `-a`, macOS may send the URL to a build copy in `build/`, which quits because Friction is already running. |
| `bin/release` | Publishes a release with both copies, with and without iCloud, to the builds repo named in `Local.xcconfig`. Commit and push first. |

## Conventions

- **Swift:** the pure rules live in small enums and structs with tests: `BlockMatcher`, `Reconciler`, `BudgetClock`, `WarningList`, `SharedKeys`, `UpdateLogic`. Put new rules there, with tests, and keep EventKit, AppKit, and iCloud out of them.
- **Local settings:** `Local.xcconfig` holds this Mac's `FRICTION_UPDATE_SOURCE`, the repo that builds are published to and updated from. Git ignores it, and it must stay out of the repo. Without it, a build has no updater, which is how CI builds.
- **Builds aren't published in this repo.** They carry the signer's legal name, so they go to a separate builds repo. Don't create releases here.
- **Commit messages:** no links to Claude sessions.
- **Generated files:** XcodeGen writes `Info.plist` and `Friction.entitlements` from `project.yml`. Change them there.
- **Entitlements:** `Friction-NoICloud.entitlements` is written by hand, for the copy without iCloud.
- **Scripts in `bin/`:** bash that works with macOS's bash 3.2.
- **Docs and comments:** this repo may be public. Don't put personal details in it: names, employers, other projects, or schedules. The author's credit, in the README and the About window, is the one exception.

## Working on a Mac that runs Friction

The developer's Mac usually has Friction running, with its relaunch agent on.

- **Don't restart Friction during a block or the hour before it.** It logs the restart as a quit. `bin/install` checks this.
- **Sharing with other Macs:** `~/Library/Application Support/Friction/peers-status.json` shows its state and recent events.
- **A test run doesn't touch the running copy.** The tests launch an empty app, not Friction.
- **A test run re-signs the Debug build** with Xcode's testing entitlements, which leave out calendar access. Build again before running that copy.
- **Don't cancel a block by deleting it from `blocks.json`.** If the calendar still has the event, Friction adds it back without its snooze. Mark it `ended` instead.
- **Friction holds its log and blocks in memory** and rewrites the files when they change. To edit a file by hand, write a clean heartbeat, edit, then stop Friction with `launchctl kill SIGKILL gui/$(id -u)/net.benbuckman.friction.agent`, so it reloads without logging a quit.
