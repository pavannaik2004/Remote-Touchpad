import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:remote_touchpad/models/clipboard_sync.dart';

ClipItem _pc(String t) => ClipItem(t, ClipSource.pc);
ClipItem _phone(String t) => ClipItem(t, ClipSource.phone);

void main() {
  group('ClipboardHistory', () {
    test('newest first, empty text ignored', () {
      final h = ClipboardHistory()
        ..add(_pc('a'))
        ..add(_pc('b'))
        ..add(_pc(''));
      expect(h.items.map((i) => i.text), ['b', 'a']);
    });

    test('a repeat moves to the top with its new source', () {
      final h = ClipboardHistory()
        ..add(_pc('a'))
        ..add(_pc('b'))
        ..add(_phone('a'));
      expect(h.items.map((i) => i.text), ['a', 'b']);
      expect(h.items.first.source, ClipSource.phone);
    });

    test('keeps at most 20', () {
      final h = ClipboardHistory();
      for (var i = 0; i < 25; i++) {
        h.add(_pc('item $i'));
      }
      expect(h.items, hasLength(ClipboardHistory.max));
      expect(ClipboardHistory.max, 20);
      expect(h.items.first.text, 'item 24');
      expect(h.items.last.text, 'item 5');
    });

    test('add and clear notify; clear empties', () {
      final h = ClipboardHistory();
      var calls = 0;
      h.addListener(() => calls++);
      h.add(_pc('a'));
      h.add(_pc(''));
      h.clear();
      expect(calls, 2);
      expect(h.items, isEmpty);
    });

    test('items cannot be changed from outside', () {
      final h = ClipboardHistory()..add(_pc('a'));
      expect(() => h.items.add(_pc('b')), throwsUnsupportedError);
    });
  });

  group('fitClipboardFrame', () {
    test('short text is not cut', () {
      expect(fitClipboardFrame('hi'), (text: 'hi', truncated: false));
    });

    test('the frame limit matches the server', () {
      expect(clipboardMaxFrame, 65536);
    });

    for (final ch in ['x', 'é', '😀']) {
      test('"$ch" × 70 000 fits and is cut on a code point', () {
        int size(String t) =>
            utf8.encode(jsonEncode({'type': 'clipboard_set', 'text': t})).length;
        final r = fitClipboardFrame(ch * 70000);
        expect(r.truncated, isTrue);
        expect(size(r.text), lessThanOrEqualTo(clipboardMaxFrame));
        expect(size(r.text + ch), greaterThan(clipboardMaxFrame));
        expect(r.text.runes.toSet(), {ch.runes.single});
      });
    }
  });
}
