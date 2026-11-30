import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../models/shortcuts_store.dart';
import '../models/tab_model.dart';
import '../services/file_picking.dart';
import '../services/file_sender.dart';
import '../services/websocket_service.dart';
import '../theme.dart';
import '../models/clipboard_sync.dart';
import '../widgets/air_mouse_body.dart';
import '../widgets/clipboard_body.dart';
import '../widgets/gamepad_body.dart';
import '../widgets/keyboard_panel.dart';
import '../widgets/media_body.dart';
import '../widgets/numpad_body.dart';
import '../widgets/presentation_body.dart';
import '../widgets/send_file_body.dart';
import '../widgets/sensitivity_sheet.dart';
import '../widgets/settings_body.dart';
import '../widgets/shortcuts_body.dart';
import '../widgets/touchpad_surface.dart';
import 'connect_screen.dart';
import 'tab_overview.dart';

/// The post-connect screen. Draws the chrome once — status bar, the
/// ⌨ ▦ ⏏ bar (a right-hand column in landscape) and the keyboard panel — and
/// hosts exactly one tab body: the active one.
///
/// Only the active body is built; switching tabs disposes the old one, which
/// stops its tick timer or gyro and releases any held drag/zoom. While the ▦
/// overview is open it is built *instead of* the body, for the same reason.
class HomeShell extends StatefulWidget {
  const HomeShell({
    super.key,
    required this.wsService,
    required this.serverIp,
    required this.tabs,
    required this.shortcuts,
    this.pickFiles = pickFilesToSend,
    this.clearPicked = clearPickedFiles,
  });

  final WebSocketService wsService;
  final String serverIp;
  final TabsController tabs;
  final ShortcutsStore shortcuts;

  /// Opens the system file picker; injectable for tests.
  final Future<List<OutgoingFile>?> Function() pickFiles;

  /// Deletes the picker's cached copies once nothing is left to send.
  final Future<void> Function() clearPicked;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  bool _showKeyboard = false;
  bool _overviewOpen = false;
  bool _connected = false;

  /// True while the app is not visible. Back on this root route, or Home,
  /// only backgrounds the app on Android — the shell stays mounted and the
  /// socket stays open — so the body is dropped while hidden: the gyro stops
  /// sending and a held drag/zoom is released, as when the overview opens.
  bool _hidden = false;
  late final AppLifecycleListener _lifecycle;
  StreamSubscription<bool>? _connSub;
  StreamSubscription<ConnStatus>? _statusSub;

  /// The Clipboard tab's history. Held here, not in the body, so it
  /// survives a tab switch (which disposes the body).
  final _clipHistory = ClipboardHistory();

  /// The Send-file queue. Held here so a transfer survives a tab switch and
  /// the picker, which hides the app and so disposes the body.
  late final FileSender _files;
  bool _filesWereIdle = true;
  bool _picked = false;

  TabsController get _tabs => widget.tabs;

  @override
  void initState() {
    super.initState();
    _connected = widget.wsService.isConnected;
    _files = FileSender(
      send: widget.wsService.sendJson,
      messages: widget.wsService.messages,
      connection: widget.wsService.connectionState,
      connected: widget.wsService.isConnected,
    )..addListener(_onFilesChanged);
    _connSub = widget.wsService.connectionState.listen((s) {
      if (mounted) setState(() => _connected = s);
    });
    // A reconnect the PC refuses (e.g. "Forget devices") stops retrying and
    // reports unauthorized — go back and ask for the PIN instead of showing
    // "Reconnecting…" forever.
    _statusSub = widget.wsService.status.listen((s) {
      if (s == ConnStatus.unauthorized && mounted) {
        _disconnect(
          message: 'This PC no longer trusts this phone — '
              'connect again and enter the PIN to pair.',
        );
      }
    });
    _tabs.addListener(_onTabsChanged);
    _lifecycle = AppLifecycleListener(
      onHide: () => setState(() => _hidden = true),
      onShow: () => setState(() => _hidden = false),
    );

    // Keep screen on while connected
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    WakelockPlus.enable();
  }

  void _onTabsChanged() {
    if (mounted) setState(() {});
  }

  void _send(Map<String, dynamic> packet) => widget.wsService.sendJson(packet);

  /// Runs in the shell, not the body: the picker hides the app, which
  /// disposes the body before the result comes back.
  Future<void> _pickFiles() async {
    final picked = await widget.pickFiles();
    if (!mounted || picked == null || picked.isEmpty) return;
    _picked = true;
    _files.enqueue(picked);
  }

  /// Deletes the picker's cache copies when the queue drains.
  void _onFilesChanged() {
    final idle = _files.idle;
    if (idle && !_filesWereIdle && _picked) {
      _picked = false;
      widget.clearPicked();
    }
    _filesWereIdle = idle;
  }

  void _openOverview() => setState(() {
        _overviewOpen = true;
        _showKeyboard = false;
      });

  void _closeOverview() => setState(() => _overviewOpen = false);

  void _toggleKeyboard() => setState(() => _showKeyboard = !_showKeyboard);

  void _showSensitivity() {
    final kind = _tabs.active;
    showSensitivitySheet(
      context,
      kind: kind,
      value: _tabs.sensitivity(kind),
      onChanged: (v) => _tabs.setSensitivity(kind, v),
    );
  }

  // ── Build ─────────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return PopScope(
      // Back closes the overview rather than leaving the app.
      canPop: !_overviewOpen,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _closeOverview();
      },
      child: _overviewOpen
          ? TabOverview(tabs: _tabs, onClose: _closeOverview)
          : _buildTab(context),
    );
  }

  Widget _buildTab(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: OrientationBuilder(
          builder: (context, orientation) {
            final isLandscape = orientation == Orientation.landscape;
            final bar = _ToolBar(
              vertical: isLandscape,
              showKeyboard: _showKeyboard,
              onKeyboardToggle: _toggleKeyboard,
              onTabs: _openOverview,
              onDisconnect: _disconnect,
            );
            return Stack(
              children: [
                Column(
                  children: [
                    _StatusBar(
                      connected: _connected,
                      serverIp: widget.serverIp,
                      showSettings: _tabs.active.movesCursor,
                      onSettings: _showSensitivity,
                    ),
                    Expanded(
                      child: isLandscape
                          ? Row(children: [Expanded(child: _body()), bar])
                          : _body(),
                    ),
                    if (!isLandscape) bar,
                  ],
                ),

                // ── Keyboard panel ────────────────────────────────────────────
                if (_showKeyboard)
                  Positioned.fill(
                    child: GestureDetector(
                      onTap: () => setState(() => _showKeyboard = false),
                      child: Container(color: Colors.transparent),
                    ),
                  ),
                KeyboardPanel(
                  visible: _showKeyboard,
                  onClose: () => setState(() => _showKeyboard = false),
                  onSendKey: (text) => _send({'type': 'key', 'text': text}),
                  onEnter: () => _send({'type': 'action', 'name': 'enter'}),
                  onBackspace: () =>
                      _send({'type': 'action', 'name': 'backspace'}),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  /// The active tab's body. The `ValueKey` makes a switch dispose the old
  /// body rather than reuse its state.
  Widget _body() {
    if (_hidden) return const SizedBox.expand();
    final kind = _tabs.active;
    final sensitivity = _tabs.sensitivity(kind);
    return switch (kind) {
      TabKind.touchpad => TouchpadSurface(
          key: const ValueKey(TabKind.touchpad),
          send: _send,
          sensitivity: sensitivity,
        ),
      TabKind.airMouse => AirMouseBody(
          key: const ValueKey(TabKind.airMouse),
          send: _send,
          sensitivity: sensitivity,
        ),
      TabKind.presentation => PresentationBody(
          key: const ValueKey(TabKind.presentation),
          send: _send,
          sensitivity: sensitivity,
          connected: _connected,
          tabs: _tabs,
        ),
      TabKind.media => MediaBody(
          key: const ValueKey(TabKind.media),
          send: _send,
        ),
      TabKind.shortcuts => ShortcutsBody(
          key: const ValueKey(TabKind.shortcuts),
          send: _send,
          store: widget.shortcuts,
        ),
      TabKind.numpad => NumpadBody(
          key: const ValueKey(TabKind.numpad),
          send: _send,
        ),
      TabKind.gamepad => GamepadBody(
          key: const ValueKey(TabKind.gamepad),
          send: _send,
          tabs: _tabs,
        ),
      TabKind.clipboard => ClipboardBody(
          key: const ValueKey(TabKind.clipboard),
          send: _send,
          connected: _connected,
          messages: widget.wsService.messages,
          tabs: _tabs,
          history: _clipHistory,
        ),
      TabKind.sendFile => SendFileBody(
          key: const ValueKey(TabKind.sendFile),
          sender: _files,
          connected: _connected,
          onPick: _pickFiles,
        ),
      TabKind.settings => SettingsBody(
          key: const ValueKey(TabKind.settings),
          tabs: _tabs,
        ),
    };
  }

  void _disconnect({String? message}) {
    widget.wsService.disconnect();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => ConnectScreen(initialError: message)),
      (_) => false,
    );
  }

  @override
  void dispose() {
    WakelockPlus.disable();
    _lifecycle.dispose();
    _tabs.removeListener(_onTabsChanged);
    _connSub?.cancel();
    _statusSub?.cancel();
    _clipHistory.dispose();
    _files
      ..removeListener(_onFilesChanged)
      ..dispose();
    super.dispose();
  }
}

// ── Status bar ────────────────────────────────────────────────────────────────

class _StatusBar extends StatelessWidget {
  const _StatusBar({
    required this.connected,
    required this.serverIp,
    required this.showSettings,
    required this.onSettings,
  });

  final bool connected;
  final String serverIp;
  final bool showSettings;
  final VoidCallback onSettings;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 48,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      color: AppTheme.toolbar,
      child: Row(
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              color: connected ? Colors.blue : Colors.redAccent,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 8),
          Text(
            connected ? serverIp : 'Reconnecting…',
            style: const TextStyle(color: Colors.white54, fontSize: 12),
          ),
          const Spacer(),
          if (showSettings)
            IconButton(
              icon: const Icon(Icons.tune, size: 20, color: Colors.white54),
              tooltip: 'Sensitivity',
              onPressed: onSettings,
            ),
        ],
      ),
    );
  }
}

// ── ⌨ ▦ ⏏ bar: bottom row in portrait, right-hand column in landscape ─────────

class _ToolBar extends StatelessWidget {
  const _ToolBar({
    required this.vertical,
    required this.showKeyboard,
    required this.onKeyboardToggle,
    required this.onTabs,
    required this.onDisconnect,
  });

  final bool vertical;
  final bool showKeyboard;
  final VoidCallback onKeyboardToggle;
  final VoidCallback onTabs;
  final VoidCallback onDisconnect;

  @override
  Widget build(BuildContext context) {
    final buttons = [
      _ToolbarBtn(
        icon: Icons.keyboard,
        tooltip: 'Keyboard',
        onTap: onKeyboardToggle,
        active: showKeyboard,
      ),
      _ToolbarBtn(icon: Icons.grid_view, tooltip: 'Tabs', onTap: onTabs),
      _ToolbarBtn(
        icon: Icons.link_off,
        tooltip: 'Disconnect',
        onTap: onDisconnect,
        color: Colors.redAccent,
      ),
    ];
    return Container(
      width: vertical ? 56 : null,
      height: vertical ? null : 64,
      padding: vertical
          ? const EdgeInsets.symmetric(vertical: 8)
          : const EdgeInsets.symmetric(horizontal: 8),
      color: AppTheme.toolbar,
      child: Flex(
        direction: vertical ? Axis.vertical : Axis.horizontal,
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: buttons,
      ),
    );
  }
}

class _ToolbarBtn extends StatelessWidget {
  const _ToolbarBtn({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.active = false,
    this.color,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool active;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final iconColor = active ? Colors.blue : (color ?? Colors.white70);

    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: SizedBox(
          width: 52,
          height: 52,
          child: Icon(icon, color: iconColor, size: 22),
        ),
      ),
    );
  }
}
