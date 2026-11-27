/// The connect code the PC shows as a QR on its Home page:
/// `rtp://<ip>:<port>?pin=<6 digits>&name=<url-encoded hostname>`
/// (built by `windows_server/gui/controller.py:qr_text`).
class RtpLink {
  const RtpLink({required this.host, required this.port, this.pin, this.name});

  final String host;
  final int port;

  /// The PC's current pairing PIN, or null when the code carries none.
  final String? pin;

  /// The PC's hostname, decoded, or null.
  final String? name;

  static final _pinPattern = RegExp(r'^[0-9]{6}$');

  /// Returns the link in [raw], or null when [raw] is not one of our codes.
  static RtpLink? parse(String raw) {
    final uri = Uri.tryParse(raw.trim());
    if (uri == null || uri.scheme != 'rtp' || !uri.hasPort) return null;
    final host = uri.host;
    // IPv6 literals would need brackets in ws:// URLs; the server only ever
    // advertises IPv4, so reject rather than build a broken address.
    if (host.isEmpty || host.contains(':')) return null;
    final port = uri.port;
    if (port < 1 || port > 65535) return null;

    final Map<String, String> query;
    try {
      query = uri.queryParameters;
    } on FormatException {
      return null; // a %-escape that is not valid UTF-8
    } on ArgumentError {
      return null;
    }
    final pin = query['pin'];
    if (pin != null && !_pinPattern.hasMatch(pin)) return null;
    return RtpLink(host: host, port: port, pin: pin, name: query['name']);
  }

  @override
  bool operator ==(Object other) =>
      other is RtpLink &&
      other.host == host &&
      other.port == port &&
      other.pin == pin &&
      other.name == name;

  @override
  int get hashCode => Object.hash(host, port, pin, name);

  @override
  String toString() =>
      'RtpLink($host:$port, pin: ${pin == null ? '-' : '******'}, name: $name)';
}
