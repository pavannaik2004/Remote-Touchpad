import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/file_sender.dart';
import '../theme.dart';

/// The Send-file tab: a "Choose files" button and the transfer list.
///
/// Holds no transfer state. The [sender] and the picker call ([onPick])
/// belong to the shell, because opening the system picker hides the app,
/// which disposes this body before the picked files come back.
class SendFileBody extends StatelessWidget {
  const SendFileBody({
    super.key,
    required this.sender,
    required this.connected,
    required this.onPick,
  });

  final FileSender sender;
  final bool connected;
  final Future<void> Function() onPick;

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
                SizedBox(width: 280, child: _pickButton()),
                const SizedBox(width: 8),
                Expanded(child: _list()),
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(height: 96, child: _pickButton()),
              const SizedBox(height: 8),
              Expanded(child: _list()),
            ],
          );
        },
      ),
    );
  }

  Widget _pickButton() => FilledButton(
        key: const Key('sendfile.pick'),
        onPressed: connected
            ? () {
                HapticFeedback.selectionClick();
                onPick();
              }
            : null,
        style: FilledButton.styleFrom(
          backgroundColor: AppTheme.card,
          foregroundColor: Colors.white,
          disabledBackgroundColor: AppTheme.card,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
        child: const Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.upload_file, size: 32),
            SizedBox(height: 4),
            Text('Choose files', textAlign: TextAlign.center),
          ],
        ),
      );

  Widget _list() => ListenableBuilder(
        listenable: sender,
        builder: (context, _) {
          final items = sender.transfers;
          final anyFinished = items.any((t) => t.isFinished);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 8),
                    child: Text('Files',
                        style: TextStyle(
                            color: Colors.white70,
                            fontWeight: FontWeight.w600)),
                  ),
                  const Spacer(),
                  TextButton(
                    key: const Key('sendfile.clear'),
                    onPressed: anyFinished ? sender.clearFinished : null,
                    child: const Text('Clear finished'),
                  ),
                ],
              ),
              Expanded(
                child: items.isEmpty
                    ? const Center(
                        child: Padding(
                          padding: EdgeInsets.all(16),
                          child: Text(
                            'Files you send go to '
                            r'Downloads\RemoteTouchpad on the PC',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: Colors.white38),
                          ),
                        ),
                      )
                    : ListView.builder(
                        itemCount: items.length,
                        itemBuilder: (context, i) => _tile(items[i]),
                      ),
              ),
            ],
          );
        },
      );

  Widget _tile(FileTransfer t) {
    final active = t.state == TransferState.sending ||
        t.state == TransferState.finishing;
    return Card(
      key: Key('sendfile.item.${t.id}'),
      color: AppTheme.card,
      child: ListTile(
        leading: Icon(_icon(t.state), color: _iconColor(t.state)),
        title: Text(t.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white)),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (active)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: LinearProgressIndicator(
                  value: t.state == TransferState.finishing ? null : t.progress,
                ),
              ),
            Text(_status(t),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white54, fontSize: 12)),
          ],
        ),
        trailing: t.isFinished
            ? null
            : IconButton(
                key: Key('sendfile.cancel.${t.id}'),
                tooltip: 'Cancel',
                icon: const Icon(Icons.close),
                color: Colors.white70,
                onPressed: () => sender.cancel(t.id),
              ),
      ),
    );
  }

  static String _status(FileTransfer t) => switch (t.state) {
        TransferState.queued => 'Waiting',
        TransferState.sending =>
          '${formatBytes(t.ackedBytes)} of ${formatBytes(t.size)}',
        TransferState.finishing => 'Saving…',
        TransferState.saved => 'Saved on PC as ${t.savedName ?? t.name}',
        TransferState.failed => t.error ?? 'Failed',
        TransferState.cancelled => 'Cancelled',
      };

  static IconData _icon(TransferState s) => switch (s) {
        TransferState.saved => Icons.check_circle,
        TransferState.failed => Icons.error_outline,
        TransferState.cancelled => Icons.cancel_outlined,
        _ => Icons.insert_drive_file_outlined,
      };

  static Color _iconColor(TransferState s) => switch (s) {
        TransferState.saved => Colors.greenAccent,
        TransferState.failed => Colors.redAccent,
        _ => Colors.white54,
      };
}
