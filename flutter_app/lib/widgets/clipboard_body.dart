import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/clipboard_sync.dart';
import '../models/tab_model.dart';
import '../theme.dart';

Future<String?> _readSystemClipboard() async =>
    (await Clipboard.getData(Clipboard.kTextPlain))?.text;

Future<void> _writeSystemClipboard(String text) =>
    Clipboard.setData(ClipboardData(text: text));

/// The Clipboard tab: send the phone clipboard to the PC, fetch the PC's,
/// and (with auto-receive on) get every PC copy as it happens.
///
/// Phone → PC is button-driven: Android 10+ only lets an app read the
/// clipboard while it is in the foreground with focus.
///
/// Owns the PC-side watch, the same way `PresentationBody` owns the laser:
///  * mount → `clipboard_watch on` (if auto-receive is on);
///  * reconnect (`connected` false → true) → `on` again, because the server
///    ends a watch when its socket closes;
///  * dispose → `off`. That covers tab switch, the ▦ overview and the app
///    being hidden, all of which drop the body.
///
/// [history] belongs to the shell, so it outlives this body.
class ClipboardBody extends StatefulWidget {
  const ClipboardBody({
    super.key,
    required this.send,
    required this.connected,
    required this.messages,
    required this.tabs,
    required this.history,
    this.readClipboard = _readSystemClipboard,
    this.writeClipboard = _writeSystemClipboard,
  });

  final void Function(Map<String, dynamic> packet) send;
  final bool connected;

  /// PC → phone frames (`WebSocketService.messages`).
  final Stream<Map<String, dynamic>> messages;
  final TabsController tabs;
  final ClipboardHistory history;
  final Future<String?> Function() readClipboard;
  final Future<void> Function(String text) writeClipboard;

  @override
  State<ClipboardBody> createState() => _ClipboardBodyState();
}

class _ClipboardBodyState extends State<ClipboardBody> {
  late bool _auto;
  StreamSubscription<Map<String, dynamic>>? _sub;

  @override
  void initState() {
    super.initState();
    _auto = widget.tabs.clipboardAutoReceive;
    _sub = widget.messages.listen(_onMessage);
    if (_auto) _sendWatch(true);
  }

  @override
  void didUpdateWidget(ClipboardBody old) {
    super.didUpdateWidget(old);
    if (!old.connected && widget.connected && _auto) _sendWatch(true);
  }

  @override
  void dispose() {
    _sub?.cancel();
    _sendWatch(false);
    super.dispose();
  }

  void _sendWatch(bool on) =>
      widget.send({'type': 'clipboard_watch', 'on': on});

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(text), duration: const Duration(seconds: 2)),
      );
  }

  Future<void> _onMessage(Map<String, dynamic> msg) async {
    if (msg['type'] != 'clipboard') return;
    final text = msg['text'];
    if (text is! String) return;
    if (text.isEmpty) {
      _snack('PC clipboard has no text');
      return;
    }
    final truncated = msg['truncated'] == true;
    widget.history.add(ClipItem(text, ClipSource.pc, truncated: truncated));
    await widget.writeClipboard(text);
    HapticFeedback.lightImpact();
    _snack(truncated ? 'Copied from PC (cut to 64 KB)' : 'Copied from PC');
  }

  /// Sends [text] to the PC, cut to fit one frame; returns whether it was cut.
  bool _sendText(String text, ClipSource source) {
    final fitted = fitClipboardFrame(text);
    widget.send({'type': 'clipboard_set', 'text': fitted.text});
    widget.history
        .add(ClipItem(fitted.text, source, truncated: fitted.truncated));
    return fitted.truncated;
  }

  Future<void> _sendPhoneClipboard() async {
    HapticFeedback.selectionClick();
    final text = await widget.readClipboard();
    if (!mounted) return;
    if (text == null || text.isEmpty) {
      _snack('Phone clipboard is empty');
      return;
    }
    final cut = _sendText(text, ClipSource.phone);
    _snack(cut ? 'Sent to PC (cut to 64 KB)' : 'Sent to PC');
  }

  void _getPcClipboard() {
    HapticFeedback.selectionClick();
    widget.send({'type': 'clipboard_get'});
  }

  void _resend(ClipItem item) {
    HapticFeedback.selectionClick();
    _sendText(item.text, item.source);
    _snack('Sent to PC');
  }

  Future<void> _copyToPhone(ClipItem item) async {
    await widget.writeClipboard(item.text);
    _snack('Copied to phone');
  }

  void _toggleAuto(bool on) {
    HapticFeedback.selectionClick();
    setState(() => _auto = on);
    widget.tabs.setClipboardAutoReceive(on);
    _sendWatch(on);
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      color: AppTheme.surface,
      padding: const EdgeInsets.all(8),
      child: OrientationBuilder(
        builder: (context, orientation) {
          if (orientation == Orientation.landscape) {
            return Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: 280,
                  child: Column(
                    children: [
                      Expanded(child: _sendButton()),
                      const SizedBox(height: 8),
                      Expanded(child: _getButton()),
                      _autoSwitch(),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(child: _historyPanel()),
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                height: 96,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: _sendButton()),
                    const SizedBox(width: 8),
                    Expanded(child: _getButton()),
                  ],
                ),
              ),
              _autoSwitch(),
              Expanded(child: _historyPanel()),
            ],
          );
        },
      ),
    );
  }

  Widget _bigButton(Key key, IconData icon, String label, VoidCallback onTap) =>
      FilledButton(
        key: key,
        onPressed: widget.connected ? onTap : null,
        style: FilledButton.styleFrom(
          backgroundColor: AppTheme.card,
          foregroundColor: Colors.white,
          disabledBackgroundColor: AppTheme.card,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 32),
            const SizedBox(height: 4),
            Text(label, textAlign: TextAlign.center),
          ],
        ),
      );

  Widget _sendButton() => _bigButton(const Key('clipboard.send'),
      Icons.upload, 'Send to PC', _sendPhoneClipboard);

  Widget _getButton() => _bigButton(const Key('clipboard.get'),
      Icons.download, 'Get from PC', _getPcClipboard);

  Widget _autoSwitch() => SwitchListTile(
        key: const Key('clipboard.auto'),
        contentPadding: const EdgeInsets.symmetric(horizontal: 8),
        title: const Text('Auto-receive from PC',
            style: TextStyle(color: Colors.white)),
        value: _auto,
        onChanged: _toggleAuto,
      );

  Widget _historyPanel() => ListenableBuilder(
        listenable: widget.history,
        builder: (context, _) {
          final items = widget.history.items;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 8),
                    child: Text('History',
                        style: TextStyle(
                            color: Colors.white70,
                            fontWeight: FontWeight.w600)),
                  ),
                  const Spacer(),
                  TextButton(
                    key: const Key('clipboard.clear'),
                    onPressed: items.isEmpty ? null : widget.history.clear,
                    child: const Text('Clear'),
                  ),
                ],
              ),
              Expanded(
                child: items.isEmpty
                    ? const Center(
                        child: Text('Nothing yet',
                            style: TextStyle(color: Colors.white38)),
                      )
                    : ListView.builder(
                        itemCount: items.length,
                        itemBuilder: (context, i) => _itemTile(i, items[i]),
                      ),
              ),
            ],
          );
        },
      );

  Widget _itemTile(int i, ClipItem item) => Card(
        color: AppTheme.card,
        child: ListTile(
          key: Key('clipboard.item.$i'),
          onTap: () => _copyToPhone(item),
          leading: Icon(
            item.source == ClipSource.pc ? Icons.computer : Icons.smartphone,
            color: Colors.white54,
          ),
          title: Text(item.text,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white)),
          subtitle: item.truncated
              ? const Text('Cut to 64 KB',
                  style: TextStyle(color: Colors.white38, fontSize: 12))
              : null,
          trailing: IconButton(
            key: Key('clipboard.resend.$i'),
            tooltip: 'Send to PC',
            icon: const Icon(Icons.upload),
            color: Colors.white70,
            onPressed: widget.connected ? () => _resend(item) : null,
          ),
        ),
      );
}
