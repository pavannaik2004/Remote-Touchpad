import 'dart:convert';

import 'package:flutter/foundation.dart';

/// The largest frame either side sends: the PC's WebSocket `max_size`. A
/// bigger frame makes the server close the socket (1009).
const clipboardMaxFrame = 65536;

/// Where a history item came from.
enum ClipSource { phone, pc }

/// One clipboard text the Clipboard tab sent or received.
@immutable
class ClipItem {
  const ClipItem(this.text, this.source, {this.truncated = false});

  final String text;
  final ClipSource source;

  /// True when the text was cut to fit [clipboardMaxFrame].
  final bool truncated;
}

/// The Clipboard tab's recent items, newest first, at most [max].
///
/// Lives in memory only, for the life of one connection (`HomeShell` owns
/// it, so it survives tab switches): clipboards carry passwords and one-time
/// codes, which have no business in shared_preferences.
class ClipboardHistory extends ChangeNotifier {
  static const max = 20;

  final List<ClipItem> _items = [];

  List<ClipItem> get items => List.unmodifiable(_items);

  /// Adds [item] at the top. Empty text is ignored; text already listed
  /// moves to the top, taking the new item's source.
  void add(ClipItem item) {
    if (item.text.isEmpty) return;
    _items
      ..removeWhere((i) => i.text == item.text)
      ..insert(0, item);
    if (_items.length > max) _items.removeRange(max, _items.length);
    notifyListeners();
  }

  void clear() {
    _items.clear();
    notifyListeners();
  }
}

int _frameSize(String text) =>
    utf8.encode(jsonEncode({'type': 'clipboard_set', 'text': text})).length;

/// The longest prefix of [text] whose `clipboard_set` frame fits [maxFrame]
/// encoded bytes, and whether anything was cut. Cuts on a code point, never
/// inside a surrogate pair.
({String text, bool truncated}) fitClipboardFrame(String text,
    {int maxFrame = clipboardMaxFrame}) {
  if (_frameSize(text) <= maxFrame) return (text: text, truncated: false);
  // Every code point encodes to at least one byte, so no longer prefix fits.
  final runes = text.runes.take(maxFrame).toList();
  var lo = 0, hi = runes.length;
  while (lo < hi) {
    final mid = (lo + hi + 1) ~/ 2;
    if (_frameSize(String.fromCharCodes(runes, 0, mid)) <= maxFrame) {
      lo = mid;
    } else {
      hi = mid - 1;
    }
  }
  return (text: String.fromCharCodes(runes, 0, lo), truncated: true);
}
