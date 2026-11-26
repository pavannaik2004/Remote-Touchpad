# Phase 4: Media, Shortcuts, Numpad and Gamepad tabs — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Four new phone tabs (Media, Shortcuts, Numpad, Gamepad) backed by generic key packets that the PC validates against a curated table and injects with scan codes, with held keys kept alive by a heartbeat so none can stick.

**Architecture:** A new `server/keys.py` owns the key table and `SendInput` injection. `ActionExecutor` gains `hotkey`, media actions and held keys (`_held` + a watchdog in `_tick`). `CommandParser` validates and dispatches `hotkey` / `key_down` / `key_up`. On the phone each tab is a new `TabKind` plus a body widget. Shared pieces are `PressButton` (extracted from Presentation), `HeldKeys` (pure ref-counted key state) and `DPad`.

**Tech Stack:** Python 3.12, ctypes `user32.SendInput`, `keyboard`, pytest; Flutter/Dart, shared_preferences, flutter_test.

**Spec:** `docs/superpowers/specs/2026-11-26-phase4-key-tabs-design.md`

## Global Constraints

- Branch `feat/phase4-key-tabs` (exists, holds the spec commit). Never commit `CLAUDE.md`, `README.md`, `ARCHITECTURE.md`, `docs/superpowers/specs/2026-11-13-tabs-pairing-design.md`, `__pycache__/`, `build/`, `dist/` — they carry the user's uncommitted edits or are build artefacts. `git add` explicit paths only.
- Key names are exact, lowercase and canonical: one name per physical key, matched literally (no lower-casing, no aliases).
- `HOTKEY_MAX_KEYS = 4`. Heartbeat **500 ms** (phone). Hold timeout `_KEY_HOLD_TIMEOUT = 1.5` s (PC). Button repeat: first repeat at **400 ms**, then every **100 ms**.
- `CommandParser` never raises; bad packets are logged and dropped.
- `TabKind` value names are persisted keys: `media`, `shortcuts`, `numpad`, `gamepad`. Never rename one.
- A body that holds input releases it in `dispose` synchronously (the `TouchpadSurface.dispose` rule). Never keep bodies alive with `IndexedStack`/`Offstage`.
- Every new packet is documented in all three protocol blocks: `windows_server/server/ws_server.py` (module docstring ~line 40), `windows_server/server/command_parser.py` (docstring), `flutter_app/lib/services/websocket_service.dart` (doc comment ~line 40).
- Server tests: `cd windows_server && python -m pytest tests/ -v`. Client: `cd flutter_app && flutter analyze && flutter test`. The only allowed client failure is the known `test/widget_test.dart` one.

## Review Focus

1. **Finger slides off a gamepad button before lifting.** The key must still be released. `Listener` keeps delivering to the original target; Task 11 pins it.
2. **Same key held from two places** (e.g. two fingers on Space, or the D-pad plus a button). Lifting one finger must not release the key while the other still holds it. Task 10's ref-count tests pin it.
3. **The layout switches while a key is held.** The held key must be released before the new layout's keys appear (Task 11).
4. **A stale socket disconnects after the phone reconnected mid-hold.** The held keys stay down, and nothing is re-pressed (Task 8).
5. **A custom shortcut with only modifiers, or no key at all.** Save stays disabled (Task 6). On the PC, a combo of only modifiers is legal and harmless.

---

# Milestone 4a — press-and-release tabs

### Task 1: `server/keys.py` — key table and scan-code injection

**Files:**
- Create: `windows_server/server/keys.py`
- Test: `windows_server/tests/test_keys.py`

**Interfaces:**
- Produces:
  - `KEYS: dict[str, tuple[int, bool]]`: name → (virtual-key code, extended).
  - `press(name: str) -> None`, `release(name: str) -> None`: raise `KeyError` for an unknown name and `OSError` when SendInput injects nothing.
  - `combo(names: Sequence[str]) -> None`.
  - `_send(vk: int, scan: int, flags: int) -> None`: the single OS call; tests monkeypatch it.

`KEYS` contents (exact):

| names | VK | extended |
|---|---|---|
| `a`–`z` | 0x41–0x5A | no |
| `0`–`9` | 0x30–0x39 | no |
| `f1`–`f12` | 0x70–0x7B | no |
| `left` `up` `right` `down` | 0x25 0x26 0x27 0x28 | yes |
| `pgup` `pgdn` `end` `home` | 0x21 0x22 0x23 0x24 | yes |
| `insert` `delete` | 0x2D 0x2E | yes |
| `printscreen` | 0x2C | yes |
| `win` | 0x5B (VK_LWIN) | yes |
| `backspace` `tab` `enter` `esc` `space` | 0x08 0x09 0x0D 0x1B 0x20 | no |
| `shift` `ctrl` `alt` | 0xA0 0xA2 0xA4 (left-hand VKs) | no |
| `` ` `` `-` `=` `[` `]` `\` `;` `'` `,` `.` `/` | 0xC0 0xBD 0xBB 0xDB 0xDD 0xDC 0xBA 0xDE 0xBC 0xBE 0xBF | no |
| `num0`–`num9` | 0x60–0x69 | no |
| `multiply` `add` `subtract` `decimal` | 0x6A 0x6B 0x6D 0x6E | no |
| `divide` | 0x6F | yes |

- [ ] **Step 1: Write the failing tests** in `tests/test_keys.py`. Use a `sent` fixture that monkeypatches `keys._send` to append `(vk, scan, flags)`.

```python
PHONE_COPY = {...}  # the full name list above, written out literally; flutter_app/test/server_keys.dart holds the same list

def test_table_matches_the_phone_copy():
    assert set(keys.KEYS) == PHONE_COPY

def test_arrow_is_extended_with_a_scan_code(sent):
    keys.press("up"); keys.release("up")
    (vk1, scan1, f1), (vk2, scan2, f2) = sent
    assert vk1 == vk2 == 0x26 and scan1 == scan2 != 0
    assert f1 == keys.KEYEVENTF_EXTENDEDKEY
    assert f2 == keys.KEYEVENTF_EXTENDEDKEY | keys.KEYEVENTF_KEYUP

def test_letter_is_not_extended(sent):
    keys.press("a")
    assert sent == [(0x41, sent[0][1], 0)] and sent[0][1] != 0

def test_combo_presses_in_order_and_releases_in_reverse(sent):
    keys.combo(["ctrl", "shift", "esc"])
    assert [(vk, f & keys.KEYEVENTF_KEYUP) for vk, _, f in sent] == [
        (0xA2, 0), (0xA0, 0), (0x1B, 0), (0x1B, 2), (0xA0, 2), (0xA2, 2)]

def test_combo_releases_what_it_pressed_when_a_press_fails(monkeypatch):
    # _send raises OSError on the esc key-down; ctrl and shift were already down
    # expect: OSError raised, and key-ups for shift then ctrl were sent

def test_unknown_name_raises_keyerror():
    with pytest.raises(KeyError): keys.press("sleep")

def test_input_struct_has_the_win32_size():
    assert ctypes.sizeof(keys._INPUT) == (40 if ctypes.sizeof(ctypes.c_void_p) == 8 else 28)
```

- [ ] **Step 2: Run** `python -m pytest tests/test_keys.py -v`. Expected: FAIL, `ModuleNotFoundError: server.keys`.
- [ ] **Step 3: Implement `server/keys.py`.**
  - `scan = user32.MapVirtualKeyW(vk, 0)` (MAPVK_VK_TO_VSC), computed outside `_send`, so the test sees the real scan code.
  - Send `wVk=vk` **and** `wScan=scan`, without `KEYEVENTF_SCANCODE`. This keeps shortcuts layout-correct (Ctrl+Z stays Z on AZERTY) while giving games a scan code.
  - Constants: `KEYEVENTF_EXTENDEDKEY = 0x1`, `KEYEVENTF_KEYUP = 0x2`, `INPUT_KEYBOARD = 1`.
  - `_INPUT`'s union **must include `MOUSEINPUT`**. Otherwise `sizeof(INPUT)` is wrong and `SendInput` fails with ERROR_INVALID_PARAMETER.
  - `_send` raises `OSError` when `SendInput` returns 0.
  - `combo` releases only the keys it pressed, in reverse order, then re-raises the first error.
  - Module docstring: say why this file exists instead of pyautogui (pyautogui's `keybd_event(vk, 0, …)` sends no scan code and no extended flag).
- [ ] **Step 4: Run** the same command. Expected: PASS.
- [ ] **Step 5: Commit** `git add windows_server/server/keys.py windows_server/tests/test_keys.py && git commit -m "feat(server): key table with scan-code SendInput injection"`

### Task 2: `hotkey` packet and media actions (server)

**Files:**
- Modify: `windows_server/server/action_executor.py`: import, constants, new methods next to `volume_up` (~line 407).
- Modify: `windows_server/server/command_parser.py`: `_handlers`, `_actions`, new handler, docstring.
- Modify: `windows_server/server/ws_server.py`: protocol docstring only.
- Modify: `flutter_app/lib/services/websocket_service.dart`: protocol doc comment only.
- Test: `windows_server/tests/test_action_executor.py`, `windows_server/tests/test_command_parser.py`

**Interfaces:**
- Consumes: `keys.KEYS` and `keys.combo` (Task 1).
- Produces:
  - In `action_executor`: `from server import keys as key_input` (aliased so it doesn't shadow `keys` parameters) and `HOTKEY_MAX_KEYS = 4`.
  - `ActionExecutor.hotkey(names: list[str]) -> None`.
  - `media_play_pause()`, `media_next()`, `media_prev()`, `media_stop()`, all `-> None`.
  - Action names `media_play_pause`, `media_next`, `media_prev`, `media_stop`.

- [ ] **Step 1: Write the failing tests.**
  - Executor, with a new fixture `combos` that monkeypatches `ae.key_input.combo` to record:
    - `test_hotkey_sends_one_combo`: `ex.hotkey(["ctrl","c"])` records `[["ctrl","c"]]`.
    - `test_hotkey_swallows_injection_errors`: `combo` raises `OSError`, and `hotkey` doesn't raise.
    - `test_media_actions_press_the_media_key` (parametrize, using the existing `keys` FakeKeyboard fixture):
      - `media_play_pause` → `"play/pause media"`
      - `media_next` → `"next track"`
      - `media_prev` → `"previous track"`
      - `media_stop` → `"stop media"`
  - Parser:
    - `test_hotkey_dispatches`: `{"type":"hotkey","keys":["ctrl","shift","t"]}` → calls `[("hotkey", (["ctrl","shift","t"],))]`.
    - `test_bad_hotkey_dropped` (parametrize; each results in `calls == []`):
      - `"keys": []`
      - `["ctrl","shift","alt","win","t"]` (5 keys)
      - `["ctrl","ctrl"]`
      - `["Ctrl","c"]`
      - `["escape"]`
      - `["sleep"]`
      - `"ctrl+c"`
      - `[1]`
      - the `keys` field missing
    - `test_media_actions_dispatch` (parametrize over the 4 names).
- [ ] **Step 2: Run** `python -m pytest tests/test_action_executor.py tests/test_command_parser.py -v`. Expected: the new tests FAIL.
- [ ] **Step 3: Implement.**
  - `hotkey` wraps `key_input.combo(names)` in try/log, like `present`.
  - Media methods follow the `volume_up` pattern.
  - Parser `_handle_hotkey`: valid only when `keys` is a `list`, has 1 to `HOTKEY_MAX_KEYS` entries, every entry is a `str` that is in `KEYS`, and there are no duplicates. Otherwise log a warning.
  - Add `{"type":"hotkey","keys":[<str>,...]}` (1–4 distinct names from `server/keys.py`) and the 4 action names to all three protocol blocks.
- [ ] **Step 4: Run** the full suite, `python -m pytest tests/ -v`. Expected: PASS.
- [ ] **Step 5: Commit** the four modified source files plus the two test files: `feat(server): hotkey packet and media actions`.

### Task 3: Extract `PressButton` with `onUp` and repeat

**Files:**
- Create: `flutter_app/lib/widgets/press_button.dart`
- Modify: `flutter_app/lib/widgets/presentation_body.dart`: delete `_PressButton` (~line 179) and use `PressButton`.
- Test: `flutter_app/test/press_button_test.dart`

**Interfaces:**
- Produces: `PressButton({Key? key, required VoidCallback onDown, VoidCallback? onUp, bool repeat = false, required Color color, required Widget child})`.
  - `onDown` fires on pointer down.
  - `onUp` fires on pointer up **and** on cancel, but not on dispose.
  - With `repeat`, `onDown` fires again at 400 ms, then every 100 ms, until up, cancel or dispose.

- [ ] **Step 1: Write the failing tests** (`tester.startGesture` on the button):
  - `fires onDown once on touch down, onUp on lift`: down → `downs == 1, ups == 0`; up → `ups == 1`.
  - `cancel fires onUp`: `gesture.cancel()` → `ups == 1`.
  - `repeat fires at 400 ms then every 100 ms`: after down, `pump(399ms)` → 1; `pump(1ms)` → 2; `pump(200ms)` → 4; up, then `pump(500ms)` → still 4.
  - `without repeat, holding fires once`: `pump(1s)` → 1.
  - `dispose while held cancels the repeat`: hold, `pumpWidget(SizedBox())`. No pending-timer failure, and `ups == 0`.
- [ ] **Step 2: Run** `flutter test test/press_button_test.dart`. Expected: FAIL, the file doesn't exist.
- [ ] **Step 3: Implement.** Move `_PressButtonState`'s look and behaviour unchanged. Add the `Timer` for repeat and cancel it in up, cancel and `dispose`. In `presentation_body.dart`, replace `_PressButton(` with `PressButton(`.
- [ ] **Step 4: Run** `flutter test test/press_button_test.dart test/presentation_body_test.dart`. Expected: PASS.
- [ ] **Step 5: Commit**: `refactor(app): shared PressButton with release and repeat`.

### Task 4: Media tab, and ⚙ hidden on button-only tabs

**Files:**
- Modify: `flutter_app/lib/models/tab_model.dart`: `movesCursor`, default sensitivity params, `media`.
- Create: `flutter_app/lib/widgets/media_body.dart`
- Modify: `flutter_app/lib/screens/home_shell.dart`: `_body()` arm; `_StatusBar` gets `showSettings`.
- Modify: `flutter_app/test/tab_overview_test.dart`: the "every kind is open" test opens `TabKind.values`.
- Test: `flutter_app/test/media_body_test.dart`, `test/tab_model_test.dart`, `test/home_shell_test.dart`

**Interfaces:**
- Consumes: `PressButton` (Task 3).
- Produces:
  - `TabKind` gains `final bool movesCursor` (default `true`). The constructor's sensitivity params become optional, with defaults `minSensitivity: 0.3, maxSensitivity: 3.0, sensitivityDivisions: 27, defaultSensitivity: 1.5`.
  - `TabKind.media(label: 'Media', icon: Icons.music_note, movesCursor: false)`.
  - `MediaBody({Key? key, required void Function(Map<String, dynamic>) send})`.
  - Button keys: `Key('media.<action name>')`, one per action.

- [ ] **Step 1: Write the failing tests.**
  - `media_body_test`: tapping each keyed button sends `{'type':'action','name':<name>}` for these 7: `media_prev`, `media_play_pause`, `media_next`, `media_stop`, `volume_down`, `mute`, `volume_up`. Holding `volume_up` for 400 ms + 200 ms sends 4 `volume_up` packets. Holding `media_play_pause` sends 1.
  - `tab_model_test`: `TabKind.media.movesCursor` is false; `touchpad`, `airMouse` and `presentation` are true; `media` restores after a restart.
  - `home_shell_test`:
    - `media tab builds MediaBody and hides sensitivity`: `find.byTooltip('Sensitivity')` finds nothing.
    - The touchpad tab still finds it.
- [ ] **Step 2: Run** `flutter test test/media_body_test.dart test/tab_model_test.dart test/home_shell_test.dart`. Expected: FAIL.
- [ ] **Step 3: Implement.**
  - Layout: a big ⏯ in the centre with ⏮/⏭ either side, ⏹ below, then a row of 🔉 🔇 🔊. The volume buttons use `repeat: true`.
  - Haptics: `mediumImpact` on ⏯ ⏮ ⏭; `selectionClick` on the rest.
  - In `_StatusBar`, render the `IconButton` only when `showSettings` is true, passing `_tabs.active.movesCursor`.
- [ ] **Step 4: Run** `flutter analyze && flutter test`. Expected: PASS, except `widget_test.dart`.
- [ ] **Step 5: Commit**: `feat(app): Media tab; no sensitivity on button-only tabs`.

### Task 5: Phone key names, shortcut presets and `ShortcutsStore`

**Files:**
- Create: `flutter_app/lib/models/key_names.dart`, `flutter_app/lib/models/shortcuts_store.dart`
- Create: `flutter_app/test/server_keys.dart`, a test helper: `const serverKeys = <String>{...}`, the same literal list as `PHONE_COPY` in Task 1.
- Test: `flutter_app/test/key_names_test.dart`, `flutter_app/test/shortcuts_store_test.dart`

**Interfaces:**
- Produces, in `key_names.dart`:
  - `const modifierKeys = ['ctrl','shift','alt','win']`.
  - `const pickerKeys = <String>[...]`: `a`–`z`, `0`–`9`, `f1`–`f12`, the 4 arrows, `home end pgup pgdn insert delete esc tab enter space backspace`, and the 11 punctuation keys.
  - `String keyLabel(String name)`:
    - `ctrl`→`Ctrl`, `shift`→`Shift`, `alt`→`Alt`, `win`→`Win`
    - letters upper-cased, `f5`→`F5`
    - arrows → `↑ ↓ ← →`
    - `pgup`→`PgUp`, `pgdn`→`PgDn`, `esc`→`Esc`, `space`→`Space`
    - anything else: first letter capitalised.
  - `String comboLabel(List<String> keys)`: labels joined with `+`.
- Produces, in `shortcuts_store.dart`:
  - `class Shortcut { const Shortcut(this.label, this.keys); final String label; final List<String> keys; Map<String,dynamic> toJson(); static Shortcut? fromJson(Object? json); }`. `fromJson` returns null on a bad shape.
  - `const presetShortcuts = <Shortcut>[...]`, in this order:
    - Copy `ctrl c` · Paste `ctrl v` · Cut `ctrl x` · Undo `ctrl z` · Redo `ctrl y` · Select all `ctrl a`
    - Save `ctrl s` · Find `ctrl f` · Snip `win shift s`
    - Back `alt left` · Forward `alt right` · Refresh `f5`
    - New tab `ctrl t` · Close tab `ctrl w` · Reopen tab `ctrl shift t`
    - Switch app `alt tab` · Close app `alt f4` · Task Manager `ctrl shift esc`
    - `F1`–`F12` (`f1`…`f12`)
  - `class ShortcutsStore extends ChangeNotifier { ShortcutsStore(SharedPreferences prefs); List<Shortcut> get custom; void add(Shortcut s); void remove(int index); }`. It persists JSON under `shortcuts.custom`.

- [ ] **Step 1: Write the failing tests.**
  - `key_names_test`:
    - Every name in `modifierKeys`, `pickerKeys` and every preset's `keys` is in `serverKeys`.
    - `comboLabel(['ctrl','shift','t']) == 'Ctrl+Shift+T'`.
    - `comboLabel(['win','shift','s']) == 'Win+Shift+S'`.
    - `keyLabel('pgup') == 'PgUp'`.
  - `shortcuts_store_test`:
    - It starts empty.
    - `add` then a new store on the same prefs has the shortcut (label and keys).
    - `remove(0)` persists.
    - `add` notifies.
    - Corrupt values `'not json'`, `'{}'` and `'[{"label":1,"keys":"x"}]'` each read as empty without throwing.
    - A list mixing one valid and one bad entry keeps the valid one.
- [ ] **Step 2: Run** `flutter test test/key_names_test.dart test/shortcuts_store_test.dart`. Expected: FAIL.
- [ ] **Step 3: Implement** both files.
- [ ] **Step 4: Run** the same command. Expected: PASS.
- [ ] **Step 5: Commit**: `feat(app): key names, shortcut presets and custom shortcut store`.

### Task 6: Shortcuts tab with custom recording

**Files:**
- Modify: `flutter_app/lib/models/tab_model.dart`: `shortcuts(label: 'Shortcuts', icon: Icons.keyboard_command_key, movesCursor: false)`.
- Create: `flutter_app/lib/widgets/shortcuts_body.dart`, `flutter_app/lib/widgets/custom_shortcut_sheet.dart`
- Modify: `flutter_app/lib/screens/home_shell.dart`: new `required ShortcutsStore shortcuts` param and a `_body()` arm.
- Modify: `flutter_app/lib/screens/connect_screen.dart` (~line 127): build `ShortcutsStore(prefs)` from the same prefs instance and pass it.
- Modify: `flutter_app/test/home_shell_test.dart`: `pumpShell` passes a store.
- Test: `flutter_app/test/shortcuts_body_test.dart`

**Interfaces:**
- Consumes: `presetShortcuts`, `ShortcutsStore`, `Shortcut`, `modifierKeys`, `pickerKeys`, `comboLabel` (Task 5).
- Produces:
  - `ShortcutsBody({Key? key, required void Function(Map<String,dynamic>) send, required ShortcutsStore store})`.
  - `Future<Shortcut?> showCustomShortcutSheet(BuildContext context)`.
  - The keys widget tests rely on:
    - `Key('shortcuts.add')` for the + Custom tile.
    - `Key('custom.mod.<name>')` for each modifier chip.
    - `Key('custom.key.<name>')` for each key chip.
    - `Key('custom.name')` for the name field.
    - `Key('custom.save')` for the save button.

Tiles fire on **tap** (on release), not on touch down. Custom tiles also take a long-press to delete, and an instant-fire tile would send the shortcut at the start of every long-press.

- [ ] **Step 1: Write the failing tests.**
  - Tapping the `Copy` tile sends `{'type':'hotkey','keys':['ctrl','c']}`, and `F5` sends `['f5']`.
  - Custom flow:
    - Tap `shortcuts.add`, then `custom.mod.ctrl`, `custom.mod.shift`, `custom.key.t`, then `custom.save`.
    - A tile labelled `Ctrl+Shift+T` appears, and `store.custom.single.keys == ['ctrl','shift','t']`.
    - Tapping that tile sends those keys.
  - Modifiers are ordered ctrl, shift, alt, win whatever order they were tapped in.
  - With only modifiers selected, `custom.save` is disabled.
  - With a name typed, the tile shows the name.
  - Long-press a custom tile, confirm `Delete` → the tile is gone and the store is empty.
  - `home_shell_test`: the shortcuts tab builds `ShortcutsBody` and has no Sensitivity tooltip.
- [ ] **Step 2: Run** `flutter test test/shortcuts_body_test.dart test/home_shell_test.dart`. Expected: FAIL.
- [ ] **Step 3: Implement.**
  - A scrollable grid: presets, then custom tiles, then the + Custom tile. Tiles use `InkWell` `onTap`, with `selectionClick` haptics.
  - The sheet uses `FilterChip`s for the modifiers, a `Wrap` of `ChoiceChip`s over `pickerKeys` labelled via `keyLabel`, and an optional name `TextField`.
  - The body listens to the store and rebuilds.
- [ ] **Step 4: Run** `flutter analyze && flutter test`. Expected: PASS, except `widget_test.dart`.
- [ ] **Step 5: Commit**: `feat(app): Shortcuts tab with custom combos`.

### Task 7: Numpad tab

**Files:**
- Modify: `flutter_app/lib/models/tab_model.dart`: `numpad(label: 'Numpad', icon: Icons.dialpad, movesCursor: false)`.
- Create: `flutter_app/lib/widgets/numpad_body.dart`
- Modify: `flutter_app/lib/screens/home_shell.dart`: a `_body()` arm.
- Test: `flutter_app/test/numpad_body_test.dart`

**Interfaces:**
- Produces:
  - `NumpadBody({Key? key, required void Function(Map<String,dynamic>) send})`.
  - Each button has `Key('numpad.<key name>')`.
  - A top-level `const numpadKeys = <String>[...]`: the 19 names below.

Grid (rows; `enter` spans two rows, `num0` spans two columns):
```
divide   multiply  subtract  backspace
num7     num8      num9      add
num4     num5      num6      enter
num1     num2      num3      (enter)
num0     (num0)    decimal   tab
```
Labels: `÷ × − ⌫ 7 8 9 + 4 5 6 ↵ 1 2 3 0 . ⇥`.

- [ ] **Step 1: Write the failing tests.**
  - Touching each of the 19 buttons sends `{'type':'hotkey','keys':[<name>]}` on touch down.
  - `numpadKeys` ⊂ `serverKeys`.
  - Holding `backspace` for 400 ms + 200 ms sends 4 `backspace` packets.
  - Holding `num5` sends 1.
  - `home_shell_test`: the numpad tab builds `NumpadBody` with no Sensitivity tooltip.
- [ ] **Step 2: Run** `flutter test test/numpad_body_test.dart test/home_shell_test.dart`. Expected: FAIL.
- [ ] **Step 3: Implement** with `PressButton`, putting `repeat: true` on `backspace` only.
- [ ] **Step 4: Run** `flutter analyze && flutter test`. Expected: PASS, except `widget_test.dart`.
- [ ] **Step 5: Commit**: `feat(app): Numpad tab sends real numpad keys`.

### Milestone 4a gate (manual, with the user)

- [ ] Run `python main_gui.py` and `flutter run` on the phone. Spec manual checks 1–3:
  - **Media** in Spotify and YouTube; holding a volume button repeats.
  - **Shortcuts:** copy/paste, Win+Shift+S, Task Manager, browser tabs; a custom combo survives an app restart.
  - **Numpad:** digits and operators into Excel and Notepad, with NumLock on and with it off.
- [ ] Report the results to the user. If a check fails, stop and fix it before starting 4b.

---

# Milestone 4b — held keys and the Gamepad

### Task 8: Held keys in `ActionExecutor`, and the flag rename

**Files:**
- Modify: `windows_server/server/action_executor.py`: `_held`, `_keys_lock`, `key_down`/`key_up`, a watchdog call at the top of `_tick` (~line 164, before `with self._move_lock:`), and `release_all` (~line 494).
- Modify: `windows_server/server/command_parser.py`: `on_client_disconnected(keep_device_state: bool = False)`.
- Modify: `windows_server/server/ws_server.py` (~line 293): `on_client_disconnected(keep_device_state=reconnected)`, with its comment updated to mention held keys.
- Test: `windows_server/tests/test_action_executor.py`, `tests/test_command_parser.py` (~lines 129–137), `tests/test_ws_server.py` (~line 270).

**Interfaces:**
- Consumes: `key_input.press` / `key_input.release` (Task 1).
- Produces:
  - `_KEY_HOLD_TIMEOUT = 1.5`.
  - `ActionExecutor.key_down(name: str) -> None` and `key_up(name: str) -> None`.
  - `release_all(self, keep_device_state: bool = False) -> None`, which replaces `release_laser`. `keep_device_state=True` keeps both the laser and held keys.
  - `CommandParser.on_client_disconnected(keep_device_state: bool = False)` calls `release_all(keep_device_state=True)` when set, and `release_all()` otherwise.

Behaviour:
- `_held: dict[str, float]` (name → last refresh time) is guarded by `_keys_lock`. `_keys_lock` is never nested with `_zoom_lock` or `_move_lock`.
- `key_down`:
  - If the key is already held, it only refreshes the timestamp.
  - If not, it presses the key and records it only if the press succeeded.
- `key_up` on a held key releases it and forgets it. If the release fails, the timestamp is set to `float("-inf")` so the next tick retries.
- The watchdog `_release_stale_keys()` releases every key whose `now - t > _KEY_HOLD_TIMEOUT`.
  - A key whose release fails stays held and is retried every tick.
  - Logging is throttled by `_keys_logging_suppressed`: log once, then stay silent until a release succeeds. This mirrors `_zoom_logging_suppressed`.

- [ ] **Step 1: Write the failing tests.** Fixtures: `held` monkeypatches `ae.key_input.press` and `ae.key_input.release` to record; `now` controls `ae.time.monotonic`.
  - `test_key_down_presses_once_and_repeats_only_refresh`: two `key_down("space")` → a single press.
  - `test_key_up_releases_and_forgets`, and `test_key_up_of_unheld_key_does_nothing`.
  - `test_failed_press_is_not_tracked`: press raises → `key_up` releases nothing.
  - `test_watchdog_releases_after_timeout`:
    - down at t=0, `_tick()` at 1.4 → no release;
    - `key_down` at 1.0 (heartbeat), `_tick()` at 2.4 → no release;
    - `_tick()` at 2.6 → released.
  - `test_failed_key_up_is_retried_on_next_tick`.
  - `test_key_watchdog_throttles_logging`: release always fails; 100 ticks past the timeout → ≤ 1 error/warning logged. Use the `LogRecorder` pattern at ~line 308.
  - `test_release_all_releases_held_keys`.
  - `test_keep_device_state_keeps_keys_and_laser`. This replaces `test_release_all_can_keep_the_laser` (~line 508).
  - Parser and ws_server: the existing keep-laser tests now expect `("release_all", (), {"keep_device_state": True})`.
- [ ] **Step 2: Run** `python -m pytest tests/test_action_executor.py tests/test_command_parser.py tests/test_ws_server.py -v`. Expected: the new and renamed tests FAIL.
- [ ] **Step 3: Implement** as specified above. `release_all`: unless `keep_device_state` is set, release all held keys (outside other locks) and call `set_laser(False)`. Update the `release_all` docstring and the comment at `ws_server.py:284-292`.
- [ ] **Step 4: Run** `python -m pytest tests/ -v`. Expected: PASS.
- [ ] **Step 5: Commit** the three source files and three test files: `feat(server): held keys with a 1.5 s heartbeat watchdog`.

### Task 9: `key_down` / `key_up` packets

**Files:**
- Modify: `windows_server/server/command_parser.py`, plus the protocol blocks in `ws_server.py` and `flutter_app/lib/services/websocket_service.dart`.
- Test: `windows_server/tests/test_command_parser.py`

**Interfaces:**
- Consumes: `ActionExecutor.key_down/key_up` (Task 8), `keys.KEYS`.
- Produces: the packets `{"type":"key_down","key":<str>}` and `{"type":"key_up","key":<str>}`.

- [ ] **Step 1: Write the failing tests.**
  - `{"type":"key_down","key":"w"}` → `[("key_down", ("w",))]`, and the same for `key_up`.
  - Dropped (`calls == []`) for each of: `"key": "W"`, `"escape"`, `5`, `None`, missing.
- [ ] **Step 2: Run** `python -m pytest tests/test_command_parser.py -v`. Expected: FAIL.
- [ ] **Step 3: Implement** `_handle_key_down` and `_handle_key_up`, valid only when `key` is a `str` in `KEYS`. Document both packets in all three protocol blocks: "`key_down` repeats every 0.5 s while held, and the PC releases a key not refreshed for 1.5 s."
- [ ] **Step 4: Run** `python -m pytest tests/ -v`. Expected: PASS.
- [ ] **Step 5: Commit**: `feat(server): key_down and key_up packets`.

### Task 10: `HeldKeys` and `DPad`

**Files:**
- Create: `flutter_app/lib/services/held_keys.dart`, `flutter_app/lib/widgets/dpad.dart`
- Test: `flutter_app/test/held_keys_test.dart`, `flutter_app/test/dpad_test.dart`

**Interfaces:**
- Produces, in `held_keys.dart` (pure Dart; no Timer, no widgets). Every method returns `List<Map<String, dynamic>>`:
  - `down(String key)` returns `[{'type':'key_down','key':key}]` only when the key's count goes 0→1, otherwise `[]`.
  - `up(String key)` returns `[{'type':'key_up','key':key}]` only when the count goes 1→0. It returns `[]` for a key that isn't held.
  - `heartbeat()` returns one `key_down` per held key.
  - `releaseAll()` returns one `key_up` per held key and clears everything.
  - `bool get isEmpty`.
- Produces, in `dpad.dart`:
  - `Set<String> dpadDirections(Offset fromCentre, double radius, {required String up, required String down, required String left, required String right})`:
    - Within the dead zone, `< 0.3 * radius`, it returns `{}`.
    - Otherwise it returns the 8-way sector, 45° wide, centred on the axes and diagonals. Diagonals return two keys.
    - Screen y points down.
    - Beyond the radius it still returns a direction.
  - `DPad({Key? key, required String up, required String down, required String left, required String right, required void Function(String) onDown, required void Function(String) onUp})`:
    - It tracks the first pointer only.
    - On down and on each move it diffs the new direction set against the old one: `onUp` for keys that left the set, `onDown` for keys that entered it.
    - On up or cancel it releases everything it holds. Dispose makes no callbacks.

- [ ] **Step 1: Write the failing tests.**
  - `held_keys_test`:
    - `down('a')` twice → one packet, then `up('a')` once → `[]`, and again → `key_up`.
    - `up` of an unheld key → `[]`.
    - `heartbeat` lists every held key, with no duplicates.
    - `releaseAll` → `key_up` for each held key, then `isEmpty` is true and `heartbeat()` returns `[]`.
  - `dpad_test`: pure cases at `radius = 100`:
    - `(0,-50)` → `{up}`
    - `(50,-50)` → `{up,right}`
    - `(-50,50)` → `{down,left}`
    - `(10,0)` → `{}`
    - `(-200,0)` → `{left}`
  - `dpad_test`, widget: a gesture from centre to the up zone, then to the right zone, then lifted, records `down:up, up:up, down:right, up:right`.
- [ ] **Step 2: Run** `flutter test test/held_keys_test.dart test/dpad_test.dart`. Expected: FAIL.
- [ ] **Step 3: Implement** both files. `DPad` draws a circle with four arrow/letter labels from the key names via `keyLabel`, and highlights the active directions.
- [ ] **Step 4: Run** the same command. Expected: PASS.
- [ ] **Step 5: Commit**: `feat(app): ref-counted held keys and an 8-way D-pad`.

### Task 11: Gamepad tab

**Files:**
- Modify: `flutter_app/lib/models/tab_model.dart`: `gamepad(label: 'Gamepad', icon: Icons.sports_esports, movesCursor: false)`, `enum GamepadLayout { arrows, wasd }`, and the layout preference.
- Create: `flutter_app/lib/widgets/gamepad_body.dart`
- Modify: `flutter_app/lib/screens/home_shell.dart`: a `_body()` arm passing `tabs`.
- Test: `flutter_app/test/gamepad_body_test.dart`, `test/tab_model_test.dart`, `test/home_shell_test.dart`

**Interfaces:**
- Consumes: `HeldKeys`, `DPad` (Task 10), `PressButton` with `onUp` (Task 3).
- Produces:
  - `TabsController.gamepadLayout` (getter) and `setGamepadLayout(GamepadLayout)`, stored under `gamepad.layout` as the enum name. The default is `arrows`; a corrupt or unknown value reads as `arrows`. Mirror `laserOn`.
  - `GamepadBody({Key? key, required void Function(Map<String,dynamic>) send, required TabsController tabs})`.
  - Keys:
    - `Key('gamepad.btn.<key>')` for each action button.
    - `Key('gamepad.dpad')` for the D-pad.
    - `Key('gamepad.layout.arrows')` and `Key('gamepad.layout.wasd')` for the segmented toggle.

Layouts (exact):
- **arrows**: the D-pad on `up`/`down`/`left`/`right`; buttons `space`, `enter`, `z`, `x`, `shift`, `esc`.
- **wasd**: the D-pad on `w`/`s`/`a`/`d`; buttons `space`, `shift`, `ctrl`, `e`, `q`, `r`, `esc`.

Behaviour:
- Every `HeldKeys` result is sent.
- A `Timer.periodic(500 ms)` starts when `HeldKeys` goes from empty to non-empty, and is cancelled when it is empty again. Each tick sends `heartbeat()`.
- `dispose` cancels the timer and sends `releaseAll()` synchronously.
- Changing the layout first sends `releaseAll()`, then persists the new layout and rebuilds.

- [ ] **Step 1: Write the failing tests.**
  - Holding `gamepad.btn.space` sends `key_down space`; lifting sends `key_up space`.
  - While `space` is held, `pump(500ms)` sends another `key_down space`. After lifting, `pump(2s)` sends nothing and leaves no timer pending.
  - Two fingers, one on `space` and one on the D-pad up zone → `key_down space` and `key_down up`. Lifting one leaves the other held.
  - A finger on `space` drags off the button, then lifts → `key_up space`.
  - Unmounting while `x` is held → `key_up x`.
  - Switching to WASD while `space` is held → `key_up space` is sent before anything else, `tabs.gamepadLayout == GamepadLayout.wasd`, and `gamepad.btn.e` exists.
  - Every key of both layouts ⊂ `serverKeys`.
  - `tab_model_test`: the layout defaults to arrows, persists, and a corrupt value (`'sideways'`, `5`) reads as arrows.
  - `home_shell_test`: the gamepad tab builds `GamepadBody` with no Sensitivity tooltip, and hiding the app drops it (`findsNothing`, same shape as the presentation test). Disposal sending `key_up` is already pinned by the unmount test above.
- [ ] **Step 2: Run** `flutter test test/gamepad_body_test.dart test/tab_model_test.dart test/home_shell_test.dart`. Expected: FAIL.
- [ ] **Step 3: Implement.** Landscape puts the D-pad on the left and the buttons on the right. Portrait stacks the pad above the buttons. Buttons give `selectionClick` haptics on down.
- [ ] **Step 4: Run** `flutter analyze && flutter test`. Expected: PASS, except `widget_test.dart`.
- [ ] **Step 5: Commit**: `feat(app): Gamepad tab with arrows and WASD layouts`.

### Task 12: Docs, full verification, gate

**Files:**
- Modify, in the **working tree only — do not commit** (both carry the user's uncommitted edits): `CLAUDE.md` and `README.md`.
  - `CLAUDE.md`:
    - Protocol block: add `hotkey`, `key_down`, `key_up` and the media action names.
    - A paragraph on `server/keys.py` and why it isn't pyautogui.
    - "Held input must always be released" gains held keys: the 1.5 s watchdog in `_tick` outside `_move_lock`; `keep_device_state`; and the phone heartbeat with `GamepadBody.dispose`.
    - Client structure: the four new `TabKind`s, `PressButton`, `HeldKeys`, `DPad` and `ShortcutsStore`.
  - `README.md`: a feature list entry for each new tab.

- [ ] **Step 1:** Make the doc edits above.
- [ ] **Step 2: Run** `cd windows_server && python -m pytest tests/ -v`. Expected: all pass.
- [ ] **Step 3: Run** `cd flutter_app && flutter analyze && flutter test`. Expected: analyze is clean, and the only failure is `widget_test.dart` (`'!timersPending'`).
- [ ] **Step 4: Run** `git status`. Expected: CLAUDE.md, README.md and ARCHITECTURE.md show as modified or untracked and uncommitted. Nothing else of ours is uncommitted.
- [ ] **Step 5: Manual gate (with the user).** Spec manual checks 4–5:
  - **Gamepad:**
    - In a browser game that reads `KeyboardEvent.code`, hold → and jump at the same time; a diagonal works; the WASD layout works in a WASD game.
    - Shift+← in Notepad with NumLock on selects text.
    - Hold a key, then try each of: switch tab, ▦, the home button, ⏏, kill the app, Wi-Fi off. The key is released each time; after Wi-Fi off, within ~1.5 s.
  - **Packaged exe:** `python build.py --exe`, then repeat media and gamepad checks. The build dirties the tracked `build/` and `dist/`; leave those out of commits.
  - If a game ignores the keys, report that before changing anything. The fallback is `KEYEVENTF_SCANCODE` for `key_down`/`key_up` only.
