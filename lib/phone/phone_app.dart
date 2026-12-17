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
  bool _tilt = false;
  bool _phoneMic = false;
  bool _pcMic = false;
  bool _speakerReady = false;
  String _status = 'Scan the code on your PC';

  @override
  void initState() {
    super.initState();
    SystemChrome.setPreferredOrientations(const [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    _listenLinks();
    _prepareSpeaker();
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

  Future<void> _open(Uri uri) async {
    if (uri.scheme != 'phonepad') return;
    final host = uri.queryParameters['host'];
    final port = int.tryParse(uri.queryParameters['port'] ?? '') ?? 8080;
    if (host == null || host.isEmpty) return;
    await _socket?.close();
    setState(() => _status = 'Connecting…');
    try {
      final socket = await WebSocket.connect('ws://$host:$port/ws');
      _socket = socket;
      _sendTimer?.cancel();
      _sendTimer = Timer.periodic(const Duration(milliseconds: 16), (_) => _sendPad());
      socket.listen(_onMessage, onDone: () {
        if (mounted) setState(() => _status = 'Disconnected');
      });
      _tiltSub ??= accelerometerEventStream().listen((event) {
        _tiltX = _tiltX * 0.82 + (event.x / 9.8) * 0.18;
        _tiltY = _tiltY * 0.82 + (event.y / 9.8) * 0.18;
      });
      if (mounted) setState(() => _status = 'Connected');
    } catch (_) {
      if (mounted) setState(() => _status = 'Could not reach the PC');
    }
  }

  void _onMessage(dynamic data) {
    if (data is String) {
      final map = jsonDecode(data);
      if (map is Map && map['op'] == 'cfg' && mounted) {
        setState(() {
          _phoneMic = map['phoneMic'] == true;
          _pcMic = map['pcMic'] == true;
        });
        _syncMic();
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
      lx = (lx + _tiltX).clamp(-1.0, 1.0);
      ly = (ly - _tiltY).clamp(-1.0, 1.0);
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
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(brightness: Brightness.dark, scaffoldBackgroundColor: const Color(0xFF07080C)),
      home: Scaffold(body: _status == 'Connected' ? _pad() : _waiting()),
    );
  }

  Widget _waiting() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Text('Phone Pad', style: TextStyle(fontSize: 36, fontWeight: FontWeight.w700, letterSpacing: -0.8)),
            const SizedBox(height: 8),
            Text(_status, style: const TextStyle(color: Color(0xFFA1A1A6), fontSize: 16)),
          ],
        ),
      ),
    );
  }

  Widget _pad() {
    return ColoredBox(
      color: const Color(0xFF0B0C0F),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              _chip('Tilt', _tilt, () => setState(() => _tilt = !_tilt)),
              _chip('Mic', _phoneMic, () { setState(() => _phoneMic = !_phoneMic); _sendCfg(); }),
              _chip('PC', _pcMic, () { setState(() => _pcMic = !_pcMic); _sendCfg(); }),
            ]),
          ),
          Expanded(
            child: AssembledPad(
              frame: _frame,
              interactive: true,
              onBit: _setBit,
              onLeftStick: (x, y) { _frame.lx = x; _frame.ly = y; },
              onRightStick: (x, y) { _frame.rx = x; _frame.ry = y; },
              onStickClick: _toggleBit,
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text(_status, textAlign: TextAlign.center, style: const TextStyle(color: Color(0xFF30D158), fontSize: 11)),
          ),
        ],
      ),
    );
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
          height: 26,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          alignment: Alignment.center,
          decoration: BoxDecoration(color: on ? const Color(0xFFF5F5F7) : const Color(0xFF22262F), borderRadius: BorderRadius.circular(999)),
          child: Text(label, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: on ? const Color(0xFF111111) : const Color(0xFFF5F5F7))),
        ),
      ),
    );
  }

}
