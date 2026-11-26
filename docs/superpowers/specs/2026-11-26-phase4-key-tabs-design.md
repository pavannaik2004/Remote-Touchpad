# Phase 4: Media, Shortcuts, Numpad and Gamepad tabs

Amends **Phase 4** of `docs/superpowers/specs/2026-11-13-tabs-pairing-design.md`; where they
disagree, this wins. Builds on the Phase 2 tab shell and Phase 3 (Presentation, merged on `main`).

## Context

The roadmap's Phase 4 bundled "Media, Shortcut pad, Numpad/Gamepad" into one phase with a 30 s
held-key watchdog. Brainstorming (2026-11-26) settled:

- **Four separate tabs**: Media, Shortcuts, Numpad, Gamepad (user).
- **Gamepad has a switchable layout**: arrows layout and WASD layout (user). Keys only, no mouse-look.
- **Approach A + heartbeat** (user): the phone sends generic key names, the PC validates them
  against an allow-list; held keys are kept alive by a phone heartbeat instead of a 30 s timeout.

Intended outcome: the phone controls media playback, fires keyboard shortcuts (preset and custom),
types on a real numpad, and plays keyboard games, and **no key can stay stuck on the PC** after the
phone leaves the tab, backgrounds, disconnects or loses Wi-Fi.

## Goals / non-goals / anti-goals

**Goals**
- Four new `TabKind`s: `media`, `shortcuts`, `numpad`, `gamepad` (value names are persisted keys;
  never rename).
- Media: play/pause, prev/next, stop, volume −/mute/+ working in Spotify and YouTube (Chrome).
- Shortcuts: preset grid + user-recorded custom combos that survive restarts.
- Numpad: types into Excel/any text field; sends real numpad keys.
- Gamepad: arrows and WASD layouts, multi-touch (move + jump at once), 8-way D-pad with diagonals.
- A held key is released within ~1.5 s of the phone going silent, and immediately on tab switch,
  ▦ overview, app hidden, ⏏, server stop.

**Non-goals**: now-playing metadata; mouse-look or analog sticks; real XInput gamepad emulation;
editing/reordering presets; key auto-repeat on the PC for held gamepad keys (synthetic keys don't
auto-repeat in Windows — the gamepad is for games that poll key state, not text editing);
Ctrl+Alt+Del (cannot be injected).

**Anti-goals**: a stuck key or modifier on the PC; a heartbeat repeat re-pressing a key (would type
repeats in a text field); the parser raising on bad input; ⚙ sensitivity shown on a tab that has no
cursor; any change to touchpad feel.

## Approaches (decided)

- **A. Generic key packets + PC allow-list** *(chosen)*. Phone owns all layouts and presets; a new
  preset or custom combo needs no PC change.
- *B. PC-side named shortcut table.* Rejected: custom combos still need generic keys, and every new
  preset becomes a two-app change.
- Held-key safety: **heartbeat** *(chosen)* — phone re-sends `key_down` every 0.5 s; PC releases a
  key not refreshed for 1.5 s. *Fixed 30 s limit* rejected: stuck for 30 s after a drop, and cuts
  off deliberate long holds.

## Protocol (phone → PC, after `auth_ok`)

```
{"type":"hotkey","keys":[<str>, ...]}   // 1–4 distinct names; press in order, release in reverse
{"type":"key_down","key":<str>}         // press; if already held, only refreshes its timer
{"type":"key_up","key":<str>}           // release; no-op if not held
action names += "media_play_pause" | "media_next" | "media_prev" | "media_stop"
```

- Names are lowercase and must be in the curated table `server/keys.py:KEYS` (below) — **not**
  `pyautogui.KEYBOARD_KEYS`, which includes `sleep`/`launch*`, no-op Mac names (`fn`, `command`,
  `option`…), shifted characters (`!` presses Shift itself, so it can't be held) and aliases
  (`esc`/`escape`, `enter`/`return`) that would let one physical key be tracked under two names.
  Anything else (unknown name, non-string, empty/oversized list, duplicates) is logged and dropped;
  `CommandParser` never raises.
- Update the protocol block in all three places (`windows_server/server/ws_server.py`,
  `windows_server/server/command_parser.py`, `flutter_app/lib/services/websocket_service.dart`) plus
  CLAUDE.md (protocol block + "Held input must always be released" gains held keys) and README.md.

## Server (`windows_server/`)

**`server/keys.py`** (new) — key injection that games see too
- Why not pyautogui: its `keyDown/keyUp` call `keybd_event(vk, 0, …)` with **scan code 0 and no
  extended flag**, so games reading scan codes (DirectInput/raw input, browser games using
  `KeyboardEvent.code`) miss the key, and arrows go out as non-extended (Shift+arrow misbehaves
  with NumLock on).
- `KEYS: dict[str, tuple[int, bool]]` — canonical name → (virtual-key code, extended). One name per
  physical key: `a`–`z`, `0`–`9`, `f1`–`f12`, `up/down/left/right`, `home/end/pgup/pgdn`,
  `insert/delete`, `esc`, `tab`, `enter`, `space`, `backspace`, `ctrl/shift/alt/win`,
  `printscreen`, unshifted punctuation (`` ` - = [ ] \ ; ' , . / ``), numpad `num0`–`num9`,
  `add/subtract/multiply/divide/decimal`. Extended: arrows, home/end/pgup/pgdn, insert/delete,
  `win`, `divide`, `printscreen`.
- `press(name)` / `release(name)` → `user32.SendInput` with `wVk`, `wScan =
  MapVirtualKeyW(vk, MAPVK_VK_TO_VSC)` and `KEYEVENTF_EXTENDEDKEY` when extended. `combo(names)`
  presses in order, releases in reverse (releasing even if a press failed).
- All OS calls go through one module-level `_send(...)` so tests monkeypatch it.

**`server/action_executor.py`**
- `HOTKEY_MAX_KEYS = 4`, `_KEY_HOLD_TIMEOUT = 1.5` (module constants, exported like
  `PRESENT_ACTIONS`); the allow-list is `keys.KEYS`.
- `hotkey(keys)`: `keys.combo(...)`, errors logged (mirrors `present`).
- `key_down(key)` / `key_up(key)`: held keys live in `self._held: dict[str, float]` (name → last
  refresh, `time.monotonic()`) under a new `self._keys_lock`. `key_down` on a held key only updates
  the timestamp. Press/release via `keys.press/release`.
- If a release raises, the key **stays** in `_held` so the watchdog retries; retry logging is
  throttled (the `zoom_end` / `_zoom_logging_suppressed` lesson in CLAUDE.md).
- Watchdog in `_tick()`: release keys whose refresh is older than `_KEY_HOLD_TIMEOUT`. Placed
  **outside** `with self._move_lock:` like the zoom watchdog. `_keys_lock` is never held while
  taking `_zoom_lock`/`_move_lock` and vice versa (no nesting → no lock-order risk).
- `release_all()` releases all held keys — **except** on the `release_laser=False` path (the
  disconnecting socket is a stale one from a phone that already reconnected). Releasing there would
  drop keys the reconnected phone is still holding, and its next heartbeat would re-press them: the
  "re-press" anti-goal. Rename the flag to say what it means (e.g. `keep_device_state`) through
  `CommandParser.on_client_disconnected` and its `ws_server` caller; anything genuinely abandoned
  is still released by the 1.5 s watchdog.
- Media: `media_play_pause/next/prev/stop` follow the existing volume pattern
  (`keyboard.press_and_release(...)`, `volume_up` at `action_executor.py:407`).

**`server/command_parser.py`**: handlers `_handle_hotkey`, `_handle_key_down`, `_handle_key_up` with
the validation above (import `keys.KEYS`, `HOTKEY_MAX_KEYS`); four new entries in `self._actions`.

## Client (`flutter_app/lib/`)

**`models/tab_model.dart`**
- Add `media`, `shortcuts`, `numpad`, `gamepad` (labels/icons the builder's call, e.g.
  `Icons.music_note`, `Icons.keyboard_command_key`, `Icons.dialpad`, `Icons.sports_esports`).
- Add a `movesCursor` flag (or nullable sensitivity) so button-only kinds have no sensitivity;
  `TabsController.sensitivity` stays safe for them.
- Gamepad layout preference on `TabsController` (`gamepad.layout`, `arrows`|`wasd`, default arrows,
  corrupt value reads as default), mirroring `laserOn`.

**`screens/home_shell.dart`**: four new arms in `_body()` with `ValueKey(kind)`; `_StatusBar` hides
the ⚙ (`Icons.tune`, line ~266) when `!kind.movesCursor`.

**`widgets/press_button.dart`** (new): extract `_PressButton` from `presentation_body.dart:181`
unchanged in behaviour, adding optional `onUp` (fired on up *and* cancel) and an optional
`repeat` (fires `onDown` again after 400 ms, then every ~100 ms while held, phone-side).
`PresentationBody` switches to it.

**`widgets/media_body.dart`**: big ⏯ centre, ⏮/⏭ either side, ⏹ below, row of 🔉 🔇 🔊; volume
buttons use `repeat`. Sends `action` packets. Haptics as Presentation.

**`widgets/shortcuts_body.dart`** + **`models/shortcuts_store.dart`**
- Presets grid: copy, paste, cut, undo, redo, select all, save, find, Win+Shift+S, browser
  back/forward/refresh/new tab/close tab/reopen tab, Alt+F4, Task Manager (Ctrl+Shift+Esc),
  Alt+Tab, F1–F12. Each sends one `hotkey`.
- "+ Custom": a sheet with modifier chips (Ctrl, Shift, Alt, Win) + a key picker (letters, digits,
  F1–F12, arrows, Home/End/PgUp/PgDn, Insert/Delete, Esc, Tab, Enter, Space, common punctuation);
  label auto-generated ("Ctrl+Shift+T"), optional custom name. Long-press a custom tile to delete.
- `ShortcutsStore` persists customs in shared_preferences as JSON (`shortcuts.custom`); a corrupt
  value reads as empty. Picker key names live in one Dart constant that must be a subset of
  `server/keys.py:KEYS` (pinned by a Dart test against a copied list; a server test pins the same
  list against `KEYS`, so a rename on either side fails a test).

**`widgets/numpad_body.dart`**: standard numpad grid — ÷ × − ⌫ / 7 8 9 + / 4 5 6 / 1 2 3 Enter /
0 . Tab. Sends `hotkey` with one key: `num0`–`num9`, `divide`, `multiply`, `subtract`, `add`,
`decimal`, `enter`, `backspace`, `tab`. ⌫ uses `repeat`.

**`services/held_keys.dart`** (new, pure Dart, no Timer/widgets): reference-counted
`down(key)`/`up(key)` returning packets to send, `heartbeat()` returning a `key_down` per held key,
`releaseAll()` returning the `key_up`s. Reference counting covers a key held from two places
(e.g. D-pad diagonal + overlap).

**`widgets/gamepad_body.dart`**
- Segmented toggle Arrows | WASD (persisted). Arrows: 8-way D-pad (↑↓←→) + Space, Enter, Z, X,
  Shift, Esc. WASD: 8-way pad (W A S D) + Space, Shift, Ctrl, E, Q, R, Esc.
- D-pad is one widget tracking its pointer: the finger can slide between directions; diagonals
  hold two keys. Action buttons are `PressButton`s with `onDown`→`down`, `onUp`→`up`; multi-touch
  works because each is its own `Listener`.
- A `Timer.periodic(500 ms)` runs **only while a key is held** and sends `heldKeys.heartbeat()`.
- `dispose`: cancel the timer and send `releaseAll()` synchronously (same rule as
  `TouchpadSurface.dispose`). Switching layout also releases everything first.
- Laid out for landscape; portrait stacks pad above buttons (proportions builder's call).

## Delivery

- Branch `feat/phase4-key-tabs` off `main`. Leave the uncommitted CLAUDE.md/README.md/roadmap-spec
  edits, `ARCHITECTURE.md` and build artefacts out of commits.
- First commit: this design to `docs/superpowers/specs/2026-11-26-phase4-key-tabs-design.md`;
  then superpowers:writing-plans → `docs/superpowers/plans/2026-11-26-phase4-key-tabs.md` (TDD).
- Two milestones, hardware check after each:
  - **4a** `hotkey` + media actions, ⚙ hiding, `PressButton` extraction, Media, Shortcuts, Numpad.
  - **4b** `key_down`/`key_up` + watchdog + `release_all`, `HeldKeys`, Gamepad.

## Calls made by Claude (open to correction)

- Own `SendInput` key path with scan codes + extended flag instead of pyautogui, so games see keys.
- Curated canonical key table instead of all of `pyautogui.KEYBOARD_KEYS`.
- Held keys survive a stale socket's disconnect when the same phone has reconnected.
- Heartbeat 0.5 s / timeout 1.5 s; numpad sends real numpad keys; ⌫ and volume repeat while held.
- 8-way slide-able D-pad; gamepad is keys only (no mouse-look); ⚙ hidden on button-only tabs.
- Media keys reuse the existing `keyboard`-library volume pattern.
- Two milestones (4a press-and-release tabs, 4b Gamepad) in one plan.

## Left to the builder

Icons, labels, exact preset order, button styling within `theme.dart`, portrait/landscape
proportions, the rename of the keep-laser flag, test granularity beyond the list below.

## Verification

**Automated**
- `cd windows_server && python -m pytest tests/ -v` green. New/extended:
  `test_command_parser.py` (hotkey valid/unknown/empty/too long/duplicate/non-string dropped;
  key_down/key_up; media actions; aliases like `escape`/`return` and `sleep` dropped),
  `test_keys.py` (`_send` monkeypatched: arrows carry the extended flag and a non-zero scan code;
  combo releases in reverse, and releases even when a press fails), `test_action_executor.py` with
  `keys`/`keyboard` monkeypatched and `time.monotonic` controlled (repeat `key_down` doesn't
  re-press; watchdog releases at 1.5 s and not before; failed release retried with throttled
  logging; `release_all` releases keys, and the keep-device-state path keeps them).
- `cd flutter_app && flutter analyze && flutter test` green except the known `widget_test.dart`
  failure. New: `held_keys_test.dart`, `shortcuts_store_test.dart`, `tab_model_test.dart`
  additions (new kinds, gamepad layout pref, no sensitivity), widget tests per body with a
  recording `send` (each button's packet; gamepad dispose sends key_up for held keys; heartbeat
  only while held), `home_shell_test.dart` (⚙ hidden on button tabs).

**Manual (gate per milestone)**
1. Media: play/pause, next/prev, stop in Spotify and YouTube; volume hold repeats.
2. Shortcuts: copy/paste, Win+Shift+S, Task Manager, browser tabs; a custom combo survives app restart.
3. Numpad: digits and operators into Excel and Notepad, with NumLock both on and off.
4. Gamepad: in a browser game that reads `KeyboardEvent.code`, hold → plus jump simultaneously;
   diagonal works; WASD layout in a WASD game (ideally one desktop game too). Shift+← in Notepad
   with NumLock on selects text. Hold a key then: switch tab / ▦ / home button / ⏏ / kill app / Wi-Fi off — the key
   is released (Wi-Fi off within ~1.5 s; check in a text field or https://keyboardtester style page).
5. Packaged exe (`python build.py --exe`) passes 1 and 4.
