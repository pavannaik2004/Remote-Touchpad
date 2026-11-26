import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme.dart';
import 'press_button.dart';

/// The Media tab: playback and volume buttons that send `action` packets.
///
/// Everything fires on touch down. The volume buttons repeat while held;
/// play/pause and the track buttons never do.
class MediaBody extends StatelessWidget {
  const MediaBody({super.key, required this.send});

  final void Function(Map<String, dynamic> packet) send;

  void _action(String name, {bool strong = false}) {
    strong ? HapticFeedback.mediumImpact() : HapticFeedback.selectionClick();
    send({'type': 'action', 'name': name});
  }

  Widget _button(
    String name,
    IconData icon, {
    double size = 36,
    bool strong = false,
    bool repeat = false,
  }) =>
      Expanded(
        child: PressButton(
          key: Key('media.$name'),
          onDown: () => _action(name, strong: strong),
          repeat: repeat,
          color: AppTheme.card,
          child: Icon(icon, size: size, color: Colors.white),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return Container(
      color: AppTheme.surface,
      padding: const EdgeInsets.all(12),
      child: Column(
        children: [
          Expanded(
            flex: 3,
            child: Row(
              children: [
                _button('media_prev', Icons.skip_previous, strong: true),
                Expanded(
                  flex: 2,
                  child: Column(
                    children: [
                      _button('media_play_pause', Icons.play_arrow,
                          size: 72, strong: true),
                    ],
                  ),
                ),
                _button('media_next', Icons.skip_next, strong: true),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: Row(children: [_button('media_stop', Icons.stop)]),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: Row(
              children: [
                _button('volume_down', Icons.volume_down, repeat: true),
                _button('mute', Icons.volume_off),
                _button('volume_up', Icons.volume_up, repeat: true),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
