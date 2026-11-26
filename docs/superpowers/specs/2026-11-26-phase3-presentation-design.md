# Phase 3: Presentation tab + laser overlay (revised)

Amends **Phase 3** of `2026-11-13-tabs-pairing-design.md`. Where the two disagree, this one wins.
It builds on the Phase 2 tab shell (`2026-11-20-phase2-tab-shell-design.md`) and the PySide6
server GUI (`2026-11-20-server-gui-rebuild-design.md`).

## Intent

Present from the phone: walk around the room, change slides with big buttons, and point at things
with a red laser dot on the PC's screen. The user presents with **PowerPoint** and **Google
Slides** (in a browser). Those two apps are the target; anything else is best-effort.

## What changes from the original Phase 3

| Original spec | This revision |
|---|---|
| Overlay is a Tk `Toplevel` + `after(16)` | A PySide6 `QWidget` + `QTimer`, created by the GUI app shell |
| `present start` = F5 | F5 **reloads a browser tab**. Start picks its key by the foreground app: PowerPoint → F5, a "Google Slides" browser window → Ctrl+F5, else F5 |
| Laser off "when the tab is left or closed" | Reuses Phase 2's dispose rule: off whenever the body is disposed (tab switch, ▦ overview, app hidden, disconnect button) |
| — | Laser re-sent on reconnect (the server turned it off in `release_all`) |
| — | Laser toggle state remembered across tab switches and restarts |
| A dot only | The dot leaves a **trail that fades out over 1.5 s** (user request, 2026-11-26) |
| One small window that follows the cursor | One full-screen, click-through overlay **per screen**, so the trail can stay where it was drawn |

## Goals

- New tab kind **Presentation**: a touchpad surface on top, a control row and two big Prev/Next
  buttons below.
- Next/Prev/Black/End work in PowerPoint and Google Slides presenting mode; Start works in both
  from their editing view.
- A red dot follows the cursor on whichever monitor it is on, including a projector set up as an
  extended display at a different scale.
- The dot leaves a trail behind it. Each point of the trail fades out and is gone **1.5 s** after
  the cursor passed it. A still cursor shows just the dot.
- Plugging in or unplugging a projector mid-talk keeps the laser working on the screens that
  remain.
- The dot disappears whenever the phone is not actively on the Presentation tab, the phone
  disconnects, or the server stops.

## Non-goals

- Hiding the system cursor (a crash would leave it invisible system-wide). The dot sits centred
  on the cursor hotspot, over the arrow.
- Using the apps' built-in lasers (PowerPoint Ctrl+L, Slides L). See Approaches.
- Spotlight, drawing/ink, slide thumbnails or notes on the phone, slide timers.
- Laser in headless `main.py` (no Qt there).
- Detecting whether a slideshow is actually running. Keys are sent blind.

## Anti-goals

- A dot left on screen after the phone has gone: disconnect, server stop, tab switch, app
  backgrounded or killed. Each of those paths must turn it off.
- The overlay taking focus or eating clicks. If a click on the slide ever lands on the overlay
  instead of PowerPoint, the feature is broken.
- The overlay ticking while the laser is off. The `QTimer` runs only while the dot is shown.
- Repainting whole screens 60 times a second. Overlays are full-screen, so each tick repaints only
  the rectangle around the dot and the live trail, and does nothing at all when the cursor is
  still and the trail has faded.
- Any change to touchpad feel. The Presentation body *reuses* `TouchpadSurface` unchanged.
- The Start button reloading a Google Slides tab.

## Approaches considered

- **A. Own Qt overlay** *(chosen)*. The server owns the on/off state, so the toggle never lies,
  disconnect reliably hides the dot, and it works in any app, including edit mode. Costs: the
  most code, and multi-monitor / mixed-DPI placement is the fragile part, so it is a hardware gate
  (below).
- **B. Drive each app's built-in laser.** PowerPoint: Ctrl+L on / Ctrl+A off. Slides: L, toggle
  only. No overlay, and it renders natively on the projector. Rejected: it only works once a
  slideshow is running, and the Slides toggle silently desyncs (the user presses L, or the show
  restarts), so the phone's "laser on" can mean off.
- *A + B hybrid.* Two mechanisms to keep in step for one feature. Rejected.

Within A, how the overlay is laid out:

- **A1. One full-screen overlay per `QScreen`** *(chosen)*. The trail stays where it was drawn.
  Each window lives on one screen at that screen's scale, which sidesteps most mixed-DPI trouble.
  Cost: partial repaints have to be managed, and screens have to be tracked as they come and go.
- *A2. One small window that follows the cursor (the original plan).* It can't show a trail
  behind it. Rejected.
- *A3. One window spanning the whole virtual desktop.* On Windows, one window across screens at
  different scales is exactly the case Qt places badly. Rejected.

## Protocol

Phone → PC, after `auth_ok`:

```
{"type":"present","action":"next"|"prev"|"start"|"end"|"black"}
{"type":"laser","on":<bool>}
```

| action | key | notes |
|---|---|---|
| `next` | Right | |
| `prev` | Left | |
| `start` | F5 / Ctrl+F5 | by foreground app, see Server |
| `end` | Esc | exits the show in PowerPoint; exits present mode in Slides |
| `black` | B | toggles a black screen in both apps |

Unknown `action`, or a non-bool `on`, is logged and dropped (`CommandParser` never raises). Update
the protocol blocks in all three places (`ws_server.py`, `command_parser.py`,
`websocket_service.dart`) plus CLAUDE.md and README.md.

## Server

### `ActionExecutor`

- `present(action)`: presses the mapped key via pyautogui. For `start` it asks
  `foreground_app()` which app is in front.
- `foreground_app() -> "powerpoint" | "slides" | "other"`: a module-level function in a small new
  `server/foreground.py`. It uses ctypes `user32.GetForegroundWindow` → `GetWindowThreadProcessId`
  → `kernel32.OpenProcess` + `QueryFullProcessImageNameW` for the process name
  (`POWERPNT.EXE` → powerpoint), and `GetWindowTextW` for the title (contains "Google Slides" →
  slides). Any failure → "other". It is a separate module so tests monkeypatch it.
- `set_laser(on)`: stores the flag under a lock and calls `self.on_laser_change(on)` if it is set
  **and** the value changed. It never imports Qt. With no callback set (headless), it logs one
  warning per process that the laser is unsupported.
- `on_laser_change: Optional[Callable[[bool], None]] = None` is a plain attribute, set after
  construction, because `executor_factory` takes no arguments.
- `release_all()` also calls `set_laser(False)`, so a disconnect or `controller.stop()` hides the dot.

### `ServerController`

- New public `laser_changed = Signal(bool)` and private `_laser = Signal(int, bool)` (generation,
  on), following the existing hop pattern. After building the executor it sets
  `executor.on_laser_change = lambda on, g=gen: self._laser.emit(g, on)`.
- The handler drops stale generations, except that **off is always forwarded**: a late "off" from
  a stopped server is harmless, and a dropped one could strand the dot.
- `stop()` already runs `release_all()` synchronously. That emits off, which reaches the overlay.

### `gui/laser_trail.py`: `LaserTrail` (pure Python, no Qt widgets)

The trail's state and fade, kept apart from painting so tests drive it with an injected clock,
like the phone's gesture recognizer.

- `add(t, x, y)`: append a cursor sample (global logical coordinates, `t` in seconds from a
  monotonic clock). Samples closer than about 1 px to the previous one are not stored.
- `prune(t)`: drop samples older than `TRAIL_SECONDS = 1.5`.
- `segments(t)`: yields `(p0, p1, alpha, width)` per consecutive pair. Alpha and width fall
  linearly with age, from full at age 0 to 0 at 1.5 s.
- `bounds(t)`: the bounding rectangle of the live trail plus the dot, padded by the glow radius.
  The overlay uses it for partial repaints.
- `clear()`: called when the laser turns off, so turning it back on never shows an old trail.
- `idle(t)`: true when no samples remain and the cursor hasn't moved, so a tick can skip painting.

### `gui/laser_overlay.py`: `LaserOverlay` (manager) + `_ScreenOverlay(QWidget)`

- `LaserOverlay` owns one `LaserTrail`, one `QTimer` (16 ms) and one `_ScreenOverlay` per
  `QGuiApplication.screens()`. It listens to `screenAdded` / `screenRemoved` and to each screen's
  `geometryChanged`, and rebuilds the matching overlay, so a projector plugged in mid-talk gets one.
- `set_on(bool)`: on → show all overlays, start the timer. Off → stop the timer, `clear()` the
  trail, hide all overlays.
- Each tick: read `QCursor.pos()` (Qt 6 is per-monitor DPI-aware by default, so it is in global
  logical coordinates), `add` + `prune`, then for each overlay whose screen intersects the
  *union of last tick's and this tick's* `bounds`, call `update(rect)` with that union mapped to
  the widget's coordinates. The old rectangle is included so the faded tail actually gets erased.
  When `idle`, do nothing.
- `_ScreenOverlay` covers its screen's geometry exactly. Its `paintEvent` paints only inside the
  event's rect: the trail segments (round caps, red, the per-segment alpha and width) and then the
  dot on top. Points are mapped from global coordinates with `mapFromGlobal`, so a trail crossing
  from one screen to the next is drawn by both overlays, each clipped to its own screen.
- The dot: a glowing red disc, about 4 concentric circles of falling alpha with a solid core,
  about 40 logical px across. The trail's full width is about the core's width. The exact look is
  the builder's call.
- Window flags per overlay: `Qt.FramelessWindowHint | Qt.WindowStaysOnTopHint | Qt.Tool |
  Qt.WindowTransparentForInput | Qt.WindowDoesNotAcceptFocus`, plus the attributes
  `WA_TranslucentBackground`, `WA_ShowWithoutActivating` and `WA_TransparentForMouseEvents`.
  On Windows it also ORs `WS_EX_LAYERED | WS_EX_TRANSPARENT | WS_EX_NOACTIVATE |
  WS_EX_TOOLWINDOW` into the extended style via `SetWindowLongW(winId())`, as a belt and braces
  for click-through.
- Must pass the multi-monitor gate. If the dot drifts from the cursor on a mixed-scale screen,
  switch to `GetCursorPos` (physical pixels) mapped through the `QScreen` under the cursor.
- **Performance check:** with the laser on and the cursor moving continuously on a 1080p and a
  4K screen, the server process should stay under about 10% of one core. If it doesn't, cap the
  trail's sample count or lower the repaint rate to 30 Hz while keeping cursor sampling at 60 Hz.
- Re-assert topmost (`raise_()` / `SetWindowPos(HWND_TOPMOST, SWP_NOACTIVATE|…)`) when shown and
  about once a second while on, because a slideshow started *after* the laser was turned on
  opens its own topmost window above ours.
- Skip the Win32 extended-style and `SetWindowPos` calls when `QGuiApplication.platformName()` is
  `offscreen`, so the tests run.

### Wiring

`gui/application.py` creates one `LaserOverlay` and connects
`controller.laser_changed → overlay.set_on`. `AppShell.quit` hides it. Headless `main.py` sets no
callback.

## Client

### `TabKind.presentation`

- Label "Presentation", icon `Icons.slideshow`. Sensitivity range and default are the same as the
  touchpad's. The value name `presentation` is a persisted key and must never be renamed.
- It appears in "New tab" automatically through `available`.

### `widgets/presentation_body.dart`: `PresentationBody`

Takes `send`, `sensitivity`, `connected` and the `TabsController` (for the laser preference).

```
┌──────────────────────────────┐
│                              │
│   TouchpadSurface            │  ← moves cursor/dot; tap = click
│                              │
├──────────────────────────────┤
│ [▶ Start] [■ Black] [Esc]   ◉ Laser │
│ ┌────────────┐ ┌────────────┐ │
│ │  ◀  PREV   │ │  NEXT  ▶   │ │  ← big, haptic
│ └────────────┘ └────────────┘ │
└──────────────────────────────┘
```

- The top is the existing `TouchpadSurface`, unchanged, taking about 55% of the height in
  portrait. Landscape puts the controls in a column beside the surface; exact proportions are the
  builder's call.
- Buttons send `present` packets, with `HapticFeedback.mediumImpact()` on Prev/Next and
  `selectionClick()` on the small buttons. They fire on tap down, not tap up, so a slide changes
  with no perceptible delay.
- **Laser lifecycle**:
  - `initState`: if the stored preference is on, send `laser on`.
  - Toggle: flip the preference, send the new state.
  - `didUpdateWidget`: when `connected` goes false → true and the preference is on, re-send
    `laser on`. The server's `release_all` turned it off when the old socket dropped.
    `connected` only turns true after `auth_ok`, so the packet is not dropped by `sendJson`.
  - `dispose`: send `laser off` synchronously. This covers tab switch, the ▦ overview and app
    hidden (the shell drops the body). On ⏏, `HomeShell._disconnect` closes the socket *before*
    the route change disposes the body, so that `laser off` is dropped; the server's
    `release_all` on disconnect turns the dot off instead. No shell change is needed.
- Laser preference: `TabsController.laserOn` / `setLaserOn`, persisted as `presentation.laser`,
  default **on**.

### `HomeShell`

- `_body()` gets a `TabKind.presentation => PresentationBody(...)` arm with
  `ValueKey(TabKind.presentation)`, passing `connected: _connected`.
- ⚙ sensitivity works unchanged, because it keys off the active kind.

## Verification

**Automated**
- Server `test_command_parser.py`: every `present` action dispatches; bad action dropped; `laser`
  on/off dispatches; non-bool `on` dropped.
- Server `test_action_executor.py` (pyautogui and `foreground_app` monkeypatched): key mapping per
  action; `start` picks F5 / Ctrl+F5 / F5 for powerpoint / slides / other; `set_laser` calls the
  callback only on change; `release_all` turns the laser off; headless (no callback) does not
  raise.
- Server `test_controller.py`: `laser_changed` is emitted on the GUI thread; a stale-generation on
  is dropped and a stale off is forwarded; `stop()` emits off.
- Server `test_laser_trail.py` (injected clock): samples older than 1.5 s are pruned; alpha and
  width fall linearly with age and reach 0 at 1.5 s; sub-pixel moves are not stored; `bounds`
  covers every live segment plus the glow; `clear` empties it; `idle` turns true once the trail
  fades with a still cursor.
- Server `test_laser_overlay.py` (pytest-qt, offscreen): `set_on(True)` shows one overlay per
  screen and starts the timer; `set_on(False)` hides them, stops it and clears the trail; window
  flags include `WindowTransparentForInput`; a simulated `screenAdded` / `screenRemoved` adds or
  drops an overlay.
- Server `test_foreground.py`: the title/process classification is a pure function over
  (process name, title), tested without Win32.
- Client `tab_model_test.dart`: `presentation` in `available`; laser preference defaults on,
  persists, and survives a corrupt value.
- Client `presentation_body_test.dart` (widget test with a recording `send`): sends laser on at
  mount when the preference is on, nothing when off; toggle sends; dispose sends off; reconnect
  (connected false→true) re-sends on; each button sends its `present` action.
- `flutter analyze` clean; `flutter test` green except the known `widget_test.dart` failure;
  `python -m pytest tests/ -v` green.

**Manual, on real hardware (the gate for this phase)**
1. PowerPoint: Start from edit view begins the show; Next/Prev/Black/End work; a tap on the
   surface clicks (PowerPoint itself advances on click; that is expected).
2. Google Slides in Chrome: Start enters present mode **without reloading the tab**; Next/Prev/
   Black/End work.
3. The dot follows the cursor smoothly; clicks pass through it (and through the trail); it never
   takes focus; no taskbar entry.
3a. Trail: a quick circle around a word leaves a visible ring that has fully faded about 1.5 s
   later, with no leftover smears. A still cursor shows only the dot. CPU stays within the
   performance check above.
3b. Plug in a second screen while the laser is on: the dot and trail work on it within a second.
   Unplug it: the laser keeps working on the laptop.
4. **Multi-monitor gate:** laptop at 125–150% scale + a second screen at 100% as an extended
   display, with the PowerPoint show on the second screen. The dot stays centred on the cursor on
   both screens and across the boundary. If this fails, apply the `GetCursorPos` fallback before
   calling the phase done.
5. The dot disappears on: switching tab, opening ▦, backgrounding the app, ⏏, killing the app,
   Wi-Fi off, Stop in the server GUI, quitting the server.
6. Wi-Fi off then on with the Presentation tab open and the laser on: the dot comes back by
   itself after reconnect, **and is still there 60 s later** (the old socket's late timeout must
   not switch it off).
7. The packaged exe (`python build.py --exe`) shows the dot.

## Calls made by Claude (open to correction)

- Approach A, own overlay, over the apps' built-in lasers.
- The trail is a tapering line whose alpha and width fall linearly to zero at 1.5 s (the user
  set 1.5 s; the linear taper is Claude's call), cleared when the laser turns off.
- Start chooses its key by foreground app; detection is by process name and window title.
- Laser defaults on and the choice is remembered.
- Buttons fire on tap down.
- A stale "off" is always forwarded to the overlay.
- With two phones connected, either one disconnecting turns the laser off for both. This matches
  how `release_all` already treats drag and zoom; one presenter at a time is the realistic case.
- Work goes on a new branch `feat/phase3-presentation`, cut from `feat/phase2-tab-shell`
  (Phase 2 isn't merged to `main` yet). The uncommitted CLAUDE.md, README.md, ARCHITECTURE.md and
  build artefacts stay out of the commits.

## Left to the builder

- The dot's exact look, button styling within `theme.dart`, and landscape proportions.
- Whether `foreground_app` lives in its own module or beside `action_executor.py`, as long as
  tests can monkeypatch it.
- Test granularity beyond the list above.
