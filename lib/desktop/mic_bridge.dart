import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Gives the phone a publicly trusted HTTPS address for the microphone.
/// The first QR code can stay on the local network; Mic then moves to this link.
class MicBridge {
  Process? _tunnel;
  String origin = '';
  String lastError = '';
  int localPort = 0;
  Future<void>? _starting;

  Future<void> start({int? targetPort}) {
    if (targetPort != null) localPort = targetPort;
    return _starting ??= _open();
  }

  Future<void> close() async {
    _tunnel?.kill();
    _tunnel = null;
    origin = '';
    lastError = '';
    _starting = null;
    try {
      await Process.run('taskkill', ['/IM', 'cloudflared.exe', '/F']);
    } catch (_) {}
  }

  Future<void> _open() async {
    if (origin.isNotEmpty) return;
    lastError = '';
    final root = Platform.environment['LOCALAPPDATA'] ?? Directory.systemTemp.path;
    final dir = Directory('$root\\PhonePad');
    dir.createSync(recursive: true);
    final port = localPort == 0 ? 8080 : localPort;
    final exe = File('${dir.path}\\cloudflared.exe');
    if (!exe.existsSync() || exe.lengthSync() < 5000000) {
      try {
        await _download(
          'https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-windows-amd64.exe',
          exe,
        );
      } catch (error) {
        lastError = 'Could not download the microphone helper. $error';
        return;
      }
    }
    if (!exe.existsSync()) {
      lastError = 'The microphone helper is missing.';
      return;
    }
    try {
      await Process.run('taskkill', ['/IM', 'cloudflared.exe', '/F']);
    } catch (_) {}
    try {
      _tunnel = await Process.start(
        exe.path,
        ['tunnel', '--url', 'http://127.0.0.1:$port', '--no-autoupdate'],
        mode: ProcessStartMode.normal,
      );
    } catch (error) {
      lastError = 'Could not start the microphone helper. $error';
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
    tunnel.exitCode.then((code) {
      if (origin.isEmpty) lastError = 'The microphone helper stopped ($code).';
    });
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
