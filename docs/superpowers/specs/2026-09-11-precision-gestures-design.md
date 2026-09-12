# Precision Trackpad Gestures — Design

**Date:** 2026-09-11
**Status:** Approved for planning

## Context

Remote Touchpad currently behaves like an external mouse, not a trackpad. The cause is
architectural, not cosmetic: the phone recognises gestures locally and sends **intents** that the
server replays as mouse moves and keyboard shortcuts. `touchpad_screen.dart` maps a three-finger
swipe up to `{"action":"alt_tab"}` — a keyboard shortcut, not a gesture — and no pinch handler
exists at all. Windows therefore has no touchpad: no Touchpad settings page, no per-app gesture
routing, and no pinch-to-zoom, because Windows only synthesises zoom and rotate for a real
precision touchpad or touchscreen.

Two roads were considered. A genuine Windows Precision Touchpad requires the phone to register as a
Bluetooth HID device streaming digitizer reports, letting Windows' own PTP stack do the gesture
work. That path was explored in an earlier spike at `spike/bt_hid_ptp/` which reached HID Device
registration (`MOUSE_ONLY`, 54-byte descriptor) but never reached PTP mode; the directory is no
longer on disk and was never committed to any branch. It also forces Bluetooth pairing in place of
WiFi.

**This design takes the other road: stay on WiFi and the existing JSON protocol, and emulate
trackpad gestures well.** The goal is a touchpad that *feels* right — pinch-to-zoom, two-axis
inertial scrolling, three-finger drag and app switching, four-finger desktop switching — shipped
with low risk against the architecture that already exists.

## Goals

- Pinch to zoom.
- Two-finger pan on **both** axes with inertia (horizontal scrolling does not exist today).
- Three-finger drag, app switching, Task View, show desktop.
- Four-finger virtual desktop switching, with volume retained on the vertical axis.
- Gesture logic that is unit-testable, instead of scattered through a 729-line widget.

## Non-goals

- Bluetooth HID / real Windows PTP. Explicitly deferred; see Context.
- A Windows virtual HID driver (needs a signed kernel/UMDF driver).
- Rotate gestures — Windows has no standard desktop-wide response.
- Changes to `GyroScreen`, discovery, or the connection flow.

## Architecture

### Extract the recognizer

`flutter_app/lib/screens/touchpad_screen.dart` is 729 lines with roughly twelve loose gesture-state
fields. That is why pinch has nowhere to live. Extract a new
`flutter_app/lib/services/gesture_recognizer.dart`:

- **Pure Dart.** No Flutter widget or UI dependencies.
- **Input:** a normalised list of contacts (`id`, position, timestamp), fed from the widget's
  `Listener` callbacks.
- **Output:** a stream of typed events — `MoveGesture(dx, dy)`, `ScrollGesture(dx, dy)`,
  `FlingGesture(vx, vy)`, `ZoomGesture(phase, scale)`, `ClickGesture(button)`,
  `DragGesture(phase)`, `SwipeGesture(fingers, direction)`.

`TouchpadScreen` becomes a thin `Listener` plus the existing toolbars: it forwards contacts in and
serialises typed events to JSON. All threshold tuning lives in one place that tests can drive with
synthetic pointer sequences.

The recognizer consumes a *contact list* rather than raw Flutter pointer events deliberately. If the
HID path is ever revisited, the same normalised stream feeds a report encoder instead of a JSON
serialiser. This costs nothing now.

### Mode lock state machine

Pinch and two-finger scroll are both two-finger gestures and currently have no way to coexist. The
recognizer holds one explicit mode per touch session:

```
IDLE ─1 finger→  POINT            → TAP | DRAG
     ─2 fingers→ TWO_UNDECIDED    → SCROLL | ZOOM | RIGHT_TAP
     ─3 fingers→ THREE_UNDECIDED  → SWIPE_3 | DRAG_3
     ─4 fingers→ SWIPE_4
```

An `*_UNDECIDED` mode resolves on the **first threshold crossed, then locks until every finger
lifts.** The lock is what makes the pad feel deliberate rather than twitchy.

Scroll-versus-zoom disambiguation tracks two quantities from the two-finger down position:
centroid translation, and change in mean contact distance. Whichever crosses its threshold first
wins; if both cross in the same frame, the larger normalised magnitude wins.

Existing behaviour that must survive the refactor: tap (`_tapMaxMs` 250, `_tapMoveThreshold` 12),
long-press drag (500 ms), double-tap-drag (300 ms window), and two-finger tap → right click
(< 350 ms).

## Protocol changes

Per `CLAUDE.md`, every packet change updates all three protocol sites: `server/ws_server.py`,
`server/command_parser.py`, and `services/websocket_service.dart`.

```jsonc
// CHANGED — second axis. `value` is replaced by dx/dy.
{"type":"scroll",       "dx":<float>, "dy":<float>}
{"type":"scroll_fling", "vx":<float>, "vy":<float>}

// NEW — `scale` is a per-tick ratio (d_now / d_prev), not cumulative,
// so a dropped packet cannot cause drift.
{"type":"zoom", "phase":"start"|"update"|"end", "scale":<float>}

// NEW action names
{"type":"action","name":"app_prev"|"app_next"|"desktop_prev"|"desktop_next"|"task_view"}
```

Both apps ship together, so `scroll`'s `value` field is replaced outright rather than aliased.

## Gesture mapping

| Gesture | Packet | Windows result |
|---|---|---|
| 1-finger move / tap / long-press | `move`, `click`, `drag` | unchanged |
| 2-finger tap | `click right` | unchanged |
| 2-finger pan | `scroll {dx,dy}` | wheel + **hwheel** |
| 2-finger flick | `scroll_fling {vx,vy}` | 2-axis inertia |
| Pinch | `zoom` | Ctrl held + wheel notches |
| 3-finger drag | `drag start` + `move` | window drag |
| 3-finger ←/→ | `app_prev` / `app_next` | Alt+Shift+Tab / Alt+Tab |
| 3-finger ↑ / ↓ | `task_view` / `show_desktop` | Win+Tab / Win+D |
| 4-finger ←/→ | `desktop_prev` / `desktop_next` | Win+Ctrl+← / → |
| 4-finger ↑ / ↓ | `volume_up` / `volume_down` | unchanged |

Scroll direction stays content-follows-finger, which is what the code already does
(`touchpad_screen.dart`: "Positive dy (swipe down) → positive scroll value"). Horizontal sign must
be confirmed on hardware: swipe right should move content right, which is likely a *negative*
`HWHEEL` delta.

## Server changes

All in `windows_server/server/action_executor.py` unless noted.

**Replace `pyautogui.scroll` with raw ctypes calls.** Two findings from the installed pyautogui
0.9.54 justify this:

1. `_scroll()` calls `_position()` *and* `_size()` on every invocation — two extra Win32
   round-trips per tick inside the 120 Hz MoveLoop.
2. `_sendMouseEvent` passes `dwData` to `mouse_event` **raw and unmultiplied**. A wheel notch is
   120, so the current `scroll` `value` is really in 1/120-notch units. The app has been doing
   high-resolution scrolling by accident, which is why feel varies between Chrome (honours
   sub-notch deltas) and Explorer (accumulates to 120).

Add `_raw_scroll` and `_raw_hscroll` mirroring the existing `_raw_move`, using
`MOUSEEVENTF_WHEEL` (0x0800) and `MOUSEEVENTF_HWHEEL` (0x1000). High-resolution sub-notch deltas
are kept as the intended behaviour and documented in units of 1/120 notch.

**2-D scroll state.** `_pending_scroll` and `_scroll_velocity` become x/y pairs; `_movement_loop`
drains both with the existing sub-unit remainder and friction handling.

**Zoom.** `zoom` `start` presses and holds Ctrl; `update` multiplies into an accumulated
`log2(scale)` and emits a ±120 notch each time a step threshold (≈0.10, roughly browser zoom steps)
is crossed; `end` releases Ctrl.

**Stuck-modifier watchdog — required.** A held Ctrl that never releases is genuinely disruptive. Two
guards:

- A timer releases Ctrl if no `zoom update` arrives for ~400 ms.
- `ws_server._handle_connection`'s `finally` block calls a new
  `CommandParser.on_client_disconnected()` → `ActionExecutor.release_all()`, releasing Ctrl **and
  ending any active drag.**

The second guard fixes an existing bug: `drag_start()` presses the left mouse button, and a client
that disconnects mid-drag today leaves it held down forever.

**New actions.** Register `app_prev`, `app_next`, `desktop_prev`, `desktop_next`, `task_view` in
`CommandParser._actions` with matching `ActionExecutor` methods.

## Risks

| Risk | Mitigation |
|---|---|
| Stuck Ctrl after a mid-pinch disconnect | Idle watchdog + disconnect hook, both above |
| Pinch and scroll fighting each other | Explicit mode lock held until all fingers lift |
| Horizontal wheel sign wrong | Confirm on hardware; single constant to flip |
| Sub-notch scrolling feels dead in older apps | Accept — direction and inertia still work; whole-notch mode is a later toggle if needed |
| Refactor regresses tap/drag timing | Port existing constants verbatim; cover each with a unit test before changing behaviour |

## Verification

**Dart** — `cd flutter_app && flutter test`. New unit tests drive `GestureRecognizer` with
synthetic contact sequences: pinch in/out emits the right ratios; two-finger pan emits both axes;
mode lock holds once resolved; tap, long-press, double-tap-drag and two-finger tap fire at the
correct timings; three- and four-finger swipes fire once per session.

**Python** — new `windows_server/tests/` run with `pytest`, mocking `_raw_move`, `_raw_scroll`,
`_raw_hscroll` and `keyboard`. Assertions: notch arithmetic and sub-unit remainders, 2-D fling
decay to zero, every Ctrl `keyDown` has a matching `keyUp`, watchdog fires on silence, and
`release_all()` ends an active drag. This is the server's first real test suite —
`test_server.py` is dead code per `CLAUDE.md` and is not extended.

**Manual, on hardware** — `python main_gui.py` plus `flutter run`, then per gesture: pinch in
Chrome and VS Code; two-axis scroll in Excel or a wide page; three-finger drag on a window;
three-finger swipes for Alt+Tab and Task View; four-finger swipes across virtual desktops; volume
on four-finger vertical. Then the disconnect tests: kill the server mid-pinch and mid-drag, and
confirm neither Ctrl nor the left button is left held.

## Note on location

`docs` was added to `.gitignore` in an uncommitted change, so this file is currently untracked.
Adding `!docs/superpowers/` to `.gitignore` will track specs while keeping the personal notes
ignored.
