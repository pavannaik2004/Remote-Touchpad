import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme.dart';
import 'press_button.dart';

/// Every key on the Numpad tab. Real numpad keys (`num0`…, `add`…), not plain
/// digits: they type the same in Excel, and apps like Blender tell them apart.
const numpadKeys = <String>[
  'divide', 'multiply', 'subtract', 'backspace', //
  'num7', 'num8', 'num9', 'add',
  'num4', 'num5', 'num6', 'enter',
  'num1', 'num2', 'num3',
  'num0', 'decimal', 'tab',
];

const _labels = {
  'divide': '÷',
  'multiply': '×',
  'subtract': '−',
  'backspace': '⌫',
  'add': '+',
  'enter': '↵',
  'decimal': '.',
  'tab': '⇥',
};

/// The Numpad tab: a standard numpad grid. Each key sends a one-key `hotkey`
/// on touch down; ⌫ repeats while held.
///
/// ```
/// ÷  ×  −  ⌫
/// 7  8  9  +
/// 4  5  6  ↵
/// 1  2  3  ↵
/// 0  0  .  ⇥
/// ```
class NumpadBody extends StatelessWidget {
  const NumpadBody({super.key, required this.send});

  final void Function(Map<String, dynamic> packet) send;

  Widget _key(String name, {int flex = 1}) => Expanded(
    flex: flex,
    child: PressButton(
      key: Key('numpad.$name'),
      onDown: () {
        HapticFeedback.selectionClick();
        send({
          'type': 'hotkey',
          'keys': [name],
        });
      },
      repeat: name == 'backspace',
      color: AppTheme.card,
      child: Text(
        _labels[name] ?? name.substring(3), // num7 → 7
        style: const TextStyle(color: Colors.white, fontSize: 32),
      ),
    ),
  );

  Widget _row(List<Widget> keys) => Expanded(
    child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: keys),
  );

  @override
  Widget build(BuildContext context) {
    return Container(
      color: AppTheme.surface,
      padding: const EdgeInsets.all(8),
      child: Column(
        children: [
          _row([
            _key('divide'),
            _key('multiply'),
            _key('subtract'),
            _key('backspace'),
          ]),
          _row([_key('num7'), _key('num8'), _key('num9'), _key('add')]),
          // Rows 3–4: the left three columns are two rows of digits; Enter
          // spans both rows on the right.
          Expanded(
            flex: 2,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  flex: 3,
                  child: Column(
                    children: [
                      _row([_key('num4'), _key('num5'), _key('num6')]),
                      _row([_key('num1'), _key('num2'), _key('num3')]),
                    ],
                  ),
                ),
                _key('enter'),
              ],
            ),
          ),
          _row([_key('num0', flex: 2), _key('decimal'), _key('tab')]),
        ],
      ),
    );
  }
}
