import 'package:flutter/material.dart';

import '../models/tab_model.dart';
import '../theme.dart';

/// Bottom sheet with a Slow–Fast slider for [kind]'s sensitivity, using that
/// kind's range. [onChanged] fires on every slider move.
Future<void> showSensitivitySheet(
  BuildContext context, {
  required TabKind kind,
  required double value,
  required ValueChanged<double> onChanged,
}) {
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: AppTheme.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
    ),
    builder: (_) =>
        _SensitivitySheet(kind: kind, value: value, onChanged: onChanged),
  );
}

class _SensitivitySheet extends StatefulWidget {
  const _SensitivitySheet({
    required this.kind,
    required this.value,
    required this.onChanged,
  });

  final TabKind kind;
  final double value;
  final ValueChanged<double> onChanged;

  @override
  State<_SensitivitySheet> createState() => _SensitivitySheetState();
}

class _SensitivitySheetState extends State<_SensitivitySheet> {
  late double _val;

  @override
  void initState() {
    super.initState();
    _val = widget.value;
  }

  @override
  Widget build(BuildContext context) {
    final kind = widget.kind;
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 24, 24, 32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${kind.label} sensitivity',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 16,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              const Text(
                'Slow',
                style: TextStyle(color: Colors.white38, fontSize: 12),
              ),
              Expanded(
                child: Slider(
                  value: _val,
                  min: kind.minSensitivity,
                  max: kind.maxSensitivity,
                  divisions: kind.sensitivityDivisions,
                  activeColor: Colors.blue,
                  inactiveColor: AppTheme.divider,
                  onChanged: (v) {
                    setState(() => _val = v);
                    widget.onChanged(v);
                  },
                ),
              ),
              const Text(
                'Fast',
                style: TextStyle(color: Colors.white38, fontSize: 12),
              ),
            ],
          ),
          Center(
            child: Text(
              '${_val.toStringAsFixed(1)}×',
              style: const TextStyle(color: Colors.white54, fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }
}
