# Friction's rules

This is the reference for how Friction behaves. [README.md](README.md) is the overview.

## Blocks

A block is a calendar event that Friction dims the screen for.

- **The marker:** an event is a block when its title starts with the marker, 🛑 by default. The marker is a setting, and can be an emoji or a word. A word matches regardless of capitals, and only as a whole word, so the marker `block` matches "Block: run" but not "Blockchain call". The invisible emoji variation markers are ignored.
- **Which events count:** every marked event on a followed calendar, whoever organized it. All-day and canceled events don't count. An event you declined doesn't count, as far as that Mac can tell: macOS recognizes your decline only for the account the calendar syncs through.
- **Several calendars:** each Mac follows the calendars ticked in its own Settings. A block on a calendar that only one Mac follows dims only that Mac.
- **One event, counted once:** a block is identified by the event's ID from its calendar server, which copies of an invitation share. Two events with the same title, start, and end also count once.
- **If a followed calendar can't be read,** Friction keeps using its own copy of the blocks, and says so in its menu.

### Kinds

An emoji or a word right after the marker says what kind of block it is. Emoji match regardless of gender and skin tone. Words match regardless of capitals, as whole words.

| Kind | Emoji | Words |
|---|---|---|
| Run | 🏃 | run |
| Ride | 🚴 🚲 | ride, bike |
| Lift | 🏋 💪 | lift, strength, gym |
| Yoga | 🙆 | yoga, stretch |
| Meditation | 🧘 🪷 | meditate, meditation |

A block with only the marker is a general block. Every block dims. The kind decides only whether the card offers "I did my workout", and whether a companion app's day status applies (see "The shared store").

## When a block dims

- **Start:** at the event's start time.
- **Length, a setting:** the whole event, or its first N minutes, 5 by default. With N minutes, the dimming ends N minutes after the start or at the event's end, whichever comes first.
- **Fade-in:** the dimming grows from nothing to full over a set time, 2 minutes by default.
- **Dim now:** on a dim started from the menu, the card and the menu offer a button beside "Stop dimming" that skips the rest of the fade-in. A block has no such button, because it would end the fade early.
- **A block already in progress follows the clock.** When Friction starts or the Mac wakes during a block, the fade picks up where it would be by now, so waking late doesn't earn extra time. If the fade would be over already, the dimming comes up over 10 seconds.
- **A block the Mac slept through** doesn't dim afterward.
- **Overlapping blocks** dim as one stretch.

## Warnings

Friction posts a notification before each block, at each of the minutes listed in Settings, `15, 10, 5, 1` by default. A warning whose time has already passed isn't sent late. An empty list means no warnings.

## Cooling off

Friction keeps its own copy of upcoming blocks, so that changing the calendar at the last minute isn't a way out. The lock window is from 1 hour before a block starts until its dimming ends.

- **Deleted or unmarked in the window:** the block still runs, from Friction's copy. The log records it.
- **Moved in the window:** the move spends a snooze, and the block runs at its new time. With no snoozes left, it keeps its original time.
- **Tightening is free:** a change in the window costs nothing if the block starts no later and the dimming still ahead is no shorter.
- **Changed before the window:** the change simply applies.
- **"In the window" means Friction saw it there.** A change counts as late only if Friction saw the block on the calendar within its last hour. For a move, the event's last-modified time decides, when the calendar gives one. So a change made while the Mac slept through that hour is free.

## The escape budget

- **Snooze:** undims for 30 minutes. Two a day.
  - With "the whole event", the dimming fades back in if the block is still running.
  - With "the first N minutes", a snooze postpones the dimming, which then runs for its usual N minutes. So a snooze can't outlast a short block.
- **Ending a snooze early:** the menu's "End snooze now" brings the dimming back, with the usual fade-in. The snooze stays spent, so short snoozes aren't free. It needs no reason and isn't locked, because it only adds dimming.
- **Undim:** ends the block. One a week, offered when the day's snoozes are used up.
- **A reason:** every snooze and undim asks for one, which is logged.
- **When the budget is used up,** there's no way out on the card until the dimming ends.
- **The budget's day** starts at 4:00 a.m., so a block that runs past midnight doesn't get a fresh day's snoozes. **Its week** starts at 4:00 a.m. Monday.
- **"I did my workout":** on a block with a kind, this ends the block. It asks what you did, logs it, and isn't counted against the budget.

## Settings lock

In the lock window, the Dimming and Calendar settings can't be changed, and **Keep Friction running** can't be turned off. Otherwise turning the dimming down would be the easy way out.

## Keep Friction running

A launch agent, registered through `SMAppService`, starts Friction at login and restarts it about 5 seconds after any exit: Quit, Force Quit, or a crash.

- It works only for the copy in `/Applications`.
- **Turning it on or off restarts Friction,** because macOS then runs it, or stops running it. The new copy opens Settings again. Turning it off starts a plain copy a few seconds later, so Friction stays running until you quit it.
- It can be turned on at any time, and off only outside the lock window. macOS also lists it under System Settings → General → Login Items & Extensions, where it can be turned off. Friction logs that.
- Only one copy of Friction runs at a time. A copy opened by hand quits if another is running.

## The log

Friction records, in `~/Library/Application Support/Friction/log.json`:

- Snoozes, undims, and "I did my workout", each with its reason.
- Late deletes and late moves.
- Quitting during a block or the hour before it.
- Stopping without quitting in that time, such as a Force Quit or a crash. A heartbeat file, written every 15 seconds and checked at the next launch, catches these.
- The relaunch agent being turned off outside Friction.
- A followed calendar becoming unavailable.
- A change to the system clock of more than a minute.
- Updates, which aren't counted as ways around a block.

The menu shows this week's counts, and a notification each Monday summarizes the week before.

## The shared store

Copies of Friction on several Macs can share one escape budget through an iCloud key-value store.

| Key | Written by | Value |
|---|---|---|
| `friction.snoozes.<yyyy-MM-dd>.<Mac ID>` | Each Mac's Friction | Snoozes that Mac spent in the budget day starting on that date |
| `friction.undims.<yyyy-MM-dd>.<Mac ID>` | Each Mac's Friction | Undims that Mac spent in the budget week starting on that Monday |
| `day-status.<yyyy-MM-dd>` | A companion app, if there is one | A dictionary: `done` and `skipped` (Bools), `writtenAt` (seconds since 1970) |

- **Each Mac writes only its own counts,** because the store keeps the last write for each key. Friction adds the other Macs' counts to its own. A Mac that's offline still counts its own escapes.
- **Friction deletes its own keys** after 40 days.
- **The day status is optional.** A companion app that tracks the habit the blocks serve can mark a day done or skipped. Friction then doesn't dim, warn for, or lock Settings around that day's exercise and meditation blocks. Friction only reads this key.
- **The copy without iCloud:** a build that lacks the store's entitlement skips the store and keeps its budget on that Mac. That copy is for a Mac where iCloud key-value syncing is turned off. Across a Mac with the store and one without, the budgets are separate.

## Other Macs on the local network

Macs without the iCloud store, such as a managed Mac where iCloud key-value syncing is turned off, can share with Friction's other copies over the local network.

- **Pairing:** each Mac sets the same pairing code in **Settings → General**. No code means no sharing. In the lock window, a code can be set where there was none, because that only joins the budget. Changing or clearing a code is locked then, because that would split the budget.
- **Finding each other:** each copy advertises itself with Bonjour as `_friction._tcp`, looks for the others, and connects to each one it finds. It also accepts their connections, so a firewall on one Mac doesn't stop the link. macOS asks once, on each Mac, to allow Friction on the local network.
- **Encryption:** the connection uses TLS with a key made from the pairing code. A copy with a different code fails the handshake.
- **What's sent:** each Mac sends its Mac ID, its computer name, its own snooze and undim counts for the current budget day and week, and its latest snooze. It sends them on connecting, after each change, and every minute.
- **One budget:** each Mac adds the other Macs' counts to its own. A Mac heard from through both iCloud and the network counts once, at the higher count. Each Mac keeps the last counts it heard, across restarts, so being apart doesn't reset them.
- **Snoozes:** a snooze on one Mac snoozes every block dimming on the others at that moment, until the same time. It's spent only on the Mac where it was asked for. The other Macs log it as "Snoozed with another Mac's snooze", which the weekly summary doesn't count.
- **End snooze now** on the Mac that snoozed ends the snooze on the others too.
- **Apart:** each Mac works on its own. A snooze heard about more than 2 minutes after it was spent isn't applied, so a snooze spent while apart doesn't carry over.

## Updates

- **The update source** is a build setting, `FRICTION_UPDATE_SOURCE`, usually set in `Local.xcconfig`, which git ignores. It's either a GitHub repo, as `owner/name`, or the https address of a manifest file, which is a small JSON file that names the newest build and its files. A copy built without it doesn't check for updates.
- **Checking:** Friction looks for the newest release tagged `friction-<build>`, when Settings opens, a minute after launch, and every 6 hours. For a GitHub repo, it asks GitHub directly, which needs no sign-in when the repo is public. For a private repo, it uses GitHub's `gh` tool, if that's installed and signed in.
- **Builds:** a build is stamped with its UTC date and time, as `yyyyMMdd.HHmm`, so a later build sorts higher.
- **Installing:** Friction downloads the copy that matches the one it runs, with or without iCloud. It checks that the download has a valid signature, has the same bundle ID, was signed by the same developer team as the copy that's running, and is the build it asked for. Then it swaps it into `/Applications` and restarts.
- **Not a quit:** the restart is logged as an update. If Settings was open, it opens again.
- **From a script:** `open -a /Applications/Friction.app friction://update` checks and installs the newest build, as the button does. `open -a /Applications/Friction.app friction://restart` restarts Friction, logged as a restart. Neither is counted as a way around a block: an update must pass the same checks, and Friction picks up any dimming again when it restarts.
- **Not locked:** updating works in the lock window too. Friction is gone for a few seconds, and when the new copy starts during a block, it picks the dimming up again.

## Files on disk

In `~/Library/Application Support/Friction/`:

| File | What it holds |
|---|---|
| `blocks.json` | Friction's own copy of upcoming blocks |
| `log.json` | The log |
| `peers-status.json` | The local-network sharing's state and recent events, for diagnosing it |
| `heartbeat.json` | When Friction last ran, and whether it quit normally |

Settings are in the app's preferences, `net.benbuckman.friction`.
