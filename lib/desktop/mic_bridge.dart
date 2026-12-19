import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Serves the phone mic page on a publicly trusted address.
/// The controller itself stays on the local network, so the phone never
/// has to open a certificate warning.
class MicBridge {
  HttpServer? _server;
  Process? _tunnel;
  String origin = '';
  Future<void>? _starting;

  Future<void> start() {
    return _starting ??= _open();
  }

  Future<void> close() async {
    _tunnel?.kill();
    _tunnel = null;
    await _server?.close(force: true);
    _server = null;
    origin = '';
    _starting = null;
  }

  Future<void> _open() async {
    if (origin.isNotEmpty) return;
    final root = Platform.environment['LOCALAPPDATA'] ?? Directory.systemTemp.path;
    final dir = Directory('$root\\PhonePad');
    dir.createSync(recursive: true);
    try {
      _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 8791);
    } on SocketException {
      try {
        _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      } on SocketException {
        return;
      }
    }
    final server = _server;
    if (server == null) return;
    server.listen(_serve);
    final exe = File('${dir.path}\\cloudflared.exe');
    if (!exe.existsSync() || exe.lengthSync() < 5000000) {
      try {
        await _download(
          'https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-windows-amd64.exe',
          exe,
        );
      } catch (_) {
        return;
      }
    }
    if (!exe.existsSync()) return;
    try {
      _tunnel = await Process.start(
        exe.path,
        ['tunnel', '--url', 'http://127.0.0.1:${server.port}', '--no-autoupdate'],
        mode: ProcessStartMode.normal,
      );
    } catch (_) {
      return;
    }
    final tunnel = _tunnel;
    if (tunnel == null) return;
    void take(String line) {
      final match = RegExp(r'https://[a-z0-9-]+\.trycloudflare\.com').firstMatch(line);
      if (match != null) origin = match.group(0)!;
    }
    tunnel.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen(take);
    tunnel.stderr.transform(utf8.decoder).transform(const LineSplitter()).listen(take);
  }

  Future<void> _serve(HttpRequest request) async {
    if (request.uri.path != '/' && request.uri.path != '/mic.html') {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }
    request.response.headers.contentType = ContentType('text', 'html', charset: 'utf-8');
    request.response.headers.set('Cache-Control', 'no-store');
    request.response.write(_page);
    await request.response.close();
  }

  static Future<void> _download(String url, File dest) async {
    dest.parent.createSync(recursive: true);
    final client = HttpClient();
    try {
      final req = await client.getUrl(Uri.parse(url));
      req.headers.set('user-agent', 'PhonePad/1.0');
      final res = await req.close().timeout(const Duration(seconds: 90));
      if (res.statusCode != 200) {
        throw StateError('Download failed (${res.statusCode})');
      }
      final bytes = await res.fold<List<int>>(<int>[], (previous, chunk) => previous..addAll(chunk));
      dest.writeAsBytesSync(bytes);
    } finally {
      client.close(force: true);
    }
  }
}

const String _page = r'''
<!DOCTYPE html>
<html><head><meta charset="utf-8"><title>Mic</title>
<link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Material+Symbols+Outlined:opsz,wght,FILL,GRAD@24,500,0,0">
<style>
  html, body { margin: 0; height: 100%; background: transparent; }
  button { width: 100%; height: 100%; border: 1px solid #3c424c; border-radius: 999px; background: #1c1f26; color: #9aa1ad; padding: 0; }
  button.on { background: #ececec; color: #111; border-color: #d8d8de; }
  .material-symbols-outlined { font-size: 16px; line-height: 1; pointer-events: none; }
</style></head>
<body>
<button id="b" aria-label="Mic"><span class="material-symbols-outlined">mic</span></button>
<script>
const parentOrigin = new URLSearchParams(location.search).get('parent') || '*';
let stream = null, ctx = null, node = null, on = false, fifo = new Int16Array(0), armed = false;
function post(msg, transfer) { parent.postMessage(msg, parentOrigin, transfer || []); }
function stop() {
  on = false;
  document.getElementById('b').classList.remove('on');
  node && node.disconnect();
  stream && stream.getTracks().forEach((t) => t.stop());
  node = null; stream = null; fifo = new Int16Array(0); armed = false;
}
document.getElementById('b').onclick = async () => {
  if (on) { stop(); post({op:'mic', on:false}); return; }
  try {
    stream = await navigator.mediaDevices.getUserMedia({audio:{echoCancellation:false, autoGainControl:false, noiseSuppression:false, channelCount:1}});
  } catch (err) {
    post({op:'mic', on:false, error:(err && err.name) || 'denied'});
    return;
  }
  ctx = new AudioContext();
  if (ctx.state === 'suspended') await ctx.resume();
  const source = ctx.createMediaStreamSource(stream);
  node = ctx.createScriptProcessor(1024, 1, 1);
  const gain = ctx.createGain();
  gain.gain.value = 0;
  source.connect(node);
  node.connect(gain);
  gain.connect(ctx.destination);
  on = true;
  document.getElementById('b').classList.add('on');
  post({op:'mic', on:true});
  node.onaudioprocess = (e) => {
    if (!on) return;
    const input = e.inputBuffer.getChannelData(0);
    const from = ctx.sampleRate, to = 48000;
    const count = Math.max(1, Math.round(input.length * to / from));
    const pcm = new Int16Array(count);
    for (let i = 0; i < count; i++) {
      const src = i * from / to;
      const i0 = Math.min(input.length - 1, Math.floor(src));
      const i1 = Math.min(input.length - 1, i0 + 1);
      let s = input[i0] * (1 - (src - i0)) + input[i1] * (src - i0);
      s *= 1.15;
      if (s > 1) s = 1; else if (s < -1) s = -1;
      pcm[i] = s < 0 ? s * 32768 : s * 32767;
    }
    const merged = new Int16Array(fifo.length + pcm.length);
    merged.set(fifo);
    merged.set(pcm, fifo.length);
    fifo = merged;
    if (!armed) {
      if (fifo.length < 1920) return;
      armed = true;
    }
    while (fifo.length >= 960) {
      const slice = fifo.subarray(0, 960);
      fifo = fifo.subarray(960);
      const copy = new Int16Array(slice);
      post(copy.buffer, [copy.buffer]);
    }
  };
};
window.addEventListener('message', (ev) => {
  if (parentOrigin !== '*' && ev.origin !== parentOrigin) return;
  if (!ev.data || ev.data.op !== 'set') return;
  if (ev.data.on && !on) document.getElementById('b').click();
  if (!ev.data.on && on) { stop(); post({op:'mic', on:false}); }
});
</script>
</body></html>
''';
