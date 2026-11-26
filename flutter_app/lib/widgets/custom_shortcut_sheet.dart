import 'package:flutter/material.dart';

import '../models/key_names.dart';
import '../models/shortcuts_store.dart';
import '../theme.dart';

/// Records a custom shortcut: modifier chips, one key, an optional name.
/// Resolves to null when dismissed. Save stays disabled until a non-modifier
/// key is chosen.
Future<Shortcut?> showCustomShortcutSheet(BuildContext context) =>
    showModalBottomSheet<Shortcut>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppTheme.surface,
      builder: (_) => const _CustomShortcutSheet(),
    );

class _CustomShortcutSheet extends StatefulWidget {
  const _CustomShortcutSheet();

  @override
  State<_CustomShortcutSheet> createState() => _CustomShortcutSheetState();
}

class _CustomShortcutSheetState extends State<_CustomShortcutSheet> {
  final Set<String> _mods = {};
  String? _key;
  final _name = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  /// Modifiers in their fixed order (ctrl, shift, alt, win), then the key.
  List<String> get _keys => [
        for (final m in modifierKeys)
          if (_mods.contains(m)) m,
        ?_key,
      ];

  void _save() {
    final keys = _keys;
    final name = _name.text.trim();
    Navigator.of(context)
        .pop(Shortcut(name.isEmpty ? comboLabel(keys) : name, keys));
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        left: 16,
        right: 16,
        top: 16,
        bottom: 16 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              _keys.isEmpty ? 'New shortcut' : comboLabel(_keys),
              style: const TextStyle(color: Colors.white, fontSize: 18),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              children: [
                for (final m in modifierKeys)
                  FilterChip(
                    key: Key('custom.mod.$m'),
                    label: Text(keyLabel(m)),
                    selected: _mods.contains(m),
                    onSelected: (on) =>
                        setState(() => on ? _mods.add(m) : _mods.remove(m)),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final k in pickerKeys)
                  ChoiceChip(
                    key: Key('custom.key.$k'),
                    label: Text(keyLabel(k)),
                    selected: _key == k,
                    onSelected: (on) => setState(() => _key = on ? k : null),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              key: const Key('custom.name'),
              controller: _name,
              decoration: const InputDecoration(labelText: 'Name (optional)'),
            ),
            const SizedBox(height: 12),
            FilledButton(
              key: const Key('custom.save'),
              onPressed: _key == null ? null : _save,
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
  }
}
