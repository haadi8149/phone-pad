import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:app_links/app_links.dart';
import 'package:flutter/services.dart';
import 'package:flutter_pcm_sound/flutter_pcm_sound.dart';
import 'package:material_ui/material_ui.dart';
import 'package:record/record.dart' hide IosAudioCategory;
import 'package:sensors_plus/sensors_plus.dart';

import '../assembled_pad.dart';
import '../pad_state.dart';
import 'scan_pane.dart';

class PhoneApp extends StatefulWidget {
  const PhoneApp({super.key});

  @override
  State<PhoneApp> createState() => _PhoneAppState();
}

class _PhoneAppState extends State<PhoneApp> {
  final AppLinks _links = AppLinks();
  final AudioRecorder _recorder = AudioRecorder();
  WebSocket? _socket;
  StreamSubscription<Uri>? _linkSub;
  StreamSubscription<AccelerometerEvent>? _tiltSub;
  StreamSubscription<Uint8List>? _micSub;
  Timer? _sendTimer;
  final PadFrame _frame = PadFrame();
  double _tiltX = 0;
  double _tiltY = 0;
  double _tiltBaseX = 0;
  double _tiltBaseY = 0;
  bool _tilt = false;
  bool _phoneMic = false;
  bool _pcMic = false;
  bool _speakerReady = false;
  bool _connected = false;
  bool _opening = false;
  bool _menu = false;
  String _status = 'Scan the code on your PC';
  String _pill = 'Connected';
  final TextEditingController _address = TextEditingController();

  @override
  void initState() {
    super.initState();
    _chrome();
    _applyOrientation();
    _listenLinks();
    _prepareSpeaker();
  }

  void _chrome() {
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
      statusBarColor: Color(0x00000000),
      systemNavigationBarColor: Color(0x00000000),
      statusBarIconBrightness: Brightness.light,
      systemNavigationBarIconBrightness: Brightness.light,
    ));
  }

  void _applyOrientation() {
    SystemChrome.setPreferredOrientations(
      _connected
          ? const [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]
          : const [DeviceOrientation.portraitUp],
    );
  }

  Future<void> _listenLinks() async {
    final initial = await _links.getInitialLink();
    if (initial != null) _open(initial);
    _linkSub = _links.uriLinkStream.listen(_open);
  }

  Future<void> _prepareSpeaker() async {
    try {
      await FlutterPcmSound.setup(sampleRate: 48000, channelCount: 1, iosAudioCategory: IosAudioCategory.playAndRecord);
      await FlutterPcmSound.setFeedThreshold(4800);
      FlutterPcmSound.setFeedCallback((remaining) {});
      FlutterPcmSound.start();
      _speakerReady = true;
    } catch (_) {}
  }

  ({String host, int port})? _endpoint(Uri uri) {
    if (uri.scheme == 'phonepad') {
      final host = uri.queryParameters['host'];
      if (host == null || host.isEmpty) return null;
      return (host: host, port: int.tryParse(uri.queryParameters['port'] ?? '') ?? 8080);
    }
    if (uri.scheme == 'http' || uri.scheme == 'https' || uri.scheme == 'ws' || uri.scheme == 'wss') {
      if (uri.host.isEmpty) return null;
      return (host: uri.host, port: uri.hasPort ? uri.port : 8080);
    }
    return null;
  }

  Future<void> _open(Uri uri) async {
    final endpoint = _endpoint(uri);
    if (endpoint == null) {
      if (mounted) setState(() => _status = 'That code is not from Phone Pad');
      return;
    }
    if (_opening) return;
    _opening = true;
    await _socket?.close();
    if (mounted) setState(() => _status = 'Connecting…');
    try {
      final socket = await WebSocket.connect('ws://${endpoint.host}:${endpoint.port}/ws');
      _socket = socket;
      _sendTimer?.cancel();
      _sendTimer = Timer.periodic(const Duration(milliseconds: 16), (_) => _sendPad());
      socket.listen(_onMessage, onDone: () {
        if (!mounted) return;
        setState(() {
          _connected = false;
          _status = 'Disconnected';
        });
        _applyOrientation();
      });
      _tiltSub ??= accelerometerEventStream().listen((event) {
        _tiltX = _tiltX * 0.82 + (event.x / 9.8) * 0.18;
        _tiltY = _tiltY * 0.82 + (event.y / 9.8) * 0.18;
      });
      if (mounted) {
        setState(() {
          _connected = true;
          _status = 'Connected';
          _pill = 'Connected';
        });
        _applyOrientation();
      }
    } catch (_) {
      if (mounted) setState(() => _status = 'Could not reach the PC');
    } finally {
      _opening = false;
    }
  }

  void _connectManual() {
    var text = _address.text.trim();
    if (text.isEmpty) {
      setState(() => _status = 'Enter the address shown on the PC');
      return;
    }
    if (!text.contains('://')) text = 'http://$text';
    final uri = Uri.tryParse(text);
    if (uri == null) {
      setState(() => _status = 'Enter the address shown on the PC');
      return;
    }
    _open(uri);
  }

  Future<void> _disconnect() async {
    _sendTimer?.cancel();
    await _socket?.close();
    _socket = null;
    if (!mounted) return;
    setState(() {
      _connected = false;
      _status = 'Scan the code on your PC';
    });
    _applyOrientation();
  }

  void _onMessage(dynamic data) {
    if (data is String) {
      final map = jsonDecode(data);
      if (map is Map && mounted) {
        if (map['op'] == 'gyro' && map['recenter'] == true) {
          _recenterGyro();
          return;
        }
        if (map['op'] == 'cfg') {
          setState(() {
            _phoneMic = map['phoneMic'] == true;
            _pcMic = map['pcMic'] == true;
          });
          _syncMic();
        }
      }
      return;
    }
    if (data is List<int> && data.isNotEmpty && data.first == 2 && _pcMic && _speakerReady) {
      final samples = <int>[];
      for (var i = 1; i + 1 < data.length; i += 2) {
        samples.add((data[i] | (data[i + 1] << 8)).toSigned(16));
      }
      if (samples.isNotEmpty) FlutterPcmSound.feed(PcmArrayInt16.fromList(samples));
    }
  }

  void _sendPad() {
    final socket = _socket;
    if (socket == null) return;
    var lx = _frame.lx;
    var ly = _frame.ly;
    if (_tilt) {
      lx = (lx + (_tiltX - _tiltBaseX)).clamp(-1.0, 1.0);
      ly = (ly - (_tiltY - _tiltBaseY)).clamp(-1.0, 1.0);
    }
    socket.add(jsonEncode({
      'op': 'pad',
      'b': _frame.buttons,
      'lx': lx,
      'ly': ly,
      'rx': _frame.rx,
      'ry': _frame.ry,
      'lt': _frame.lt,
      'rt': _frame.rt,
    }));
  }

  void _sendCfg() {
    _socket?.add(jsonEncode({'op': 'cfg', 'phoneMic': _phoneMic, 'pcMic': _pcMic}));
    _syncMic();
  }

  Future<void> _syncMic() async {
    if (_phoneMic && _micSub == null) {
      if (!await _recorder.hasPermission()) return;
      final stream = await _recorder.startStream(const RecordConfig(encoder: AudioEncoder.pcm16bits, sampleRate: 48000, numChannels: 1));
      _micSub = stream.listen((chunk) {
        final socket = _socket;
        if (socket == null || !_phoneMic) return;
        socket.add([1, ...chunk]);
      });
    }
    if (!_phoneMic && _micSub != null) {
      await _micSub?.cancel();
      _micSub = null;
      if (await _recorder.isRecording()) await _recorder.stop();
    }
  }

  void _setBit(int bit, bool down) {
    if (down) {
      _frame.buttons |= bit;
      HapticFeedback.selectionClick();
    } else {
      _frame.buttons &= ~bit;
    }
    if (bit == PadButtons.lt) _frame.lt = down ? 1 : 0;
    if (bit == PadButtons.rt) _frame.rt = down ? 1 : 0;
    setState(() {});
  }

  @override
  void dispose() {
    _sendTimer?.cancel();
    _linkSub?.cancel();
    _tiltSub?.cancel();
    _micSub?.cancel();
    _socket?.close();
    _recorder.dispose();
    _address.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: const Color(0xFF07080C),
        colorScheme: const ColorScheme.dark(primary: Color(0xFFF5F5F7), surface: Color(0xFF14161C)),
      ),
      home: Scaffold(
        body: _connected ? _pad() : _waiting(),
      ),
    );
  }

  Widget _waiting() {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 42,
                  height: 42,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: const Color(0xFF1C1E26),
                    borderRadius: BorderRadius.circular(13),
                    border: Border.all(color: const Color(0xFF2A2E38)),
                  ),
                  child: const Icon(Icons.sports_esports, size: 22),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Phone Pad', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700, letterSpacing: -0.5)),
                      const SizedBox(height: 2),
                      Text(_status, style: const TextStyle(color: Color(0xFFA1A1A6), fontSize: 13)),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Expanded(child: ScanPane(onCode: (raw) {
              final uri = Uri.tryParse(raw.trim());
              if (uri == null) {
                setState(() => _status = 'That code is not from Phone Pad');
                return;
              }
              _open(uri);
            })),
            const SizedBox(height: 14),
            const Text(
              'Point at the code. The phone camera opens this app full screen.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Color(0xFFA1A1A6), fontSize: 13, height: 1.4),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _address,
                    keyboardType: TextInputType.url,
                    textInputAction: TextInputAction.go,
                    onSubmitted: (_) => _connectManual(),
                    style: const TextStyle(fontSize: 15),
                    decoration: InputDecoration(
                      hintText: 'Or type the PC address',
                      hintStyle: const TextStyle(color: Color(0xFF6E7480)),
                      filled: true,
                      fillColor: const Color(0xFF14161C),
                      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: Color(0xFF2A2E38))),
                      enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: Color(0xFF2A2E38))),
                      focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: Color(0xFFF5F5F7))),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  height: 48,
                  child: FilledButton(
                    onPressed: _connectManual,
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFFF5F5F7),
                      foregroundColor: const Color(0xFF111111),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                    ),
                    child: const Text('Connect', style: TextStyle(fontWeight: FontWeight.w700)),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            const Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                DecoratedBox(
                  decoration: BoxDecoration(color: Color(0xFF30D158), shape: BoxShape.circle),
                  child: SizedBox(width: 7, height: 7),
                ),
                SizedBox(width: 8),
                Text('Same Wi-Fi as the computer', style: TextStyle(color: Color(0xFFA1A1A6), fontSize: 12)),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _pad() {
    return ColoredBox(
      color: const Color(0xFF07080C),
      child: Stack(
        children: [
          const Positioned.fill(child: ColoredBox(color: Color(0xFF07080C))),
          Positioned.fill(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(4, 2, 4, 28),
              child: AssembledPad(
                frame: _frame,
                interactive: true,
                onBit: _setBit,
                onLeftStick: (x, y) {
                  _frame.lx = x;
                  _frame.ly = y;
                },
                onRightStick: (x, y) {
                  _frame.rx = x;
                  _frame.ry = y;
                },
                onStickClick: _toggleBit,
              ),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: SafeArea(
              top: false,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AnimatedSize(
                    duration: const Duration(milliseconds: 180),
                    curve: Curves.easeOut,
                    alignment: Alignment.bottomCenter,
                    child: _menu ? _menuPanel() : const SizedBox(width: double.infinity, height: 0),
                  ),
                  GestureDetector(
                    onTap: () => setState(() => _menu = !_menu),
                    child: Container(
                      margin: const EdgeInsets.only(bottom: 6),
                      height: 28,
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      decoration: BoxDecoration(
                        color: const Color(0xE614161C),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(color: const Color(0xFF2C313C)),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const DecoratedBox(
                            decoration: BoxDecoration(color: Color(0xFF30D158), shape: BoxShape.circle),
                            child: SizedBox(width: 7, height: 7),
                          ),
                          const SizedBox(width: 6),
                          Text(_menu ? 'Hide' : 'Menu', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _menuPanel() {
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 6),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
      decoration: BoxDecoration(
        color: const Color(0xF014161C),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: const Color(0xFF2C313C)),
      ),
      child: Wrap(
        alignment: WrapAlignment.center,
        spacing: 6,
        runSpacing: 6,
        children: [
          _chip('Tilt', _tilt, () {
            setState(() => _tilt = !_tilt);
            if (_tilt) _recenterGyro();
          }),
          _chip('Center', false, _recenterGyro),
          _chip('Mic', _phoneMic, () {
            setState(() => _phoneMic = !_phoneMic);
            _sendCfg();
          }),
          _chip('PC', _pcMic, () {
            setState(() => _pcMic = !_pcMic);
            _sendCfg();
          }),
          _chip('Close', false, _disconnect),
        ],
      ),
    );
  }

  void _recenterGyro() {
    _tiltBaseX = _tiltX;
    _tiltBaseY = _tiltY;
    if (!mounted) return;
    setState(() => _pill = 'Centered');
    Future<void>.delayed(const Duration(milliseconds: 900), () {
      if (mounted && _connected) setState(() => _pill = 'Connected');
    });
  }

  void _toggleBit(int bit) {
    final on = (_frame.buttons & bit) == 0;
    _setBit(bit, on);
  }

  Widget _chip(String label, bool on, VoidCallback tap) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 3),
      child: GestureDetector(
        onTap: tap,
        child: Container(
          height: 32,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: on ? const Color(0xFFF5F5F7) : const Color(0xFF22262F),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: on ? const Color(0xFFF5F5F7) : const Color(0xFF2C313C)),
          ),
          child: Text(label, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: on ? const Color(0xFF111111) : const Color(0xFFF5F5F7))),
        ),
      ),
    );
  }

}
