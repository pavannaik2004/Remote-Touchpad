# Phase 2 Tab Shell Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the phone's `TouchpadScreen`/`GyroScreen` pair with a single `HomeShell`. The
shell hosts Touchpad and Air-mouse **tabs**, with a minimal **⌨ ▦ ⏏** bar and an in-shell tab
overview.

**Architecture:**
- `HomeShell` draws the chrome once: the top status bar, the bottom bar (right-hand column in
  landscape) and the keyboard panel.
- It builds **only** the active tab's body: `TouchpadSurface` or `AirMouseBody`.
- When ▦ is open it builds `TabOverview` *instead* of the body. The body is therefore disposed
  while you pick, so the gyro stops and held input is released.
- Tab state and per-kind sensitivity live in a prefs-backed `TabsController` (a `ChangeNotifier`).

**Tech Stack:** Flutter/Dart (Android), `shared_preferences`, `sensors_plus`, `flutter_test`.

**Spec:** `docs/superpowers/specs/2026-11-20-phase2-tab-shell-design.md`. It amends Phase 2 of
`docs/superpowers/specs/2026-11-13-tabs-pairing-design.md`.

## Global Constraints

- Client-only. **No** server or protocol changes.
- Bottom bar is exactly three buttons: keyboard, tabs (▦), disconnect. No tab strip, no tab names
  in the bar.
- One tab per kind. Kinds in Phase 2: `touchpad`, `airMouse`. Default tab list: `[touchpad]`.
- Closing the last tab, or **Close all**, leaves exactly `[touchpad]` active.
- Only the active body is built. Never use `IndexedStack`/`Offstage` to keep tabs alive.
- Touchpad surface code moves **verbatim**, including the `_lastEventStamp`/`_sinceLastEvent`
  comment block. Do not reintroduce a zero-based clock.
- Persisted keys:
  - `tabs.open`: `List<String>` of `TabKind.name`
  - `tabs.active`: `String`
  - `sensitivity.<kind.name>`: `double`
  - Never rename an enum value; its name is the stored key.
- Sensitivity ranges (from today's sliders):
  - touchpad: min 0.3, max 3.0, 27 divisions, default 1.5
  - airMouse: min 0.2, max 3.0, 28 divisions, default 1.5
- Styling through `AppTheme` (`lib/theme.dart`) constants, as the existing screens do.
- Work on branch `feat/phase2-tab-shell` off `main`. Never stage `CLAUDE.md`, `README.md` or
  `ARCHITECTURE.md` while they carry the user's pre-existing uncommitted edits (see Task 6), nor
  any `.pyc`/`build/`/`dist/` file.

## Review Focus

1. **A stored sensitivity outside its slider range** (hand-edited prefs, or a range narrowed in a
   later build) must be clamped on read. `Slider` asserts `min <= value <= max` and would crash
   the ⚙ sheet. → Task 2 test `sensitivity is clamped to the kind's range`.
2. **Tab prefs naming a kind this build doesn't know** (e.g. `presentation` after a downgrade from
   a Phase 3 build), or listing duplicates, must load as the known kinds only. If nothing is left,
   fall back to the default. → Task 2 test `unknown and duplicate kinds in prefs are dropped`.
3. **Holding a drag (or pinch) and then opening ▦ or switching tabs** must release the PC's left
   button / Ctrl. → Task 1 test `cancel returns the end events synchronously` + Task 3 widget test
   `disposing mid-drag sends drag end`.
4. **Closing the active tab** must land on a neighbour, never on nothing. → Task 2 test
   `closing the active tab selects its neighbour`.
5. **Android back while the overview is open** should close the overview, not leave the app.
   → Task 6 `PopScope` + manual check 6.

---

### Task 1: Recognizer `cancel()` returns its end events synchronously

`cancel()` emits `DragGesture(end)` / `ZoomGesture(end)` on an **async** broadcast stream. A
widget that cancels its subscription in `dispose()` right after calling `cancel()` never receives
them. Return them as well, so a disposing caller can send them directly.

**Files:**
- Modify: `flutter_app/lib/services/gesture_recognizer.dart:406-412` (`cancel`)
- Test: `flutter_app/test/gesture_recognizer_test.dart`

**Interfaces:**
- Produces: `List<GestureEvent> TouchpadGestureRecognizer.cancel()`. It returns, in emission
  order, exactly the events it also emits on `events` (empty when nothing was held). Existing
  callers that ignore the result are unaffected.

- [ ] **Step 1: Write the failing tests** (append to `main()`, using the existing `Harness` and
  `pinch` helper)

```dart
test('cancel returns the end events synchronously', () async {
  final h = Harness();
  h.down(1, 100, 100);
  await h.advance(kLongPressMs + 20); // drag started
  final ended = h.recognizer.cancel();
  expect(ended, hasLength(1));
  expect((ended.single as DragGesture).phase, DragPhase.end);
});

test('cancel mid-zoom returns the zoom end', () async {
  final h = Harness();
  h.down(1, 100, 200);
  h.down(2, 300, 200);
  await pinch(h, 6, 5);
  final ended = h.recognizer.cancel();
  expect((ended.single as ZoomGesture).phase, ZoomPhase.end);
});

test('cancel with nothing held returns nothing', () {
  expect(Harness().recognizer.cancel(), isEmpty);
});
```

- [ ] **Step 2: Run and verify they fail**

Run: `cd flutter_app && flutter test test/gesture_recognizer_test.dart --plain-name "cancel"`
Expected: compile error / FAIL. `cancel()` returns `void`.

- [ ] **Step 3: Implement.** Change `cancel()` to collect each end event into a local list,
  `_emit` it, and return the list. Keep the drag → zoom → drag3 order and the trailing
  `_positions.clear(); _reset();` as they are.

- [ ] **Step 4: Run the whole recognizer suite**

Run: `cd flutter_app && flutter test test/gesture_recognizer_test.dart`
Expected: all PASS, including the existing `cancel ends an active drag`.

- [ ] **Step 5: Commit**

```bash
git add flutter_app/lib/services/gesture_recognizer.dart flutter_app/test/gesture_recognizer_test.dart
git commit -m "feat(app): recognizer cancel() returns its end events synchronously"
```

---

### Task 2: `TabKind` and `TabsController`

**Files:**
- Create: `flutter_app/lib/models/tab_model.dart`
- Test: `flutter_app/test/tab_model_test.dart`

**Interfaces:**
- Produces:
  - `enum TabKind { touchpad, airMouse }`, an enhanced enum with:
    - `final String label` ('Touchpad', 'Air mouse')
    - `final IconData icon` (`Icons.touch_app`, `Icons.threed_rotation`)
    - `final double minSensitivity, maxSensitivity, defaultSensitivity`
    - `final int sensitivityDivisions`
    - values as in Global Constraints
  - `class TabsController extends ChangeNotifier`:
    - `TabsController(SharedPreferences prefs)`: reads state synchronously in the constructor.
    - `List<TabKind> get tabs`: unmodifiable, in open order.
    - `TabKind get active`
    - `List<TabKind> get available`: `TabKind.values` not open, in enum order.
    - `void open(TabKind kind)`: appends if absent, then selects it.
    - `void select(TabKind kind)`: no-op if not open.
    - `void close(TabKind kind)`: if it was active, the tab now at the same index becomes active,
      else the new last one. An empty list becomes `[touchpad]`.
    - `void closeAll()`: → `[touchpad]`, active `touchpad`.
    - `double sensitivity(TabKind kind)`
    - `void setSensitivity(TabKind kind, double value)`: clamps, then persists.
  - Every mutator persists (fire-and-forget `unawaited(prefs.set…)`) and calls
    `notifyListeners()`. Mutators that change nothing don't notify.

- [ ] **Step 1: Write the failing tests.** Each test starts with
  `SharedPreferences.setMockInitialValues({...})` and
  `TabsController(await SharedPreferences.getInstance())`. Restore tests build a second controller
  from the same instance.

```dart
test('defaults to a single active touchpad tab', ...)
  // tabs == [touchpad], active == touchpad, available == [airMouse]
test('open appends, selects, and is idempotent', ...)
  // open(airMouse) twice → tabs == [touchpad, airMouse], active == airMouse
test('select ignores a kind that is not open', ...)
test('closing the active tab selects its neighbour', ...)
  // [touchpad, airMouse] active airMouse; close(airMouse) → active touchpad
  // [touchpad, airMouse] active touchpad; close(touchpad) → tabs [airMouse], active airMouse
test('closing the last tab leaves a fresh touchpad', ...)
  // open(airMouse); close(touchpad); close(airMouse) → tabs == [touchpad], active touchpad
test('closeAll leaves a single touchpad', ...)
  // open(airMouse) (active airMouse); closeAll() → [touchpad], active touchpad
test('state survives a restart', ...)
  // open(airMouse); setSensitivity(airMouse, 2.2); new controller → same tabs, active airMouse, 2.2
test('unknown and duplicate kinds in prefs are dropped', ...)
  // {'tabs.open': ['presentation', 'airMouse', 'airMouse'], 'tabs.active': 'presentation'}
  //   → tabs == [airMouse], active == airMouse
  // {'tabs.open': ['presentation']} → tabs == [touchpad]
test('sensitivity defaults per kind and is clamped to the kind\'s range', ...)
  // fresh: sensitivity(touchpad) == 1.5
  // prefs {'sensitivity.touchpad': 9.0, 'sensitivity.airMouse': 0.01} → 3.0 and 0.2
  // setSensitivity(touchpad, 0.0) → 0.3
test('mutators notify listeners only on change', ...)
  // count addListener calls: select(active) → 0; open(airMouse) → 1
```

- [ ] **Step 2: Run and verify they fail**

Run: `cd flutter_app && flutter test test/tab_model_test.dart`
Expected: FAIL. `tab_model.dart` doesn't exist.

- [ ] **Step 3: Implement `lib/models/tab_model.dart`** to the interface above. Restore: map
  stored names with `TabKind.values.asNameMap()`, drop unknowns and repeats, use `[touchpad]` if
  empty, and use the first tab when `tabs.active` isn't among them.

- [ ] **Step 4: Run and verify they pass**

Run: `cd flutter_app && flutter test test/tab_model_test.dart`
Expected: all PASS.

- [ ] **Step 5: Commit**

```bash
git add flutter_app/lib/models/tab_model.dart flutter_app/test/tab_model_test.dart
git commit -m "feat(app): TabsController with persisted tabs and per-kind sensitivity"
```

---

### Task 3: Extract `TouchpadSurface`

Move the touch surface out of `touchpad_screen.dart` into a reusable body. The surface releases
held input when it is disposed.

**Files:**
- Create: `flutter_app/lib/widgets/touchpad_surface.dart`
- Test: `flutter_app/test/touchpad_surface_test.dart`
- (`touchpad_screen.dart` is left in place until Task 6 deletes it.)

**Interfaces:**
- Consumes: `List<GestureEvent> TouchpadGestureRecognizer.cancel()` (Task 1).
- Produces: `class TouchpadSurface extends StatefulWidget` with
  `const TouchpadSurface({super.key, required void Function(Map<String, dynamic>) send, required double sensitivity})`.
  It fills its parent: a rounded `AppTheme.divider`-bordered black panel with a 12 px margin on
  all sides.

- [ ] **Step 1: Write the failing widget test**

```dart
testWidgets('disposing mid-drag sends drag end', (tester) async {
  final sent = <Map<String, dynamic>>[];
  await tester.pumpWidget(MaterialApp(
    home: TouchpadSurface(send: sent.add, sensitivity: 1.0),
  ));
  final c = tester.getCenter(find.byType(TouchpadSurface));
  // tap, then press again inside kDoubleTapDragMs → drag starts on the second down
  final g = await tester.createGesture();
  await g.down(c, timeStamp: const Duration(milliseconds: 1000));
  await g.up(timeStamp: const Duration(milliseconds: 1060));
  await g.down(c, timeStamp: const Duration(milliseconds: 1100));
  await tester.pump();
  expect(sent, contains({'type': 'drag', 'state': 'start'}));

  await tester.pumpWidget(const MaterialApp(home: SizedBox())); // dispose surface
  expect(sent.last, {'type': 'drag', 'state': 'end'});
  await g.cancel();
});

testWidgets('a sensitivity change reaches the recognizer', (tester) async { ... })
  // pump with sensitivity 1.0, re-pump the same key with 2.0; drag one finger 5 px right
  // with timeStamps, pump 20 ms → last 'move' packet has dx == 10.0
```

- [ ] **Step 2: Run and verify they fail**

Run: `cd flutter_app && flutter test test/touchpad_surface_test.dart`
Expected: FAIL. `touchpad_surface.dart` doesn't exist.

- [ ] **Step 3: Implement `lib/widgets/touchpad_surface.dart`.** Move these from
  `_TouchpadScreenState` **verbatim**:
  - recognizer, `_gestureSub`, `_tickTimer`
  - `_lastEventStamp`/`_sinceLastEvent` with their full comment block
  - `_contact`, `_recordEventTime`, the four pointer handlers
  - `_onGesture`, `_swipeAction`, `_click`
  - the `Listener` + bordered container

  `_sendJson` calls `widget.send`. Then:
  - `didUpdateWidget`: set `_recognizer.sensitivity = widget.sensitivity` when it changed.
  - `dispose`, in this order:
    1. `_tickTimer?.cancel()`
    2. `_gestureSub?.cancel()`
    3. `for (final e in _recognizer.cancel()) _onGesture(e)`
    4. `_recognizer.dispose()`

  Cancelling the subscription first means the end events go out exactly once, synchronously.
  No wakelock, no `SystemChrome`, no status listeners. Those belong to the shell.

- [ ] **Step 4: Run and verify they pass**

Run: `cd flutter_app && flutter test test/touchpad_surface_test.dart test/gesture_recognizer_test.dart`
Expected: all PASS.

- [ ] **Step 5: Commit**

```bash
git add flutter_app/lib/widgets/touchpad_surface.dart flutter_app/test/touchpad_surface_test.dart
git commit -m "feat(app): extract TouchpadSurface and release held input on dispose"
```

---

### Task 4: Extract `AirMouseBody`

**Files:**
- Create: `flutter_app/lib/widgets/air_mouse_body.dart`
- (`gyro_screen.dart` stays until Task 6 deletes it.)

**Interfaces:**
- Produces: `class AirMouseBody extends StatefulWidget` with
  `const AirMouseBody({super.key, required void Function(Map<String, dynamic>) send, required double sensitivity})`.

- [ ] **Step 1: Implement.** From `gyro_screen.dart`, move these unchanged (copy, not shared):
  - `GyroService` start/subscribe/dispose
  - the `move` forwarding
  - `_click`
  - `_buildClickArea` (left pad, `_ScrollStrip`, right pad)
  - the `_ScrollStrip` class

  Then:
  - `initState` sets `_gyro.sensitivity = widget.sensitivity`.
  - `didUpdateWidget` updates it.
  - `build` sets `_gyro.isLandscape` from `MediaQuery.orientationOf(context)`, as today.
  - **Drop:** its top bar, bottom toolbar, keyboard panel, wakelock, `_disconnect`, `Navigator`
    use and `_GyroSensSheet`.

  No unit test: `GyroService` needs the sensors platform channel. Behaviour is covered by manual
  check 2 in Task 6.

- [ ] **Step 2: Verify it analyses clean**

Run: `cd flutter_app && flutter analyze lib/widgets/air_mouse_body.dart`
Expected: `No issues found!`

- [ ] **Step 3: Commit**

```bash
git add flutter_app/lib/widgets/air_mouse_body.dart
git commit -m "feat(app): extract AirMouseBody from GyroScreen"
```

---

### Task 5: `TabOverview`

**Files:**
- Create: `flutter_app/lib/screens/tab_overview.dart`
- Test: `flutter_app/test/tab_overview_test.dart`

**Interfaces:**
- Consumes: `TabsController`, `TabKind` (Task 2).
- Produces: `class TabOverview extends StatelessWidget` with
  `const TabOverview({super.key, required TabsController tabs, required VoidCallback onClose})`.
  - It listens to `tabs` (via `ListenableBuilder`).
  - Layout: header "Tabs" + ✕ (`onClose`); then a 2-column grid of cards (icon + label + ×
    button), the active card bordered blue; then a "New tab" card when `tabs.available` is
    non-empty; then a "Close all" text button.
  - Tapping a card: `tabs.select(kind)` then `onClose()`.
  - × on a card: `tabs.close(kind)`. The overview stays open.
  - "New tab": a bottom sheet listing `tabs.available`. Picking one calls `tabs.open(kind)`, pops
    the sheet, then calls `onClose()`.
  - "Close all": `tabs.closeAll()`, then `onClose()`.
  - Keys for tests: `ValueKey('tab-card-${kind.name}')`, `ValueKey('tab-close-${kind.name}')`,
    `ValueKey('tab-new')`, `ValueKey('tab-close-all')`.

- [ ] **Step 1: Write the failing widget tests** (mock prefs, real `TabsController`, a counter
  for `onClose`)

```dart
testWidgets('shows a card per open tab and highlights none but the active', ...)
testWidgets('tapping a card selects it and closes the overview', ...)
  // open(airMouse), select(touchpad); tap tab-card-airMouse → active airMouse, closed == 1
testWidgets('× closes that tab and keeps the overview open', ...)
  // open(airMouse); tap tab-close-airMouse → tabs == [touchpad], closed == 0
testWidgets('New tab lists only kinds not yet open and opens the pick', ...)
  // tap tab-new → sheet shows 'Air mouse' and no 'Touchpad' entry; tap it →
  // tabs == [touchpad, airMouse], active airMouse, closed == 1
testWidgets('New tab is hidden once every kind is open', ...)
  // open(airMouse) → find.byKey(ValueKey('tab-new')) findsNothing
testWidgets('Close all leaves a single touchpad and closes the overview', ...)
```

- [ ] **Step 2: Run and verify they fail**

Run: `cd flutter_app && flutter test test/tab_overview_test.dart`
Expected: FAIL. `tab_overview.dart` doesn't exist.

- [ ] **Step 3: Implement `lib/screens/tab_overview.dart`** to the interface above. Black
  background, `AppTheme.card` cards, rounded 16, matching the existing screens.

- [ ] **Step 4: Run and verify they pass**

Run: `cd flutter_app && flutter test test/tab_overview_test.dart`
Expected: all PASS.

- [ ] **Step 5: Commit**

```bash
git add flutter_app/lib/screens/tab_overview.dart flutter_app/test/tab_overview_test.dart
git commit -m "feat(app): tab overview with new tab and close all"
```

---

### Task 6: `HomeShell`, wire-up, delete old screens, docs

**Files:**
- Create: `flutter_app/lib/screens/home_shell.dart`
- Create: `flutter_app/lib/widgets/sensitivity_sheet.dart`
- Modify: `flutter_app/lib/screens/connect_screen.dart:~129` (post-connect route)
- Delete: `flutter_app/lib/screens/touchpad_screen.dart`, `flutter_app/lib/screens/gyro_screen.dart`
- Modify (uncommitted, see Step 6): `CLAUDE.md` "Client structure" + "Config and settings"
  sensitivity line, `ARCHITECTURE.md` client diagrams

**Interfaces:**
- Consumes:
  - `TabsController`/`TabKind` (Task 2)
  - `TouchpadSurface` (Task 3)
  - `AirMouseBody` (Task 4)
  - `TabOverview` (Task 5)
  - `KeyboardPanel` (unchanged)
  - `WebSocketService` (`sendJson`, `isConnected`, `connectionState`, `status`, `disconnect`)
- Produces:
  - `const HomeShell({super.key, required WebSocketService wsService, required String serverIp, required TabsController tabs})`
  - `Future<void> showSensitivitySheet(BuildContext context, {required TabKind kind, required double value, required ValueChanged<double> onChanged})`.
    It is today's `_SensitivitySheet` generalised: the title is `'${kind.label} sensitivity'`,
    and the slider takes min/max/divisions from `kind`.

- [ ] **Step 1: Implement `widgets/sensitivity_sheet.dart`** as specified.

- [ ] **Step 2: Implement `screens/home_shell.dart`.** State: `_showKeyboard`, `_overviewOpen`,
  `_connected`, the two subscriptions.

  **`initState`:**
  - Connection listeners and the `ConnStatus.unauthorized` → `_disconnect(message: …)` redirect,
    copied from `touchpad_screen.dart`.
  - `tabs.addListener(_onTabs)` (setState).
  - `SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky)`
  - `WakelockPlus.enable()`

  **`dispose`:** undo all of the above.

  **`build`:**
  - `PopScope(canPop: !_overviewOpen, onPopInvokedWithResult: (didPop, _) { if (!didPop) close overview })`.
  - If `_overviewOpen`: return `TabOverview(tabs: tabs, onClose: …)` and **no body**.
  - Otherwise, a `Scaffold`/`SafeArea` with `OrientationBuilder` → `Stack`:
    - Portrait: `Column[statusBar, Expanded(body), bottomBar(height 64)]`.
    - Landscape: `Column[statusBar, Expanded(Row[Expanded(body), sideBar(width 56)])]`.
    - Then the keyboard tap-catcher + `KeyboardPanel` exactly as `touchpad_screen.dart` has them.
  - Body:
    `switch (tabs.active) { TabKind.touchpad => TouchpadSurface(key: const ValueKey(TabKind.touchpad), send: widget.wsService.sendJson, sensitivity: tabs.sensitivity(TabKind.touchpad)), TabKind.airMouse => AirMouseBody(key: const ValueKey(TabKind.airMouse), ...) }`.
  - Status bar: today's `_StatusBar` (dot, `serverIp` or `Reconnecting…`, ⚙). ⚙ calls
    `showSensitivitySheet` for `tabs.active`, with `onChanged: (v) => tabs.setSensitivity(active, v)`.
  - Bar buttons, built with today's `_ToolbarBtn` (moved here):
    - `Icons.keyboard` 'Keyboard' (toggles, `active` when shown)
    - `Icons.grid_view` 'Tabs' (sets `_overviewOpen = true` and `_showKeyboard = false`)
    - `Icons.link_off` 'Disconnect' (red)
  - `_disconnect({String? message})`: copied from `touchpad_screen.dart`. It calls
    `wsService.disconnect()`, sets `SystemUiMode.edgeToEdge`, then
    `pushAndRemoveUntil(ConnectScreen(initialError: message))`.

- [ ] **Step 3: Wire `connect_screen.dart`.** Before the `pushReplacement`, add
  `final tabs = TabsController(await SharedPreferences.getInstance());`. Push
  `HomeShell(wsService: _wsService, serverIp: ip, tabs: tabs)` in place of `TouchpadScreen`. Keep
  the existing `mounted` check after the await.

- [ ] **Step 4: Delete `touchpad_screen.dart` and `gyro_screen.dart`.** Then:

Run: `cd flutter_app && flutter analyze`
Expected: `No issues found!` No remaining imports of either file.

- [ ] **Step 5: Run the full client suite**

Run: `cd flutter_app && flutter test`
Expected: everything passes except the known `widget_test.dart` `'!timersPending'` failure (see
CLAUDE.md "Tests").

- [ ] **Step 6: Update docs, but don't commit them.** Rewrite CLAUDE.md "Client structure"'s
  first paragraph:
  - `ConnectScreen` → `HomeShell`, which owns the chrome, the keyboard, the disconnect/unauthorized
    handling and a `TabsController`.
  - It builds only the active tab body (`TouchpadSurface` | `AirMouseBody`), or `TabOverview` in
    its place.
  - A surface's `dispose` sends any held drag/zoom end synchronously from
    `recognizer.cancel()`'s return value.

  Also:
  - Rename `TouchpadScreen` → `TouchpadSurface` in the next paragraph and in the sensitivity line
    under "Config and settings" (it is now persisted per kind in `TabsController`).
  - Update `ARCHITECTURE.md`'s two client diagrams the same way.

  `CLAUDE.md` and `ARCHITECTURE.md` already carry the user's own uncommitted edits, so leave both
  **unstaged** and tell the user they need committing alongside those edits.

- [ ] **Step 7: Commit code only**

```bash
git add flutter_app/lib/screens/home_shell.dart flutter_app/lib/widgets/sensitivity_sheet.dart flutter_app/lib/screens/connect_screen.dart
git rm flutter_app/lib/screens/touchpad_screen.dart flutter_app/lib/screens/gyro_screen.dart
git commit -m "feat(app): HomeShell with tab overview replaces touchpad and gyro screens"
```

- [ ] **Step 8: Manual check on a phone** (`cd flutter_app && flutter run`, server running).
  Report each result plainly.
  1. Touchpad: tap, long-press drag and three-finger swipe work as before.
  2. ▦ → New tab → Air mouse: tilting moves the cursor. Opening ▦ stops tilt movement; going back
     to Touchpad keeps it stopped.
  3. Hold a drag on Touchpad, tap ▦ with another finger: the PC's left button is released.
  4. Close all → one Touchpad tab. Closing the only tab by × does the same.
  5. Kill and reopen the app, then reconnect: same tabs, same active tab, same sensitivities.
  6. Back button with the overview open closes the overview; the app stays open.
  7. ⚙ on each tab shows that tab's range and changes only that tab.
  8. Landscape: the bar is a right-hand column with the same three buttons.
