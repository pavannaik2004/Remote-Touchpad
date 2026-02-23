import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/tcp_service.dart';
import '../services/udp_discovery_service.dart';
import '../theme.dart';
import 'touchpad_screen.dart';

class ConnectScreen extends StatefulWidget {
  const ConnectScreen({super.key});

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

  final _tcpService = TcpService();
  final _udpService = UdpDiscoveryService();

  final List<String> _discoveredIPs = [];
  bool _scanning = false;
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

  void _startScan() {
    setState(() {
      _scanning = true;
      _discoveredIPs.clear();
    });
    _udpService.reset();
    _udpService
        .discover(timeout: const Duration(seconds: 10))
        .listen(
          (ip) {
            if (mounted) {
              setState(() => _discoveredIPs.add(ip));
            }
          },
          onDone: () {
            if (mounted) setState(() => _scanning = false);
          },
        );
  }

  // ── Connect ──────────────────────────────────────────────────────────────────

  Future<void> _connect() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    FocusScope.of(context).unfocus();

    final ip = _ipController.text.trim();
    final port = int.tryParse(_portController.text.trim()) ?? _defaultPort;

    setState(() {
      _connecting = true;
      _errorMessage = null;
    });

    try {
      await _tcpService.connect(ip, port);
      await _savePrefs(ip, port);
      HapticFeedback.mediumImpact();
      if (mounted) {
        _udpService.stop();
        Navigator.of(context).pushReplacement(
          MaterialPageRoute(
            builder: (_) =>
                TouchpadScreen(tcpService: _tcpService, serverIp: ip),
          ),
        );
      }
    } catch (e) {
      HapticFeedback.heavyImpact();
      setState(() {
        _connecting = false;
        _errorMessage =
            'Could not connect to $ip:$port\n${e.toString().split('\n').first}';
      });
    }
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
                    pulseAnim: _pulseAnim,
                    onRescan: _startScan,
                  ),
                  const SizedBox(height: 12),

                  // Discovered IP chips
                  if (_discoveredIPs.isNotEmpty) ...[
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: _discoveredIPs.map(_buildChip).toList(),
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
                      labelStyle: TextStyle(color: Colors.white54),
                      prefixIcon: Icon(
                        Icons.computer,
                        color: Colors.white38,
                        size: 20,
                      ),
                    ),
                    validator: (v) {
                      if (v == null || v.trim().isEmpty)
                        return 'Enter an IP address';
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
                      if (p == null || p < 1 || p > 65535)
                        return 'Enter a valid port (1–65535)';
                      return null;
                    },
                  ),
                  const SizedBox(height: 24),

                  // Connect button
                  ElevatedButton(
                    onPressed: _connecting ? null : _connect,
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

  Widget _buildChip(String ip) {
    return ActionChip(
      label: Text(
        ip,
        style: const TextStyle(color: Colors.white70, fontSize: 13),
      ),
      backgroundColor: AppTheme.card,
      side: const BorderSide(color: Colors.blue, width: 0.8),
      padding: const EdgeInsets.symmetric(horizontal: 4),
      onPressed: () => setState(() => _ipController.text = ip),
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
    required this.pulseAnim,
    required this.onRescan,
  });

  final bool scanning;
  final Animation<double> pulseAnim;
  final VoidCallback onRescan;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        if (scanning)
          AnimatedBuilder(
            animation: pulseAnim,
            builder: (_, _) => Opacity(
              opacity: pulseAnim.value,
              child: Container(
                width: 8,
                height: 8,
                decoration: const BoxDecoration(
                  color: Colors.blue,
                  shape: BoxShape.circle,
                ),
              ),
            ),
          )
        else
          const SizedBox(width: 8, height: 8),
        const SizedBox(width: 8),
        Text(
          scanning ? 'Scanning for servers…' : 'Scan complete',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const Spacer(),
        if (!scanning)
          GestureDetector(
            onTap: onRescan,
            child: const Text(
              'Rescan',
              style: TextStyle(color: Colors.blue, fontSize: 12),
            ),
          ),
      ],
    );
  }
}
