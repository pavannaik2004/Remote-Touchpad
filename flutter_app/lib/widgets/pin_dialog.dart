import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme.dart';

/// Asks for the 6-digit PIN shown on the PC. Returns the digits, or null if
/// the user cancels.
Future<String?> showPinDialog(
  BuildContext context, {
  String? error,
  String? serverName,
}) {
  return showDialog<String>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _PinDialog(error: error, serverName: serverName),
  );
}

class _PinDialog extends StatefulWidget {
  const _PinDialog({this.error, this.serverName});
  final String? error;
  final String? serverName;

  @override
  State<_PinDialog> createState() => _PinDialogState();
}

class _PinDialogState extends State<_PinDialog> {
  final _controller = TextEditingController();

  bool get _complete => _controller.text.length == 6;

  void _submit() {
    if (_complete) Navigator.of(context).pop(_controller.text);
  }

  @override
  Widget build(BuildContext context) {
    final target = widget.serverName ?? 'your PC';
    return AlertDialog(
      backgroundColor: AppTheme.surface,
      title: const Text('Pair with this PC'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Enter the 6-digit PIN shown in the Remote Touchpad window on '
            '$target. You only need to do this once.',
            style: const TextStyle(color: Colors.white70, fontSize: 13),
          ),
          const SizedBox(height: 20),
          TextField(
            controller: _controller,
            autofocus: true,
            keyboardType: TextInputType.number,
            maxLength: 6,
            textAlign: TextAlign.center,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            style: const TextStyle(
              color: Colors.white,
              fontSize: 30,
              letterSpacing: 12,
              fontWeight: FontWeight.w300,
            ),
            decoration: const InputDecoration(
              counterText: '',
              hintText: '••••••',
              hintStyle: TextStyle(color: Colors.white24, letterSpacing: 12),
            ),
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) => _submit(),
          ),
          if (widget.error != null) ...[
            const SizedBox(height: 12),
            Text(
              widget.error!,
              style: const TextStyle(color: Colors.redAccent, fontSize: 13),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _complete ? _submit : null,
          child: const Text('Connect'),
        ),
      ],
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }
}
