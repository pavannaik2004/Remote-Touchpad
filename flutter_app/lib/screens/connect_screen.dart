import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/shortcuts_store.dart';
import '../models/tab_model.dart';
import '../services/pairing_flow.dart';
import '../services/websocket_service.dart';
import '../services/udp_discovery_service.dart';
import '../theme.dart';
import '../widgets/pin_dialog.dart';
import 'home_shell.dart';
import 'qr_scan_screen.dart';

class ConnectScreen extends StatefulWidget {
  const ConnectScreen({super.key, this.initialError});

  /// Shown under the Connect button on arrival, e.g. after the PC revoked
  /// this phone.
  final String? initialError;

  @override
  State<ConnectScreen> createState() => _ConnectScreenState();
}

class _ConnectScreenState extends State<ConnectScreen>
    with SingleTickerProviderStateMixin {
  static const String _prefIpKey = 'last_ip';
  static const String _prefPortKey = 'last_port';
  static const int _defaultPort = 5000;

  final _ipController = TextEditingController();
  final _portController = TextEditingController(text: '$_defaultPort');
  final _formKey = GlobalKey<FormState>();

  final _wsService = WebSocketService();
  final _udpService = UdpDiscoveryService();

  final List<DiscoveredServer> _discovered = [];
  bool _scanning =
      true; // true from the start so first frame shows "Looking for servers…"
  bool _connecting = false;
  String? _errorMessage;

  // Pulsing dot animation
  late AnimationController _pulseController;
  late Animation<double> _pulseAnim;

  @override
  void initState() {
    super.initState();
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    )..repeat(reverse: true);
    _pulseAnim = Tween<double>(begin: 0.4, end: 1.0).animate(
      CurvedAnimation(parent: _pulseController, curve: Curves.easeInOut),
    );
    _errorMessage = widget.initialError;
    _loadPrefs();
    _startScan();
  }

  Future<void> _loadPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    final ip = prefs.getString(_prefIpKey) ?? '';
    final port = prefs.getInt(_prefPortKey) ?? _defaultPort;
    if (mounted) {
      _ipController.text = ip;
      _portController.text = '$port';
    }
  }

  Future<void> _savePrefs(String ip, int port) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefIpKey, ip);
    await prefs.setInt(_prefPortKey, port);
  }

  // ── UDP scan ─────────────────────────────────────────────────────────────────

  Future<void> _startScan() async {
    setState(() {
      _scanning = true;
      _discovered.clear();
    });
    _udpService.reset();

    // discover() now uses a proper listen() and closes after 5 s.
    await for (final server in _udpService.discover()) {
      if (mounted) setState(() => _discovered.add(server));
    }

    if (mounted) setState(() => _scanning = false);
  }

  // ── Connect ───────────────────────────────────────────────────────────────────

  Future<void> _connectToDiscovered(String ip) async {
    _udpService.stop();
    setState(() {
      _ipController.text = ip;
      _scanning = false;
    });
    await _connect();
  }

  Future<void> _scanQr() async {
    final link = await showQrScanner(context);
    if (link == null || !mounted) return;
    _udpService.stop();
    setState(() {
      _scanning = false;
      _ipController.text = link.host;
      _portController.text = '${link.port}';
    });
    await _connect(scannedPin: link.pin);
  }

  /// Connects to the address in the fields. [scannedPin] comes from the PC's
  /// QR code and pairs this phone without asking, if its token is unknown.
  Future<void> _connect({String? scannedPin}) async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    FocusScope.of(context).unfocus();

    final ip = _ipController.text.trim();
    final port = int.tryParse(_portController.text.trim()) ?? _defaultPort;

    setState(() {
      _connecting = true;
      _errorMessage = null;
    });

    final outcome = await connectWithPairing(
      attempt: (pin) => _wsService.connect(ip, port, pin: pin),
      askPin: (error) async {
        if (!mounted) return null;
        if (error != null) HapticFeedback.heavyImpact();
        return showPinDialog(
          context,
          error: error,
          serverName: _wsService.serverName,
        );
      },
      scannedPin: scannedPin,
    );

    switch (outcome) {
      case PairingConnected():
        await _savePrefs(ip, port);
        final prefs = await SharedPreferences.getInstance();
        final tabs = TabsController(prefs);
        final shortcuts = ShortcutsStore(prefs);
        HapticFeedback.mediumImpact();
        if (mounted) {
          _udpService.stop();
          Navigator.of(context).pushReplacement(
            MaterialPageRoute(
              builder: (_) => HomeShell(
                wsService: _wsService,
                serverIp: ip,
                tabs: tabs,
                shortcuts: shortcuts,
              ),
            ),
          );
        }
      case PairingCancelled():
        _connectFailed(null);
      case PairingRefused(:final message):
        _connectFailed(message);
      case PairingUnreachable(:final error):
        _connectFailed(
          'Could not connect to $ip:$port\n'
          '${error.toString().split('\n').first}',
        );
    }
  }

  void _connectFailed(String? message) {
    if (message != null) HapticFeedback.heavyImpact();
    if (!mounted) return;
    setState(() {
      _connecting = false;
      _errorMessage = message;
    });
  }

  // ── Build ─────────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 24),
            child: Form(
              key: _formKey,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Title
                  const Text(
                    'Remote\nTouchpad',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 40,
                      fontWeight: FontWeight.w200,
                      height: 1.1,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Connect to your Windows PC',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 36),

                  // Scan status row
                  _ScanRow(
                    scanning: _scanning,
                    found: _discovered.isNotEmpty,
                    pulseAnim: _pulseAnim,
                    onRescan: _startScan,
                  ),
                  const SizedBox(height: 12),

                  // Discovered IP chips
                  if (_discovered.isNotEmpty) ...[
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: _discovered.map(_buildChip).toList(),
                    ),
                    const SizedBox(height: 20),
                  ],

                  // IP field
                  TextFormField(
                    controller: _ipController,
                    style: const TextStyle(color: Colors.white),
                    cursorColor: Colors.blue,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Server IP',
                      hintText: 'e.g. 192.168.1.42',
                      hintStyle: TextStyle(color: Colors.white24),
                      labelStyle: TextStyle(color: Colors.white54),
                      prefixIcon: Icon(
                        Icons.computer,
                        color: Colors.white38,
                        size: 20,
                      ),
                    ),
                    validator: (v) {
                      if (v == null || v.trim().isEmpty) {
                        return 'Enter an IP address';
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 12),

                  // Port field
                  TextFormField(
                    controller: _portController,
                    style: const TextStyle(color: Colors.white),
                    cursorColor: Colors.blue,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Port',
                      labelStyle: TextStyle(color: Colors.white54),
                      prefixIcon: Icon(
                        Icons.lan,
                        color: Colors.white38,
                        size: 20,
                      ),
                    ),
                    validator: (v) {
                      final p = int.tryParse(v ?? '');
                      if (p == null || p < 1 || p > 65535) {
                        return 'Enter a valid port (1\u201365535)';
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 24),

                  // Connect button
                  ElevatedButton(
                    onPressed: _connecting ? null : () => _connect(),
                    child: _connecting
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Text('CONNECT'),
                  ),
                  const SizedBox(height: 12),

                  // Scan the QR on the PC's Home page: fills the fields,
                  // connects, and pairs without typing the PIN.
                  OutlinedButton.icon(
                    onPressed: _connecting ? null : _scanQr,
                    icon: const Icon(Icons.qr_code_scanner, size: 20),
                    label: const Text('SCAN QR CODE'),
                  ),

                  // Error message
                  if (_errorMessage != null) ...[
                    const SizedBox(height: 16),
                    Text(
                      _errorMessage!,
                      style: const TextStyle(
                        color: Colors.redAccent,
                        fontSize: 13,
                      ),
                      textAlign: TextAlign.center,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildChip(DiscoveredServer server) {
    final ip = server.ip;
    return ActionChip(
      label: Text(
        server.name == null ? ip : '${server.name}  ·  $ip',
        style: const TextStyle(color: Colors.white70, fontSize: 13),
      ),
      backgroundColor: AppTheme.card,
      side: const BorderSide(color: Colors.blue, width: 0.8),
      padding: const EdgeInsets.symmetric(horizontal: 4),
      onPressed: () => _connectToDiscovered(ip),
    );
  }

  @override
  void dispose() {
    _pulseController.dispose();
    _ipController.dispose();
    _portController.dispose();
    _udpService.stop();
    super.dispose();
  }
}

// ── Scan status row widget ───────────────────────────────────────────────────

class _ScanRow extends StatelessWidget {
  const _ScanRow({
    required this.scanning,
    required this.found,
    required this.pulseAnim,
    required this.onRescan,
  });

  final bool scanning;
  final bool found;
  final Animation<double> pulseAnim;
  final VoidCallback onRescan;

  @override
  Widget build(BuildContext context) {
    final label = scanning
        ? 'Looking for servers…'
        : found
        ? 'Server found — tap to connect'
        : 'No servers found — enter IP manually';

    final showRescan = !scanning && !found;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            AnimatedBuilder(
              animation: pulseAnim,
              builder: (_, _) => Opacity(
                opacity: scanning ? pulseAnim.value : (found ? 1.0 : 0.4),
                child: Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: found && !scanning ? Colors.green : Colors.blue,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(label, style: Theme.of(context).textTheme.bodySmall),
          ],
        ),
        if (showRescan) ...[
          const SizedBox(height: 8),
          GestureDetector(
            onTap: onRescan,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.refresh, color: Colors.blue, size: 15),
                const SizedBox(width: 4),
                Text(
                  'Scan again',
                  style: Theme.of(
                    context,
                  ).textTheme.bodySmall?.copyWith(color: Colors.blue),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}
