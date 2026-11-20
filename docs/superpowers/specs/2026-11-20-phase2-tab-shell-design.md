# Phase 2: Tab shell on the phone (revised)

Amends **Phase 2** of `2026-11-13-tabs-pairing-design.md`. Where the two disagree, this one wins.
Everything else in that roadmap (Phases 3–7, non-goals, protocol rules) is unchanged.

## Intent

Every phone feature becomes a **tab**, so later phases (Presentation, Media, Clipboard…) slot in as
new tab types instead of new screens. The user wants the controls kept **minimal**: no tab strip,
no tab names on screen. Tabs are managed from one overview reached through a single menu button.

## What changes from the original Phase 2

| Original spec | This revision |
|---|---|
| Scrollable tab strip at the top, `[+]` and `[▦]` beside it | No tab strip. Bottom bar is **⌨ ▦ ⏏** only |
| `[+]` opens a bottom-sheet picker | "New tab" is a card **inside** the overview |
| Closing the last tab opens the picker | Closing the last tab, or **Close all**, leaves one fresh **Touchpad** tab |
| Air mouse reachable from the bar (🌀) | 🌀 button removed. Air mouse is only a tab type |
| Picker lists all 8 kinds | Lists only kinds that exist (Phase 2: Touchpad, Air mouse) and aren't already open |
| `TabSpec{id, kind}`, duplicates allowed | **One tab per kind** (a second Touchpad tab would be identical) |

## Goals

- `HomeShell` replaces `TouchpadScreen` as the post-connect route.
- Chrome drawn **once**, in the shell:
  - the existing top status bar (connection dot, server address, ⚙ sensitivity)
  - the bottom bar: **⌨ keyboard · ▦ tabs · ⏏ disconnect**. In landscape it stays a right-hand
    column, as today.
  - the keyboard panel
  - the unauthorized→PIN redirect and disconnect handling
- Tab bodies:
  - **Touchpad:** the touch surface, its recognizer and its 120 Hz tick.
  - **Air mouse:** gyro + left/right pads + scroll strip.
- **Only the active tab's body is built.** Switching away disposes the hidden tab's tick timer or
  gyro subscription.
- Tabs persist in shared_preferences, so the app reopens with the same tabs and the same active tab.
  Default: a single Touchpad tab.
- ⚙ opens the **active tab's** sensitivity (touchpad or gyro). Both values live in the shell and
  persist, so they survive tab switches and restarts.

## Overview (▦)

A full-screen view the shell builds **in place of** the active body (not a pushed route). The
body is disposed while it's open, so the gyro stops, held input is released, and Android back
closes the overview rather than the app:

```
┌─────────────────────────────────┐
│ Tabs                        ✕   │
│ ┌──────────┐ ┌──────────┐       │
│ │ 🖱      × │ │ 🌀      × │       │   active card highlighted
│ │ Touchpad │ │ Air mouse│       │   tap card → switch + close overview
│ └──────────┘ └──────────┘       │   × → close that tab
│ ┌──────────┐                    │
│ │ + New tab│  ← hidden when every kind is open;
│ └──────────┘    tap → list of kinds not yet open → opens it, switches, closes overview
│            Close all            │   → one fresh Touchpad tab
└─────────────────────────────────┘
```

Cards show icon + name, not live previews, because inactive tabs are not built.

## Non-goals

- Tab reordering. Nothing in the UI needs it yet.
- Live previews of tab content.
- Any new tab type beyond Touchpad and Air mouse. Those arrive in Phases 3–6.
- Server or protocol changes. Phase 2 is client-only.

## Anti-goals

- Any change to touchpad feel or gesture timing. The surface code moves **verbatim**, including
  the `_lastEventStamp`/`_sinceLastEvent` epoch comment. Getting this wrong silently kills
  long-press and three-finger hold.
- A hidden tab still sending packets, e.g. the gyro streaming `move` while you're on the Touchpad
  tab.
- A tab switch stranding held input. You can hold a drag with one finger and tap ▦ → a card with
  another. The socket stays open, so the server's disconnect guard never fires. The surface must
  therefore send `drag end` / `zoom end` itself when it is disposed mid-gesture. **Trap:** the
  recognizer's `cancel()` emits on an *async* broadcast stream, and today's `dispose()` cancels
  the subscription right after. The end events would be delivered after the listener is gone, and
  silently dropped. The release must reach `sendJson` synchronously (e.g. `cancel()` returns the
  end events it emitted, or the surface sends them directly). Covered by a recognizer test.

## Approaches considered

- **A. Shared shell + swappable bodies** *(chosen)*. Chrome written once, and each future tab is
  only a body. Cost: an exact refactor of both screens.
- **B. Swap whole screens, add ▦ to each bar.** Smaller now. But it duplicates the bars into every
  future tab, and the keyboard panel resets on each switch. Rejected.
- *Keep every tab alive (`IndexedStack`).* Hidden tabs would keep their 120 Hz timers and sensors
  running. Rejected in the original spec, and still rejected.

## Shape of the code

- `models/tab_model.dart`:
  - `TabKind { touchpad, airMouse }` with label and icon.
  - `TabsController extends ChangeNotifier`, holding the ordered `List<TabKind>` and the active kind.
  - Methods: `open(kind)`, `close(kind)`, `closeAll()`, `select(kind)`, `available` (kinds not
    open).
  - Load/save through `SharedPreferences`. Pure Dart, unit-tested. Named `TabsController` to avoid
    clashing with Flutter's `TabController`.
- `screens/home_shell.dart`: the shell. It owns `TabsController`, the sensitivities, the
  keyboard flag, the status subscriptions, immersive mode and the wakelock. It builds
  `switch (active) { touchpad => TouchpadSurface(...), airMouse => AirMouseBody(...) }` with a
  `ValueKey(kind)`, so a switch really disposes the old body.
- `screens/tab_overview.dart`: the ▦ page.
- `widgets/touchpad_surface.dart`: Listener, recognizer, clock, tick timer and gesture→packet
  mapping, moved from `touchpad_screen.dart`. Takes `sensitivity`. The recognizer's sensitivity is
  updated in `didUpdateWidget`.
- `widgets/air_mouse_body.dart`: the gyro click area + `_ScrollStrip`, moved from
  `gyro_screen.dart`. Takes `sensitivity`. Its own top and bottom bars and navigation are removed.
- Deleted: `screens/touchpad_screen.dart`, `screens/gyro_screen.dart`.
- `connect_screen.dart` pushes `HomeShell` instead of `TouchpadScreen`.

Calls made by Claude (open to correction): one tab per kind; sensitivities persisted (today they
reset on every launch); overview as a full-screen in-shell view, not a bottom sheet or pushed route; landscape bar stays a
right-hand column.

## Verification

- `flutter analyze` is clean. `flutter test` is green except the known `widget_test.dart` failure.
- New `test/tab_model_test.dart`: default tab, open/close/select, close-last → Touchpad,
  closeAll → Touchpad, `available`, persist and restore, and corrupt prefs falling back to the
  default.
- `gesture_recognizer_test.dart` existing cases unchanged and green, plus one new case: tearing
  down mid-drag and mid-zoom yields the end events synchronously.
- Manual, on a phone:
  1. Long-press drag and three-finger swipe still work on Touchpad.
  1a. Hold a drag, tap ▦ with another finger, then switch to Air mouse: the PC's left button is
      released, not stuck.
  2. Switching to Air mouse moves the cursor by tilting; switching back stops the tilt movement.
  3. Close all → Touchpad.
  4. Kill and reopen the app: the same tabs come back with the same tab active.
  5. ⚙ on each tab changes that tab's sensitivity only.
