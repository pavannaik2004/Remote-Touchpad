import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../theme.dart';

/// Slide-up keyboard panel overlay.
///
/// Place this at the bottom of a Stack. Show/hide by toggling [visible].
class KeyboardPanel extends StatefulWidget {
  const KeyboardPanel({
    super.key,
    required this.visible,
    required this.onClose,
    required this.onSendKey,
    required this.onEnter,
    required this.onBackspace,
  });

  final bool visible;
  final VoidCallback onClose;
  final void Function(String text) onSendKey;
  final VoidCallback onEnter;
  final VoidCallback onBackspace;

  @override
  State<KeyboardPanel> createState() => _KeyboardPanelState();
}

class _KeyboardPanelState extends State<KeyboardPanel> {
  final _controller = TextEditingController();
  final _focusNode = FocusNode();
  String _lastText = '';

  @override
  void didUpdateWidget(KeyboardPanel old) {
    super.didUpdateWidget(old);
    if (widget.visible && !old.visible) {
      // Panel just opened: focus the field
      Future.delayed(const Duration(milliseconds: 50), () {
        if (mounted) _focusNode.requestFocus();
      });
    } else if (!widget.visible && old.visible) {
      _focusNode.unfocus();
      _controller.clear();
      _lastText = '';
    }
  }

  void _onChanged(String value) {
    if (value.length > _lastText.length) {
      // Characters added
      final added = value.substring(_lastText.length);
      widget.onSendKey(added);
    } else if (value.length < _lastText.length) {
      // Backspace detected via text change
      widget.onBackspace();
    }
    _lastText = value;
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;

    return AnimatedPositioned(
      duration: const Duration(milliseconds: 250),
      curve: Curves.easeOut,
      left: 0,
      right: 0,
      bottom: widget.visible ? 0 : -280,
      child: Container(
        padding: EdgeInsets.only(
          left: 16,
          right: 16,
          top: 16,
          bottom: bottomInset + 16,
        ),
        decoration: const BoxDecoration(
          color: AppTheme.surface,
          borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Handle bar
            Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: Colors.white24,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(height: 14),

            // Text input
            TextField(
              controller: _controller,
              focusNode: _focusNode,
              onChanged: _onChanged,
              style: const TextStyle(color: Colors.white, fontSize: 16),
              cursorColor: Colors.blue,
              decoration: const InputDecoration(
                hintText: 'Type to send to PC…',
              ),
            ),
            const SizedBox(height: 12),

            // Action buttons row
            Row(
              children: [
                _PanelButton(
                  icon: Icons.backspace_outlined,
                  label: 'Backspace',
                  onTap: () {
                    HapticFeedback.lightImpact();
                    widget.onBackspace();
                  },
                ),
                const SizedBox(width: 8),
                _PanelButton(
                  icon: Icons.keyboard_return,
                  label: 'Enter',
                  onTap: () {
                    HapticFeedback.lightImpact();
                    widget.onEnter();
                  },
                ),
                const Spacer(),
                _PanelButton(
                  icon: Icons.close,
                  label: 'Close',
                  onTap: () {
                    HapticFeedback.lightImpact();
                    widget.onClose();
                  },
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }
}

class _PanelButton extends StatelessWidget {
  const _PanelButton({
    required this.icon,
    required this.label,
    required this.onTap,
  });
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: BoxDecoration(
          color: AppTheme.card,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          children: [
            Icon(icon, size: 18, color: Colors.white70),
            const SizedBox(width: 6),
            Text(
              label,
              style: const TextStyle(color: Colors.white70, fontSize: 13),
            ),
          ],
        ),
      ),
    );
  }
}
