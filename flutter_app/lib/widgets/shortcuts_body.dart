import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/shortcuts_store.dart';
import '../theme.dart';
import 'custom_shortcut_sheet.dart';

/// The Shortcuts tab: preset tiles, the user's own tiles, and "+ Custom".
///
/// Tiles fire on **tap** (finger lifted), not on touch down like the other
/// button tabs: custom tiles also take a long-press to delete, and a tile
/// that fired on touch would send its shortcut at the start of every
/// long-press.
class ShortcutsBody extends StatelessWidget {
  const ShortcutsBody({super.key, required this.send, required this.store});

  final void Function(Map<String, dynamic> packet) send;
  final ShortcutsStore store;

  void _fire(Shortcut s) {
    HapticFeedback.selectionClick();
    send({'type': 'hotkey', 'keys': s.keys});
  }

  Future<void> _addCustom(BuildContext context) async {
    final s = await showCustomShortcutSheet(context);
    if (s != null) store.add(s);
  }

  Future<void> _confirmDelete(BuildContext context, int index) async {
    final s = store.custom[index];
    final delete = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete "${s.label}"?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (delete ?? false) store.remove(index);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final custom = store.custom;
        return Container(
          color: AppTheme.surface,
          child: GridView.extent(
            padding: const EdgeInsets.all(8),
            maxCrossAxisExtent: 120,
            mainAxisSpacing: 6,
            crossAxisSpacing: 6,
            childAspectRatio: 1.6,
            children: [
              for (final s in presetShortcuts)
                _Tile(label: s.label, onTap: () => _fire(s)),
              for (var i = 0; i < custom.length; i++)
                _Tile(
                  label: custom[i].label,
                  highlight: true,
                  onTap: () => _fire(custom[i]),
                  onLongPress: () => _confirmDelete(context, i),
                ),
              _Tile(
                key: const Key('shortcuts.add'),
                label: '+ Custom',
                onTap: () => _addCustom(context),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _Tile extends StatelessWidget {
  const _Tile({
    super.key,
    required this.label,
    required this.onTap,
    this.onLongPress,
    this.highlight = false,
  });

  final String label;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppTheme.card,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side:
            BorderSide(color: highlight ? Colors.blueAccent : AppTheme.divider),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(label,
                  style: const TextStyle(color: Colors.white, fontSize: 14)),
            ),
          ),
        ),
      ),
    );
  }
}
