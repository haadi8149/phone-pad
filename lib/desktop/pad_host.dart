import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../pad_state.dart';
import 'lan_tls.dart';
import 'mic_bridge.dart';

class LanAdapter {
  final String name;
  final String ip;
  const LanAdapter(this.name, this.ip);

  String get _norm => name.toLowerCase().replaceAll(RegExp(r'[\u2010\u2011\u2012\u2013\u2014\u2212]'), '-');

  bool get isWifi {
    final n = _norm;
    return n.contains('wi-fi') || n.contains('wifi') || n.contains('wlan') || n.contains('wireless');
  }

  bool get isVirtual {
    final n = _norm;
    if (ip.startsWith('192.168.56.') || ip.startsWith('192.168.122.')) return true;
    return n.contains('vethernet') ||
        n.contains('virtual') ||
        n.contains('vbox') ||
        n.contains('virtualbox') ||
        n.contains('vmware') ||
        n.contains('host-only') ||
        n.contains('wsl') ||
        n.contains('hyper-v') ||
        n.contains('bluetooth') ||
        n.contains('tunnel') ||
        n.contains('vpn') ||
        n.contains('tailscale') ||
        n.contains('zerotier') ||
        n.contains('docker') ||
        n.contains('loopback');
  }

  String get label {
    if (isWifi) return 'Wi-Fi  ·  $ip';
    if (isVirtual) return 'Virtual  ·  $ip';
    if (name.toLowerCase().contains('ethernet')) return 'Ethernet  ·  $ip';
    return '$name  ·  $ip';
  }
}

class PadHost {
  HttpServer? _server;
  HttpServer? _secure;
  final MicBridge _bridge = MicBridge();
  WebSocket? _socket;
  String advertiseIp = '';
  bool browserOnly = false;
  final void Function(PadFrame frame) onPad;
  final void Function(Uint8List pcm) onPhoneMic;
  final void Function(bool phoneMic, bool pcMic) onAudioFlags;
  final void Function(bool connected) onConnection;

  PadHost({
    required this.onPad,
    required this.onPhoneMic,
    required this.onAudioFlags,
    required this.onConnection,
  });

  bool get connected => _socket != null;
  int get httpPort => _server?.port ?? 8080;

  void disconnectPhone() {
    _socket?.close();
  }

  Future<String> start() async {
    final adapters = await listAdapters();
    if (advertiseIp.isEmpty || adapters.any((a) => a.ip == advertiseIp && a.isVirtual)) {
      advertiseIp = adapters.where((a) => a.isWifi && !a.isVirtual).firstOrNull?.ip ??
          adapters.where((a) => !a.isVirtual).firstOrNull?.ip ??
          adapters.firstOrNull?.ip ??
          '127.0.0.1';
    }
    if (_server != null) return joinUrl;
    HttpServer? server;
    for (var port = 8080; port < 8090; port++) {
      try {
        server = await HttpServer.bind(InternetAddress.anyIPv4, port);
        break;
      } on SocketException {
        server = null;
      }
    }
    if (server == null) {
      throw StateError('Another Phone Pad window is still using the connection. Close it, then press Finish.');
    }
    _server = server;
    server.listen(_serve);
    unawaited(_startSecure(server.port));
    unawaited(_bridge.start(targetPort: server.port));
    return joinUrl;
  }

  Future<void> _startSecure(int httpPort) async {
    if (_secure != null) return;
    final tls = await LanTls.load(advertiseIp);
    if (tls == null) return;
    for (var port = 8443; port < 8453; port++) {
      try {
        final secure = await HttpServer.bindSecure(InternetAddress.anyIPv4, port, tls);
        _secure = secure;
        secure.listen(_serve);
        return;
      } on SocketException {
        continue;
      }
    }
  }

  File? _partFile(String name) {
    const allowed = {
      'shell.png',
      'lt.png', 'rt.png', 'lb.png', 'rb.png',
      'btn_a.png', 'btn_b.png', 'btn_x.png', 'btn_y.png',
      'stick_cap.png', 'ring.png', 'dpad.png', 'guide.png',
      'view_btn.png', 'menu_btn.png', 'share.png',
    };
    if (!allowed.contains(name)) return null;
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final here = Directory.current.path;
    for (final path in <String>[
      '$exeDir\\data\\flutter_assets\\assets\\controller\\parts\\$name',
      '$here\\build\\windows\\x64\\runner\\Debug\\data\\flutter_assets\\assets\\controller\\parts\\$name',
      '$here\\assets\\controller\\parts\\$name',
    ]) {
      final file = File(path);
      if (file.existsSync()) return file;
    }
    return null;
  }

  Future<void> _servePart(HttpRequest request) async {
    final name = request.uri.pathSegments.isEmpty ? '' : request.uri.pathSegments.last;
    final file = _partFile(name);
    if (file == null) {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }
    request.response.headers.contentType = ContentType('image', 'png');
    request.response.headers.set('Cache-Control', 'no-store');
    await request.response.addStream(file.openRead());
    await request.response.close();
  }

  Future<void> _serve(HttpRequest request) async {
      request.response.headers.set('Access-Control-Allow-Origin', '*');
      request.response.headers.set('Access-Control-Allow-Methods', 'GET, POST, OPTIONS');
      request.response.headers.set('Access-Control-Allow-Headers', 'Content-Type');
      if (request.method == 'OPTIONS') {
        request.response.statusCode = HttpStatus.noContent;
        await request.response.close();
        return;
      }
      if (request.uri.path == '/mic-origin') {
        request.response.headers.contentType = ContentType.json;
        request.response.headers.set('Cache-Control', 'no-store');
        request.response.write(jsonEncode({
          'url': _bridge.origin,
          'lan': lanMicUrl,
          'error': _bridge.lastError,
        }));
        await request.response.close();
        return;
      }
      if (request.uri.path.startsWith('/parts/')) {
        await _servePart(request);
        return;
      }
      if (request.uri.path == '/ws' && WebSocketTransformer.isUpgradeRequest(request)) {
        final socket = await WebSocketTransformer.upgrade(request);
        await _socket?.close();
        _socket = socket;
        onConnection(true);
        socket.listen(
          (data) {
            if (data is String) {
              final map = jsonDecode(data);
              if (map is! Map) return;
              if (map['op'] == 'cfg') {
                onAudioFlags(map['phoneMic'] == true, map['pcMic'] == true);
                return;
              }
              final frame = PadFrame()
                ..buttons = (map['b'] as num?)?.toInt() ?? 0
                ..lx = (map['lx'] as num?)?.toDouble() ?? 0
                ..ly = (map['ly'] as num?)?.toDouble() ?? 0
                ..rx = (map['rx'] as num?)?.toDouble() ?? 0
                ..ry = (map['ry'] as num?)?.toDouble() ?? 0
                ..lt = (map['lt'] as num?)?.toDouble() ?? 0
                ..rt = (map['rt'] as num?)?.toDouble() ?? 0;
              onPad(frame);
              return;
            }
            if (data is List<int> && data.length > 1 && data.first == 1) {
              onPhoneMic(Uint8List.fromList(data.sublist(1)));
            } else if (data is ByteBuffer) {
              final bytes = data.asUint8List();
              if (bytes.length > 1 && bytes.first == 1) onPhoneMic(bytes.sublist(1));
            }
          },
          onDone: () => _drop(socket),
          onError: (_) => _drop(socket),
        );
        return;
      }
      request.response.headers.contentType = ContentType('text', 'html', charset: 'utf-8');
      request.response.headers.set('Cache-Control', 'no-store, no-cache, must-revalidate, max-age=0');
      request.response.headers.set('Pragma', 'no-cache');
      request.response.headers.set('Expires', '0');
      final wantPlay = browserOnly || request.uri.path == '/play' || request.uri.path.isEmpty || request.uri.path == '/';
      final page = wantPlay ? _playPage : _joinPage(advertiseIp, _server?.port ?? 8080);
      request.response.write(page);
      await request.response.close();
  }

  static const assetVersion = '38';

  String get lanJoinUrl {
    final port = _server?.port ?? 8080;
    return 'http://$advertiseIp:$port/play?v=$assetVersion';
  }

  String get joinUrl => lanJoinUrl;

  String get lanMicUrl {
    final port = _secure?.port;
    if (port == null) return '';
    return 'https://$advertiseIp:$port/play?v=$assetVersion&mic=1';
  }

  String get micOrigin => _bridge.origin;

  String get appJoinUrl {
    final port = _server?.port ?? 8080;
    return 'phonepad://connect?host=$advertiseIp&port=$port';
  }

  static Future<List<LanAdapter>> listAdapters() async {
    final found = <LanAdapter>[];
    for (final interface in await NetworkInterface.list(type: InternetAddressType.IPv4, includeLinkLocal: false)) {
      for (final address in interface.addresses) {
        if (address.isLoopback) continue;
        final ip = address.address;
        if (ip.startsWith('169.254.')) continue;
        found.add(LanAdapter(interface.name, ip));
      }
    }
    final unique = <String, LanAdapter>{};
    for (final adapter in found) {
      unique.putIfAbsent(adapter.ip, () => adapter);
    }
    final list = unique.values.toList();
    list.sort((a, b) {
      int rank(LanAdapter item) => item.isWifi ? 0 : item.isVirtual ? 2 : 1;
      return rank(a).compareTo(rank(b));
    });
    return list;
  }

  void sendFlags(bool phoneMic, bool pcMic, {double lookSens = 2, double moveSens = 1, bool invertLook = false}) {
    _sendText(jsonEncode({
      'op': 'cfg',
      'phoneMic': phoneMic,
      'pcMic': pcMic,
      'lookSens': lookSens,
      'moveSens': moveSens,
      'invertLook': invertLook,
    }));
  }

  final BytesBuilder _micOut = BytesBuilder(copy: false);

  void sendMic(Uint8List pcm) {
    final socket = _socket;
    if (socket == null || socket.readyState != WebSocket.open || pcm.isEmpty) return;
    _micOut.add(pcm);
    const chunk = 960;
    while (_micOut.length >= chunk) {
      final all = _micOut.toBytes();
      _micOut.clear();
      if (all.length > chunk) _micOut.add(all.sublist(chunk));
      final packet = Uint8List(chunk + 1);
      packet[0] = 2;
      packet.setAll(1, all.sublist(0, chunk));
      socket.add(packet);
    }
  }

  Future<void> close() async {
    _micOut.clear();
    await _socket?.close();
    _socket = null;
    await _server?.close(force: true);
    await _secure?.close(force: true);
    await _bridge.close();
    _server = null;
    _secure = null;
  }

  void _drop(WebSocket socket) {
    _micOut.clear();
    if (_socket != socket) return;
    _socket = null;
    onConnection(false);
  }

  void sendGyroRecenter() {
    _sendText(jsonEncode({'op': 'gyro', 'recenter': true}));
  }

  void _sendText(String text) {
    final socket = _socket;
    if (socket == null || socket.readyState != WebSocket.open) return;
    socket.add(text);
  }
}

String _joinPage(String ip, int port) => '''
<html><head>
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Phone Pad</title>
<style>
  body { font-family: -apple-system, Segoe UI, sans-serif; background: #0b0c10; color: #f5f5f7; display: grid; place-items: center; min-height: 100dvh; margin: 0; }
  a { color: #0a84ff; }
</style>
</head><body>
<p>Open this on your phone to use it as a controller.</p>
<p><a href="/play?v=${PadHost.assetVersion}">Open the controller</a></p>
<script>
  location.replace('/play?v=${PadHost.assetVersion}');
</script>
</body></html>
''';

const String _playPage = r'''
<!DOCTYPE html>
<html><head>
<meta charset="utf-8">
<meta http-equiv="Cache-Control" content="no-store">
<meta name="viewport" content="width=device-width, initial-scale=1, minimum-scale=1, maximum-scale=1, user-scalable=no, viewport-fit=cover">
<link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Material+Symbols+Outlined:opsz,wght,FILL,GRAD@24,500,0,0">
<meta name="apple-mobile-web-app-capable" content="yes">
<meta name="mobile-web-app-capable" content="yes">
<meta name="apple-mobile-web-app-status-bar-style" content="black-translucent">
<title>Phone Pad</title>
<style>
  :root {
    --bg: #0c0d11;
    --ink: #f5f5f7;
    --muted: #9aa1ad;
    --border: #3c424c;
    --safe-t: env(safe-area-inset-top, 0px);
    --safe-b: env(safe-area-inset-bottom, 0px);
    --safe-l: env(safe-area-inset-left, 0px);
    --safe-r: env(safe-area-inset-right, 0px);
  }
  * { box-sizing: border-box; }
  html, body { margin: 0; height: 100%; background: var(--bg); color: var(--ink); font-family: -apple-system, Segoe UI, sans-serif; touch-action: none; overflow: hidden; user-select: none; -webkit-user-select: none; -webkit-touch-callout: none; -webkit-tap-highlight-color: transparent; }
  body { height: 100dvh; max-height: 100dvh; }
  button { border: 0; color: inherit; font-weight: 700; padding: 0; touch-action: none; user-select: none; background: none; }
  .material-symbols-outlined { font-size: clamp(13px, 3.2vh, 18px); line-height: 1; pointer-events: none; font-variation-settings: 'FILL' 0, 'wght' 500, 'GRAD' 0, 'opsz' 24; }
  .scene { position: relative; height: 100%; min-height: 0; }
  .chip {
    display: flex; align-items: center; justify-content: center;
    background: #1c1f26; color: var(--muted);
    border: 1px solid var(--border);
  }
  .chip.on { background: #ececec; color: #111; border-color: #d8d8de; }
  .dock { position: absolute; left: 0; right: 0; bottom: max(4px, var(--safe-b)); z-index: 9; display: flex; flex-direction: column; align-items: center; gap: 6px; }
  .extras { display: none; gap: 6px; padding: 6px 8px; border-radius: 16px; background: rgba(12,13,17,.92); border: 1px solid var(--border); }
  .dock.open .extras { display: flex; }
  .extras button { width: 32px; height: 32px; border-radius: 999px; }
  .menu-tab { height: 28px; padding: 0 14px; border-radius: 999px; background: rgba(20,22,28,.92); border: 1px solid var(--border); color: var(--ink); font-size: 12px; font-weight: 700; }
  .pad {
    position: absolute;
    left: 50%; top: 50%;
    transform: translate(-50%, -50%);
    width: min(calc(100vw - var(--safe-l) - var(--safe-r) - 4px), calc((100dvh - var(--safe-t) - var(--safe-b) - 8px) * 818 / 537));
    aspect-ratio: 818 / 537;
    height: auto;
    z-index: 1;
  }
  .shell { position: absolute; inset: 0; width: 100%; height: 100%; object-fit: fill; pointer-events: none; }
  .piece, .stick { position: absolute; transform: translate(-50%, -50%); }
  .piece img, .dpad > img { width: 100%; height: 100%; object-fit: contain; pointer-events: none; }
  .piece.on, .stick.clicked { filter: brightness(1.28) drop-shadow(0 0 10px #fff); }
  .piece.on { transform: translate(-50%, -50%) scale(.9); }
  .stick { z-index: 6; width: 16.5%; aspect-ratio: 1; height: auto; }
  .y, .x, .b, .a, .stick, .dpad { z-index: 7; }
  .grip {
    position: absolute;
    z-index: 3;
    display: flex;
    transform: none;
    padding: 0;
    touch-action: none;
  }
  .grip.on { transform: none; filter: none; }
  .grip.on img { transform: scale(.94); filter: brightness(1.3) drop-shadow(0 0 12px #fff); }
  .grip img {
    width: 100%;
    height: 100%;
    object-fit: contain;
    pointer-events: none;
    filter: drop-shadow(0 6px 14px rgba(0,0,0,.55));
  }
  .lt, .rt { width: 21%; height: 19%; }
  .lb, .rb { width: 18%; height: 14%; }
  .lt { left: 0; top: 1%; align-items: flex-end; justify-content: flex-end; }
  .rt { right: 0; top: 1%; left: auto; align-items: flex-end; justify-content: flex-start; }
  .lb { left: 0; top: 17%; align-items: flex-start; justify-content: flex-end; }
  .rb { right: 0; top: 17%; left: auto; align-items: flex-start; justify-content: flex-start; }
  #ls { left: 26%; top: 30.7%; }
  #rs { left: 64.3%; top: 53.8%; }
  .ring { position: absolute; inset: 0; width: 100%; height: 100%; object-fit: contain; pointer-events: none; }
  .knob { width: 78%; height: 78%; position: absolute; left: 11%; top: 11%; object-fit: contain; pointer-events: none; will-change: transform; }
  .dpad { left: 39.2%; top: 53.4%; width: 17.5%; height: 26%; }
  .dpad button { position: absolute; background: transparent; }
  .dpad .n { left: 32%; top: 0; width: 36%; height: 34%; }
  .dpad .s { left: 32%; bottom: 0; width: 36%; height: 34%; }
  .dpad .w { left: 0; top: 32%; width: 34%; height: 36%; }
  .dpad .e { right: 0; top: 32%; width: 34%; height: 36%; }
  .dpad button.on { background: rgba(255,255,255,.18); border-radius: 12px; }
  .view { left: 40.5%; top: 32.2%; width: 5.2%; height: 4.8%; }
  .menu { left: 57.5%; top: 32.2%; width: 5.2%; height: 4.8%; }
  .share { left: 49%; top: 39.5%; width: 4.6%; height: 4.2%; pointer-events: none; }
  .y { left: 76.2%; top: 20.5%; width: 9.5%; height: 9.5%; }
  .x { left: 69.7%; top: 30.2%; width: 9.5%; height: 9.5%; }
  .b { left: 82.5%; top: 30.1%; width: 9.5%; height: 9.5%; }
  .a { left: 76.2%; top: 39.4%; width: 9.5%; height: 9.5%; }
  #status {
    display: none; pointer-events: none;
    font-size: 10px; font-weight: 650; letter-spacing: .08em; text-transform: uppercase;
    color: #34c759;
  }
  .dock.open #status { display: block; }
  .turn {
    position: fixed; inset: 0; z-index: 40;
    display: none; flex-direction: column; align-items: center; justify-content: center;
    gap: 8px; padding: 32px; text-align: center;
    background: radial-gradient(120% 80% at 50% 30%, #1a1e28 0%, #0c0d11 55%);
  }
  .turn.show { display: flex; }
  body.locked .scene { visibility: hidden; }
  .phone-stage { width: 140px; height: 140px; display: grid; place-items: center; margin-bottom: 8px; }
  .phone {
    width: 48px; height: 84px; border: 3px solid #f5f5f7; border-radius: 14px;
    position: relative; box-shadow: 0 16px 40px rgba(0,0,0,.45);
    animation: turn-phone 2.2s ease-in-out infinite;
  }
  .phone-screen {
    position: absolute; inset: 10px 7px 14px; border-radius: 5px;
    background: linear-gradient(160deg, #3a4254, #12151c);
  }
  .phone:after {
    content: ""; position: absolute; left: 50%; bottom: 5px; width: 16px; height: 3px;
    border-radius: 2px; background: #f5f5f7; transform: translateX(-50%);
  }
  @keyframes turn-phone {
    0%, 18% { transform: rotate(0deg); }
    48%, 100% { transform: rotate(-90deg); }
  }
  .turn h1 { margin: 12px 0 0; font-size: 28px; letter-spacing: -.6px; font-weight: 700; }
  .turn p { margin: 0; max-width: 260px; color: var(--muted); font-size: 16px; line-height: 1.45; }
</style>
</head><body>
<div id="turn" class="turn">
  <div class="phone-stage" aria-hidden="true"><div class="phone"><div class="phone-screen"></div></div></div>
  <h1>Turn your phone sideways</h1>
  <p>The controller fills the screen once the phone is landscape.</p>
</div>
<div class="scene">
  <div class="dock" id="dock">
    <span id="status">Connecting…</span>
    <div class="extras">
      <button id="tilt" class="chip" type="button" title="Tilt"><span class="material-symbols-outlined">screen_rotation</span></button>
      <button id="recenter" class="chip" type="button" title="Recenter gyro"><span class="material-symbols-outlined">filter_center_focus</span></button>
      <button id="mic" class="chip" type="button" title="Mic"><span class="material-symbols-outlined">mic</span></button>
      <button id="pcmic" class="chip" type="button" title="PC audio"><span class="material-symbols-outlined">headphones</span></button>
    </div>
    <button id="padmenu" class="menu-tab" type="button">Menu</button>
  </div>
  <div class="pad">
    <img class="shell" src="/parts/shell.png?v=30" alt="">
    <button class="grip lt" data-bit="256"><img src="/parts/lt.png?v=30" alt=""></button>
    <button class="grip lb" data-bit="512"><img src="/parts/lb.png?v=30" alt=""></button>
    <button class="grip rt" data-bit="2048"><img src="/parts/rt.png?v=30" alt=""></button>
    <button class="grip rb" data-bit="1024"><img src="/parts/rb.png?v=30" alt=""></button>
    <div class="stick" id="ls"><img class="ring" src="/parts/ring.png?v=30" alt=""><img class="knob" src="/parts/stick_cap.png?v=30" alt=""></div>
    <div class="stick" id="rs"><img class="ring" src="/parts/ring.png?v=30" alt=""><img class="knob" src="/parts/stick_cap.png?v=30" alt=""></div>
    <div class="piece dpad">
      <img src="/parts/dpad.png?v=30" alt="">
      <button class="n" data-bit="16"></button>
      <button class="w" data-bit="64"></button>
      <button class="e" data-bit="32"></button>
      <button class="s" data-bit="128"></button>
    </div>
    <button class="piece view" data-bit="4096"><img src="/parts/view_btn.png?v=30" alt=""></button>
    <button class="piece menu" data-bit="8192"><img src="/parts/menu_btn.png?v=30" alt=""></button>
    <img class="piece share" src="/parts/share.png?v=30" alt="">
    <button class="piece y" data-bit="8"><img src="/parts/btn_y.png?v=30" alt=""></button>
    <button class="piece x" data-bit="4"><img src="/parts/btn_x.png?v=30" alt=""></button>
    <button class="piece b" data-bit="2"><img src="/parts/btn_b.png?v=30" alt=""></button>
    <button class="piece a" data-bit="1"><img src="/parts/btn_a.png?v=30" alt=""></button>
  </div>
  <audio id="keep" playsinline webkit-playsinline loop></audio>
</div>
<script>
const turn = document.getElementById('turn');
function syncTurn() {
  const narrow = Math.min(window.innerWidth, window.innerHeight) < 820;
  const portrait = window.innerHeight > window.innerWidth;
  const show = narrow && portrait;
  turn.classList.toggle('show', show);
  document.body.classList.toggle('locked', show);
}
syncTurn();
window.addEventListener('resize', syncTurn);
window.addEventListener('orientationchange', () => setTimeout(syncTurn, 60));

const bits = new Set();
const axes = { lx: 0, ly: 0, rx: 0, ry: 0 };
let tiltOn = false, phoneMic = false, pcMic = false, invertLook = false, lookSens = 1.15, moveSens = 1, gamma = 0, beta = 0, gyro0g = 0, gyro0b = 0, audioReady = false;
const queued = [];
const wsTarget = (location.protocol === 'https:' ? 'wss://' : 'ws://') + location.host + '/ws';
const ws = { readyState: 0, binaryType: 'arraybuffer', send() {}, close() {}, _live: null };
function connectPad() {
  if (ws._live) return;
  const live = new WebSocket(wsTarget);
  ws._live = live;
  live.binaryType = 'arraybuffer';
  live.onopen = (event) => { if (ws.onopen) ws.onopen(event); };
  live.onclose = (event) => { if (ws.onclose) ws.onclose(event); };
  live.onmessage = (event) => { if (ws.onmessage) ws.onmessage(event); };
  live.onerror = (event) => { if (ws.onerror) ws.onerror(event); };
  ws.send = (data) => { if (live.readyState === 1) live.send(data); };
  ws.close = () => live.close();
  Object.defineProperty(ws, 'readyState', { get() { return live.readyState; }, configurable: true });
}
const status = document.getElementById('status');
const ctx = new (window.AudioContext || window.webkitAudioContext)();
let micNode, micStream, micGain, wantMic = false, micArmed = false, micFifo = new Int16Array(0);
let pcBuf = new Float32Array(0), pcProc = null, pcAlive = null, heardPc = false;
const keep = document.getElementById('keep');
function silentWav() {
  const rate = 22050, n = 2205;
  const bytes = new Uint8Array(44 + n * 2);
  const v = new DataView(bytes.buffer);
  const txt = (o, s) => { for (let i = 0; i < s.length; i++) bytes[o + i] = s.charCodeAt(i); };
  txt(0, 'RIFF'); v.setUint32(4, 36 + n * 2, true); txt(8, 'WAVEfmt ');
  v.setUint32(16, 16, true); v.setUint16(20, 1, true); v.setUint16(22, 1, true);
  v.setUint32(24, rate, true); v.setUint32(28, rate * 2, true);
  v.setUint16(32, 2, true); v.setUint16(34, 16, true); txt(36, 'data');
  v.setUint32(40, n * 2, true);
  return URL.createObjectURL(new Blob([bytes], { type: 'audio/wav' }));
}
keep.src = silentWav();
keep.loop = true;
keep.volume = 0.02;
function unlockAudio() {
  try { keep.muted = false; keep.play(); } catch (e) {}
  const go = () => {
    audioReady = true;
    startPcPump();
    while (queued.length > 4) queued.shift();
    while (queued.length) playPcm(queued.shift());
    if (wantMic && !micStream) startPhoneMic();
  };
  if (ctx.state === 'suspended') ctx.resume().then(go).catch(go);
  else go();
}
function startPcPump() {
  if (pcProc || ctx.state === 'suspended') return;
  pcProc = ctx.createScriptProcessor(1024, 1, 2);
  const osc = ctx.createOscillator();
  const hush = ctx.createGain();
  hush.gain.value = 0.0001;
  osc.connect(hush);
  hush.connect(pcProc);
  pcProc.connect(ctx.destination);
  try { osc.start(); pcAlive = osc; } catch (e) {}
  pcProc.onaudioprocess = (e) => {
    const L = e.outputBuffer.getChannelData(0);
    const R = e.outputBuffer.getChannelData(1);
    const outRate = ctx.sampleRate, inRate = 48000, need = L.length;
    const take = Math.min(pcBuf.length, Math.ceil(need * inRate / outRate) + 2);
    for (let i = 0; i < need; i++) {
      const src = i * inRate / outRate;
      const i0 = Math.min(pcBuf.length - 1, Math.floor(src));
      const i1 = Math.min(pcBuf.length - 1, i0 + 1);
      const t = src - i0;
      const s = i0 < 0 || pcBuf.length === 0 ? 0 : pcBuf[i0] * (1 - t) + pcBuf[i1] * t;
      L[i] = s; R[i] = s;
    }
    if (take > 0) pcBuf = pcBuf.subarray(Math.min(pcBuf.length, Math.floor(need * inRate / outRate)));
  };
}
function playPcm(raw) {
  if (!raw || raw.byteLength < 3) return;
  try {
    const bytes = raw instanceof ArrayBuffer ? new Uint8Array(raw) : new Uint8Array(raw);
    if (bytes.length < 3 || bytes[0] !== 2) return;
    pcMic = true;
    document.getElementById('pcmic').classList.add('on');
    if (ctx.state === 'suspended') { if (queued.length < 4) queued.push(bytes.buffer); else { queued.shift(); queued.push(bytes.buffer); } unlockAudio(); return; }
    startPcPump();
    const body = bytes.subarray(1);
    const even = body.length - (body.length % 2);
    if (even < 2) return;
    const aligned = new Uint8Array(even);
    aligned.set(body.subarray(0, even));
    const pcm = new Int16Array(aligned.buffer);
    const add = new Float32Array(pcBuf.length + pcm.length);
    add.set(pcBuf);
    const amp = 2.6;
    for (let i = 0; i < pcm.length; i++) {
      let s = pcm[i] / 32768 * amp;
      if (s > 1) s = 1; else if (s < -1) s = -1;
      add[pcBuf.length + i] = s;
    }
    const maxKeep = 2880;
    pcBuf = add.length > maxKeep ? add.subarray(add.length - maxKeep) : add;
    if (!heardPc) { heardPc = true; status.textContent = 'PC sound'; }
  } catch (e) {}
}
function stopPhoneMic() {
  wantMic = false;
  micNode && micNode.disconnect();
  micGain && micGain.disconnect();
  micStream && micStream.getTracks().forEach((t) => t.stop());
  micNode = null; micGain = null; micStream = null;
  micFifo = new Int16Array(0);
  micArmed = false;
}
async function openMicStream() {
  const tries = [
    { echoCancellation: false, autoGainControl: false, noiseSuppression: false, channelCount: 1 },
    { autoGainControl: false, channelCount: 1 },
    true
  ];
  let last;
  for (const audio of tries) {
    try { return await navigator.mediaDevices.getUserMedia({ audio }); } catch (err) { last = err; }
  }
  throw last;
}
async function startPhoneMic() {
  wantMic = true;
  if (micStream) return;
  if (!window.isSecureContext || !navigator.mediaDevices || !navigator.mediaDevices.getUserMedia) {
    status.textContent = 'Opening the microphone…';
    for (let i = 0; i < 20; i++) {
      try {
        const res = await fetch('/mic-origin', {cache:'no-store'});
        const data = await res.json();
        if (data.url) {
          try {
            const stop = new AbortController();
            const timer = setTimeout(() => stop.abort(), 2000);
            const probe = await fetch(data.url + '/mic-origin', {cache:'no-store', signal: stop.signal});
            clearTimeout(timer);
            if (!probe.ok) throw new Error('probe');
            location.replace(data.url + '/play?v=38&mic=1');
            return;
          } catch (err) {}
        }
        if (data.lan) {
          status.textContent = 'If the phone warns about the certificate, tap Advanced, then Continue.';
          location.replace(data.lan);
          return;
        }
        if (data.error) {
          status.textContent = data.error;
          return;
        }
      } catch (e) {}
      await new Promise((resolve) => setTimeout(resolve, 400));
    }
    status.textContent = 'Microphone needs internet on this phone and the PC. Connect both, then tap Mic again.';
    return;
  }
  try {
    if (ctx.state === 'suspended') await ctx.resume();
    micStream = await openMicStream();
    const source = ctx.createMediaStreamSource(micStream);
    micNode = ctx.createScriptProcessor(1024, 1, 1);
    micGain = ctx.createGain();
    micGain.gain.value = 0;
    source.connect(micNode);
    micNode.connect(micGain);
    micGain.connect(ctx.destination);
    status.textContent = 'Mic on';
    micNode.onaudioprocess = (e) => {
      if (!phoneMic || ws.readyState !== 1) return;
      const input = e.inputBuffer.getChannelData(0);
      const from = ctx.sampleRate, to = 48000;
      const count = Math.max(1, Math.round(input.length * to / from));
      const pcm = new Int16Array(count);
      const amp = 1.15;
      for (let i = 0; i < count; i++) {
        const src = i * from / to;
        const i0 = Math.min(input.length - 1, Math.floor(src));
        const i1 = Math.min(input.length - 1, i0 + 1);
        const t = src - i0;
        let s = (input[i0] * (1 - t) + input[i1] * t) * amp;
        if (s > 1) s = 1; else if (s < -1) s = -1;
        pcm[i] = s < 0 ? (s * 32768) : (s * 32767);
      }
      const merged = new Int16Array(micFifo.length + pcm.length);
      merged.set(micFifo);
      merged.set(pcm, micFifo.length);
      micFifo = merged;
      if (!micArmed) {
        if (micFifo.length < 1920) return;
        micArmed = true;
      }
      const frame = 960;
      while (micFifo.length >= frame) {
        const slice = micFifo.subarray(0, frame);
        micFifo = micFifo.subarray(frame);
        const packet = new Uint8Array(slice.byteLength + 1);
        packet[0] = 1;
        packet.set(new Uint8Array(slice.buffer, slice.byteOffset, slice.byteLength), 1);
        ws.send(packet);
      }
    };
  } catch (err) {
    micStream = null;
    const name = err && err.name ? err.name : '';
    if (name === 'NotAllowedError' || name === 'PermissionDeniedError') {
      status.textContent = 'Mic blocked. Tap the lock in the address bar, allow the microphone, then tap Mic again.';
    } else if (name === 'NotFoundError' || name === 'OverconstrainedError') {
      status.textContent = 'This phone has no microphone the browser can use.';
    } else {
      status.textContent = 'Mic did not start. Tap Mic and choose Allow.';
    }
  }
}
ws.onopen = () => status.textContent = micStream ? 'Mic on' : 'Connected';
ws.onclose = () => status.textContent = 'Disconnected';
ws.onmessage = (ev) => {
  if (typeof ev.data === 'string') {
    const msg = JSON.parse(ev.data);
    if (msg.op === 'cfg') {
      pcMic = !!msg.pcMic;
      phoneMic = !!msg.phoneMic;
      invertLook = !!msg.invertLook;
      if (msg.lookSens) lookSens = Number(msg.lookSens);
      if (msg.moveSens) moveSens = Number(msg.moveSens);
      document.getElementById('pcmic').classList.toggle('on', pcMic);
      document.getElementById('mic').classList.toggle('on', phoneMic);
      if (pcMic) unlockAudio();
      if (phoneMic) { wantMic = true; startPhoneMic(); } else stopPhoneMic();
    }
    if (msg.op === 'gyro' && msg.recenter) recenterGyro();
    return;
  }
  unlockAudio();
  const raw = ev.data instanceof ArrayBuffer ? ev.data : (ev.data instanceof Blob ? null : ev.data);
  if (ev.data instanceof Blob) { ev.data.arrayBuffer().then((buf) => { if (!audioReady) { if (queued.length < 4) queued.push(buf); else { queued.shift(); queued.push(buf); } return; } playPcm(buf); }); return; }
  if (!raw) return;
  if (!audioReady || ctx.state === 'suspended') { if (queued.length < 4) queued.push(raw); else { queued.shift(); queued.push(raw); } return; }
  playPcm(raw);
};
function shape(x, y, dead, exp) {
  const mag = Math.hypot(x, y);
  if (mag < dead || mag === 0) return { x: 0, y: 0 };
  const n = Math.min(1, (mag - dead) / (1 - dead));
  const g = Math.pow(n, exp);
  const s = g / mag;
  return { x: x * s, y: y * s };
}
let lxF = 0, lyF = 0, rxF = 0, ryF = 0;
function sendPad() {
  if (ws.readyState !== 1) return;
  let b = 0; bits.forEach((bit) => b |= bit);
  let move = shape(axes.lx, axes.ly, 0.08, 1.08);
  const look = shape(axes.rx, axes.ry, 0.06, 1.15);
  if (tiltOn) { move.x = Math.max(-1, Math.min(1, move.x + (gamma - gyro0g) / 28)); move.y = Math.max(-1, Math.min(1, move.y - (beta - gyro0b) / 28)); }
  lxF = Math.max(-1, Math.min(1, move.x * moveSens));
  lyF = Math.max(-1, Math.min(1, move.y * moveSens));
  rxF = Math.max(-1, Math.min(1, look.x * lookSens));
  ryF = Math.max(-1, Math.min(1, (invertLook ? -look.y : look.y) * lookSens));
  ws.send(JSON.stringify({ op: 'pad', b, lx: lxF, ly: lyF, rx: rxF, ry: ryF, lt: bits.has(256) ? 1 : 0, rt: bits.has(2048) ? 1 : 0 }));
}
setInterval(sendPad, 8);
function sendCfg() { if (ws.readyState === 1) ws.send(JSON.stringify({ op: 'cfg', phoneMic, pcMic })); }
function recenterGyro() {
  gyro0g = gamma;
  gyro0b = beta;
  status.textContent = 'Gyro centered';
}
document.getElementById('padmenu').onclick = () => {
  const dock = document.getElementById('dock');
  dock.classList.toggle('open');
  document.getElementById('padmenu').textContent = dock.classList.contains('open') ? 'Hide' : 'Menu';
};
document.getElementById('tilt').onclick = async () => {
  tiltOn = !tiltOn; document.getElementById('tilt').classList.toggle('on', tiltOn);
  if (tiltOn && typeof DeviceOrientationEvent !== 'undefined' && DeviceOrientationEvent.requestPermission) {
    try { await DeviceOrientationEvent.requestPermission(); } catch (e) {}
  }
  if (tiltOn) recenterGyro();
};
document.getElementById('recenter').onclick = () => recenterGyro();
window.addEventListener('deviceorientation', (e) => { gamma = e.gamma || 0; beta = e.beta || 0; });
document.getElementById('mic').onclick = async () => {
  phoneMic = !phoneMic; document.getElementById('mic').classList.toggle('on', phoneMic); sendCfg();
  if (!phoneMic) { stopPhoneMic(); return; }
  await startPhoneMic();
};
if (new URLSearchParams(location.search).get('mic') === '1') {
  phoneMic = true;
  document.getElementById('mic').classList.add('on');
  status.textContent = 'Tap Mic, then Allow';
}
document.getElementById('pcmic').onclick = () => {
  pcMic = !pcMic;
  document.getElementById('pcmic').classList.toggle('on', pcMic);
  if (pcMic) unlockAudio();
  sendCfg();
};
const heldBits = new Map();
document.querySelectorAll('button[data-bit]').forEach((btn) => {
  const bit = Number(btn.dataset.bit);
  btn.addEventListener('pointerdown', (e) => {
    if (e.pointerType === 'mouse' && e.button !== 0) return;
    e.preventDefault();
    bits.add(bit);
    btn.classList.add('on');
    heldBits.set(e.pointerId, bit);
    try { btn.setPointerCapture(e.pointerId); } catch (err) {}
  });
});
function releaseBit(e) {
  const bit = heldBits.get(e.pointerId);
  if (bit == null) return;
  heldBits.delete(e.pointerId);
  let still = false;
  heldBits.forEach((value) => { if (value === bit) still = true; });
  if (still) return;
  bits.delete(bit);
  document.querySelectorAll('button[data-bit]').forEach((btn) => {
    if (Number(btn.dataset.bit) === bit) btn.classList.remove('on');
  });
}
window.addEventListener('pointerup', releaseBit);
window.addEventListener('pointercancel', releaseBit);
document.addEventListener('contextmenu', (e) => e.preventDefault());
document.addEventListener('selectstart', (e) => e.preventDefault());
['gesturestart','gesturechange','gestureend'].forEach((t) => document.addEventListener(t, (e) => e.preventDefault()));
document.addEventListener('dblclick', (e) => e.preventDefault());
let lastTapEnd = 0;
document.addEventListener('touchend', (e) => {
  const now = Date.now();
  if (now - lastTapEnd < 400) e.preventDefault();
  lastTapEnd = now;
}, { passive: false });
document.addEventListener('touchmove', (e) => {
  if (e.touches && e.touches.length > 1) e.preventDefault();
}, { passive: false });
const viewportMeta = document.querySelector('meta[name="viewport"]');
const viewportBase = 'width=device-width, initial-scale=1, minimum-scale=1, maximum-scale=1, user-scalable=no, viewport-fit=cover';
function lockScale() {
  if (!viewportMeta || !window.visualViewport || window.visualViewport.scale === 1) return;
  viewportMeta.setAttribute('content', 'width=device-width, initial-scale=1.01, maximum-scale=1, user-scalable=no, viewport-fit=cover');
  setTimeout(() => viewportMeta.setAttribute('content', viewportBase), 40);
}
if (window.visualViewport) {
  window.visualViewport.addEventListener('resize', lockScale);
  window.visualViewport.addEventListener('scroll', lockScale);
}
document.addEventListener('pointerdown', () => {
  unlockAudio();
  if (phoneMic || wantMic) startPhoneMic();
});
function bindStick(id, xk, yk, invertY, reach, clickBit) {
  const el = document.getElementById(id), knob = el.querySelector('.knob');
  let origin = null, pointer = null, lastTap = 0, clicked = false;
  const move = (e) => {
    if (pointer !== e.pointerId || !origin) return;
    const radius = el.getBoundingClientRect().width * reach;
    let dx = e.clientX - origin.x, dy = e.clientY - origin.y;
    const dist = Math.hypot(dx, dy) || 1;
    if (dist > radius) { dx *= radius / dist; dy *= radius / dist; }
    knob.style.transform = 'translate(' + dx + 'px,' + dy + 'px)';
    axes[xk] = dx / radius;
    axes[yk] = (invertY ? -dy : dy) / radius;
  };
  const end = (e) => {
    if (pointer == null || (e && e.pointerId !== pointer)) return;
    pointer = null;
    origin = null;
    knob.style.transform = '';
    axes[xk] = 0; axes[yk] = 0;
    if (xk === 'lx') { lxF = 0; lyF = 0; }
    else { rxF = 0; ryF = 0; }
  };
  el.addEventListener('pointerdown', (e) => {
    if (e.pointerType === 'mouse' && e.button !== 0) return;
    e.preventDefault();
    const now = Date.now();
    if (clickBit && now - lastTap < 280) {
      clicked = !clicked;
      el.classList.toggle('clicked', clicked);
      if (clicked) bits.add(clickBit); else bits.delete(clickBit);
    }
    lastTap = now;
    pointer = e.pointerId;
    origin = { x: e.clientX, y: e.clientY };
    try { el.setPointerCapture(e.pointerId); } catch (err) {}
    axes[xk] = 0; axes[yk] = 0;
  });
  window.addEventListener('pointermove', move);
  window.addEventListener('pointerup', end);
  window.addEventListener('pointercancel', end);
}
bindStick('ls', 'lx', 'ly', true, 0.40, 16384);
bindStick('rs', 'rx', 'ry', false, 0.38, 32768);
(function () {
  const android = /Android/i.test(navigator.userAgent) && location.hash !== '#web' && !/trycloudflare\.com$/i.test(location.hostname);
  if (!android) { connectPad(); return; }
  const deep = 'phonepad://connect?host=' + encodeURIComponent(location.hostname) + '&port=' + encodeURIComponent(location.port || '8080');
  let left = false;
  document.addEventListener('visibilitychange', () => { if (document.hidden) left = true; });
  window.addEventListener('pagehide', () => { left = true; });
  setTimeout(() => { location.href = deep; }, 30);
  setTimeout(() => { if (!left && !document.hidden) connectPad(); }, 1000);
})();
</script>
</body></html>
''';
