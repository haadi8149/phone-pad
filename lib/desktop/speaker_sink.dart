import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart';

import 'vigem_pad.dart';

/// Keeps the real headset/speakers as Windows output and unsticks apps
/// that were pinned to VB-Cable. PC audio is copied to the phone with
/// WASAPI loopback instead of stealing the default device.
class PhoneSpeakers {
  static const _cableUrl =
      'https://download.vb-audio.com/Download_CABLE/VBCABLE_Driver_Pack45.zip';
  static const _svvUrl =
      'https://www.nirsoft.net/utils/soundvolumeview-x64.zip';

  static Directory get _dir => DriverSetup.folder;
  static File get _prev => File('${_dir.path}\\prev_playback.txt');
  static File get _svv => File('${_dir.path}\\SoundVolumeView.exe');

  static bool get installed {
    final names = playbackNames();
    return names.any((n) => n.toLowerCase().contains('cable'));
  }

  static List<String> playbackNames() {
    final caps = calloc<WAVEOUTCAPS>();
    final names = <String>[];
    final n = waveOutGetNumDevs();
    for (var i = 0; i < n; i++) {
      if (waveOutGetDevCaps(i, caps, sizeOf<WAVEOUTCAPS>()) == 0) {
        names.add(caps.ref.szPname);
      }
    }
    calloc.free(caps);
    return names;
  }

  static Future<List<String>> listOutputs() async {
    final names = <String>[];
    void add(String name) {
      final trimmed = name.trim();
      if (trimmed.isEmpty) return;
      final lower = trimmed.toLowerCase();
      if (lower.contains('16ch')) return;
      if (lower.contains('cable input') || lower.contains('cable output') || lower.contains('vb-audio')) return;
      if (names.any((n) => n.toLowerCase() == lower)) return;
      names.add(trimmed);
    }

    for (final name in _wasapiOutputs()) {
      add(name);
    }

    try {
      await _ensureSvv();
      final csv = File('${_dir.path}\\playback.csv');
      await _svvCmd(['/scomma', csv.path]);
      if (csv.existsSync()) {
        for (final line in const LineSplitter().convert(csv.readAsStringSync()).skip(1)) {
          final cols = _csv(line);
          if (cols.length < 3) continue;
          final type = cols[1].toLowerCase();
          final dir = cols[2].toLowerCase();
          if (type.contains('application') || type.contains('subunit')) continue;
          if (dir.contains('capture') && !dir.contains('render') && !dir.contains('playback')) continue;
          add(cols[0]);
          if (cols.length > 3) add(cols[3]);
        }
      }
    } catch (_) {}

    for (final name in playbackNames()) {
      add(name);
    }

    names.sort((a, b) => _outputRank(a).compareTo(_outputRank(b)));
    return names;
  }

  static int _outputRank(String name) {
    final lower = name.toLowerCase();
    if (lower.contains('headphone') || lower.contains('headset') || lower.contains('earphone') || lower.contains('buds')) {
      return 0;
    }
    if (lower.contains('speaker')) return 1;
    return 2;
  }

  static List<String> _wasapiOutputs() {
    final names = <String>[];
    try {
      CoInitializeEx(COINIT_APARTMENTTHREADED);
    } catch (_) {}
    try {
      final enumerator = createInstance<IMMDeviceEnumerator>(MMDeviceEnumerator);
      final collection = enumerator.enumAudioEndpoints(
        eRender,
        DEVICE_STATE(DEVICE_STATE_ACTIVE | DEVICE_STATE_UNPLUGGED | DEVICE_STATE_DISABLED),
      );
      if (collection == null) {
        enumerator.release();
        return names;
      }
      final key = calloc<PROPERTYKEY>();
      key.ref.fmtid = PKEY_Device_FriendlyName.fmtid;
      key.ref.pid = PKEY_Device_FriendlyName.pid;
      final count = collection.getCount();
      for (var i = 0; i < count; i++) {
        final device = collection.item(i);
        if (device == null) continue;
        try {
          final store = device.openPropertyStore(STGM_READ);
          if (store == null) continue;
          try {
            final pv = store.getValue(key);
            try {
              final value = pv.ref.pwszVal;
              if (value.address == 0) continue;
              final name = value.toDartString();
              if (name.isNotEmpty) names.add(name);
            } finally {
              PropVariantClear(pv);
              free(pv);
            }
          } finally {
            store.release();
          }
        } catch (_) {
        } finally {
          device.release();
        }
      }
      free(key);
      collection.release();
      enumerator.release();
    } catch (_) {}
    return names;
  }

  static bool isMonitor(String name) {
    final lower = name.toLowerCase();
    return lower.contains('nvidia') ||
        lower.contains('hdmi') ||
        lower.contains('display') ||
        lower.contains('monitor') ||
        lower.contains('phl');
  }

  static bool isVirtual(String name) {
    final lower = name.toLowerCase();
    return lower.contains('cable') || lower.contains('vb-audio') || lower.contains('16ch');
  }

  static String pickDefault(List<String> names) {
    for (final name in names) {
      if (isMonitor(name) || isVirtual(name)) continue;
      final lower = name.toLowerCase();
      if (lower.contains('headphone') || lower.contains('headset') || lower.contains('earphone') || lower.contains('buds')) {
        return name;
      }
    }
    for (final name in names) {
      if (isMonitor(name) || isVirtual(name)) continue;
      if (name.toLowerCase().contains('speaker')) return name;
    }
    for (final name in names) {
      if (!isMonitor(name) && !isVirtual(name)) return name;
    }
    return names.isEmpty ? 'Speakers' : names.first;
  }

  static Future<String?> _commandId(String wanted) async {
    final csv = File('${_dir.path}\\playback.csv');
    await _svvCmd(['/scomma', csv.path]);
    if (!csv.existsSync()) return wanted;
    final want = wanted.toLowerCase();
    String? best;
    var bestScore = -1;
    for (final line in const LineSplitter().convert(csv.readAsStringSync()).skip(1)) {
      final cols = _csv(line);
      if (cols.length < 19) continue;
      if (!cols[1].toLowerCase().contains('device')) continue;
      if (!cols[2].toLowerCase().contains('render')) continue;
      final name = cols[0];
      final device = cols[3];
      final id = cols[18];
      final blob = '$name $device $id'.toLowerCase();
      if (blob.contains('16ch') && !want.contains('16ch')) continue;
      if (isVirtual(blob) && !want.contains('cable')) continue;
      var score = 0;
      if (id.toLowerCase() == want || name.toLowerCase() == want) score = 100;
      else if (want.contains(name.toLowerCase()) && want.contains(device.toLowerCase())) score = 90;
      else if (blob.contains(want) || want.contains(name.toLowerCase())) score = 50;
      if (isMonitor(blob) && !isMonitor(want)) score -= 40;
      if (score > bestScore) {
        bestScore = score;
        best = id.isNotEmpty ? id : name;
      }
    }
    return best ?? wanted;
  }

  static Future<Set<String>> _appExes() async {
    final apps = <String>{
      'firefox.exe',
      'chrome.exe',
      'msedge.exe',
      'msedgewebview2.exe',
      'brave.exe',
      'opera.exe',
      'spotify.exe',
      'discord.exe',
      'steam.exe',
      'steamwebhelper.exe',
      'phone_pad.exe',
    };
    final csv = File('${_dir.path}\\playback.csv');
    if (!csv.existsSync()) return apps;
    for (final line in const LineSplitter().convert(csv.readAsStringSync()).skip(1)) {
      final cols = _csv(line);
      if (cols.length < 20) continue;
      if (!cols[1].toLowerCase().contains('application')) continue;
      final exe = cols[19].split(RegExp(r'[\\/]')).last;
      if (exe.toLowerCase().endsWith('.exe')) apps.add(exe);
    }
    return apps;
  }

  static Future<void> _pin(String id) async {
    // Never steal Windows playback. Pinning defaults is what kept killing the headset.
  }

  static Future<List<String>> _physicalRenderIds() async {
    final csv = File('${_dir.path}\\playback.csv');
    await _svvCmd(['/scomma', csv.path]);
    final ids = <String>[];
    if (!csv.existsSync()) return ids;
    for (final line in const LineSplitter().convert(csv.readAsStringSync()).skip(1)) {
      final cols = _csv(line);
      if (cols.length < 19) continue;
      if (!cols[1].toLowerCase().contains('device')) continue;
      if (!cols[2].toLowerCase().contains('render')) continue;
      final id = cols[18];
      if (id.isEmpty || isVirtual(id) || isVirtual(cols[0])) continue;
      if (!ids.contains(id)) ids.add(id);
    }
    return ids;
  }

  static int _micRank(String blob) {
    final s = blob.toLowerCase();
    if (isVirtual(s) || s.contains('stereo mix') || s.contains('what u hear') || s.contains('cable')) return -1;
    if (s.contains('headset') || s.contains('headphone') || s.contains('earphone') || s.contains('buds')) return 0;
    if (s.contains('microphone') || s.contains('mic')) return 1;
    return 2;
  }

  static Future<String?> _captureId({required bool phoneMic}) async {
    if (phoneMic) return null;
    final csv = File('${_dir.path}\\playback.csv');
    await _svvCmd(['/scomma', csv.path]);
    String? best;
    var bestScore = 99;
    void consider(String name, [String device = '', String id = '']) {
      final blob = '$name $device $id';
      final rank = _micRank(blob);
      if (rank < 0) return;
      if (rank < bestScore) {
        bestScore = rank;
        best = id.isNotEmpty ? id : name;
      }
    }

    if (csv.existsSync()) {
      for (final line in const LineSplitter().convert(csv.readAsStringSync()).skip(1)) {
        final cols = _csv(line);
        if (cols.length < 19) continue;
        if (!cols[1].toLowerCase().contains('device')) continue;
        if (!cols[2].toLowerCase().contains('capture')) continue;
        consider(cols[0], cols[3], cols[18]);
      }
    }
    for (final name in _wasapiCaptures()) {
      consider(name);
    }
    for (final name in captureNames()) {
      consider(name);
    }
    return best;
  }

  static List<String> _wasapiCaptures() {
    final names = <String>[];
    try {
      CoInitializeEx(COINIT_APARTMENTTHREADED);
    } catch (_) {}
    try {
      final enumerator = createInstance<IMMDeviceEnumerator>(MMDeviceEnumerator);
      final collection = enumerator.enumAudioEndpoints(
        eCapture,
        DEVICE_STATE(DEVICE_STATE_ACTIVE | DEVICE_STATE_UNPLUGGED | DEVICE_STATE_DISABLED),
      );
      if (collection == null) {
        enumerator.release();
        return names;
      }
      final key = calloc<PROPERTYKEY>();
      key.ref.fmtid = PKEY_Device_FriendlyName.fmtid;
      key.ref.pid = PKEY_Device_FriendlyName.pid;
      final count = collection.getCount();
      for (var i = 0; i < count; i++) {
        final device = collection.item(i);
        if (device == null) continue;
        try {
          final store = device.openPropertyStore(STGM_READ);
          if (store == null) continue;
          try {
            final pv = store.getValue(key);
            try {
              final value = pv.ref.pwszVal;
              if (value.address == 0) continue;
              final name = value.toDartString();
              if (name.isNotEmpty) names.add(name);
            } finally {
              PropVariantClear(pv);
              free(pv);
            }
          } finally {
            store.release();
          }
        } catch (_) {
        } finally {
          device.release();
        }
      }
      free(key);
      collection.release();
      enumerator.release();
    } catch (_) {}
    return names;
  }

  static Future<void> setCapture({required bool phoneMic}) async {
    if (!Platform.isWindows) return;
    if (phoneMic) {
      await useCableAsMic();
    } else {
      await restoreCapture();
    }
  }

  /// Phone voice is played into CABLE Input so Windows apps record it
  /// from CABLE Output. Playback on the headset is not changed.
  static Future<void> useCableAsMic() async {
    if (!Platform.isWindows) return;
    await _ensureSvv();
    for (final name in const [
      'CABLE Input',
      'CABLE Input (VB-Audio Virtual Cable)',
    ]) {
      await _svvCmd(['/Enable', name]);
      await _svvCmd(['/Unmute', name]);
      await _svvCmd(['/SetVolume', name, '100']);
    }
    for (final name in const [
      'CABLE Output',
      'CABLE Output (VB-Audio Virtual Cable)',
      'VB-Audio Virtual Cable\\Device\\CABLE Output\\Capture',
    ]) {
      await _svvCmd(['/Enable', name]);
      await _svvCmd(['/Unmute', name]);
    }
    await _svvCmd(['/SetDefault', 'VB-Audio Virtual Cable\\Device\\CABLE Output\\Capture', 'all']);
    for (final exe in const [
      'SoundRec.exe',
      'VoiceRecorder.exe',
      'ApplicationFrameHost.exe',
      'Discord.exe',
      'chrome.exe',
      'msedge.exe',
      'firefox.exe',
      'WhatsApp.exe',
    ]) {
      await _svvCmd(['/SetAppDefault', 'VB-Audio Virtual Cable\\Device\\CABLE Output\\Capture', 'all', exe]);
    }
  }

  static Future<void> setOutput(String device, {bool phoneOnly = false}) async {
    // Leave Windows Sound alone. Phone Pad plays through WAVE_MAPPER.
  }

  static Future<void> restoreCapture() async {
    if (!Platform.isWindows) return;
    await _ensureSvv();
    for (final name in const [
      'Microphone',
      'Headset Microphone',
      'Headset',
      'Internal Microphone',
      'External Microphone',
      'CABLE Output',
      'CABLE Output (VB-Audio Virtual Cable)',
      'VB-Audio Virtual Cable\\Device\\CABLE Output\\Capture',
      'High Definition Audio Device\\Device\\Microphone\\Capture',
    ]) {
      await _svvCmd(['/Enable', name]);
      await _svvCmd(['/Unmute', name]);
    }
    for (final name in const [
      'Microphone',
      'Headset Microphone',
      'Internal Microphone',
      'High Definition Audio Device\\Device\\Microphone\\Capture',
    ]) {
      await _svvCmd(['/SetDefault', name, 'all']);
    }
  }

  static Future<void> _unmutePhysical() async {}

  static Future<void> restoreWindowsAudio({String preferredPlayback = ''}) async {
    await restoreCapture();
  }

  static List<String> captureNames() {
    final caps = calloc<WAVEINCAPS>();
    final names = <String>[];
    final n = waveInGetNumDevs();
    for (var i = 0; i < n; i++) {
      if (waveInGetDevCaps(i, caps, sizeOf<WAVEINCAPS>()) == 0) {
        names.add(caps.ref.szPname);
      }
    }
    calloc.free(caps);
    return names;
  }

  static Future<void> ensureInstalled() async {
    await _dir.create(recursive: true);
    await _ensureSvv();
    if (installed) return;
    final zip = File('${_dir.path}\\vbcable.zip');
    if (!zip.existsSync() || zip.lengthSync() < 20000) {
      try {
        await _download(_cableUrl, zip);
      } catch (_) {
        await _download(
          'https://download.vb-audio.com/Download_CABLE/VBCABLE_Driver_Pack43.zip',
          zip,
        );
      }
    }
    final dest = Directory('${_dir.path}\\vbcable');
    dest.createSync(recursive: true);
    _unzip(zip, dest);
    final inf = File('${dest.path}\\vbMmeCable64_win10.inf');
    if (inf.existsSync()) {
      await Process.run('powershell', [
        '-NoProfile',
        '-ExecutionPolicy',
        'Bypass',
        '-Command',
        'Start-Process pnputil.exe -ArgumentList \'/add-driver "${inf.path.replaceAll('\\', '/')}" /install\' -Verb RunAs -Wait',
      ]);
    }
    if (!installed) {
      File? setup;
      for (final file in dest.listSync(recursive: true).whereType<File>()) {
        final name = file.path.split(RegExp(r'[\\/]')).last.toLowerCase();
        if (name.contains('setup') && name.contains('x64') && name.endsWith('.exe')) {
          setup = file;
          break;
        }
      }
      if (setup != null) {
        final exe = setup.path.replaceAll("'", "''");
        final cwd = setup.parent.path.replaceAll("'", "''");
        await Process.run('powershell', [
          '-NoProfile',
          '-ExecutionPolicy',
          'Bypass',
          '-Command',
          "Start-Process -FilePath '$exe' -WorkingDirectory '$cwd' -Verb RunAs -Wait",
        ]);
      }
    }
    for (var i = 0; i < 40; i++) {
      await Future<void>.delayed(const Duration(seconds: 2));
      if (installed) return;
    }
    throw Exception(
      'Allow the Windows prompt to install VB-Cable, then turn this switch on again. '
      'Windows may ask to restart.',
    );
  }

  static Future<void> routeToPhone() => restoreHeadset();

  static Future<void> primeCable() async {
    await useCableAsMic();
  }

  static Future<void> restoreHeadset() => restoreWindowsAudio();

  static Future<void> restore() => restoreWindowsAudio();

  static Future<void> _ensureSvv() async {
    if (_svv.existsSync() && _svv.lengthSync() > 50000) return;
    final zip = File('${_dir.path}\\svv.zip');
    await _download(_svvUrl, zip);
    _unzip(zip, _dir);
  }

  static Future<void> _svvCmd(List<String> args) async {
    await Process.run(_svv.path, args, runInShell: false);
  }

  static Future<void> _download(String url, File dest) async {
    dest.parent.createSync(recursive: true);
    final client = HttpClient();
    try {
      final req = await client.getUrl(Uri.parse(url));
      req.headers.set('user-agent', 'PhonePad/1.0');
      final res = await req.close().timeout(const Duration(seconds: 90));
      if (res.statusCode != 200) {
        throw Exception('Download failed (${res.statusCode})');
      }
      final bytes = await res.fold<List<int>>(<int>[], (p, c) => p..addAll(c));
      dest.writeAsBytesSync(bytes);
    } finally {
      client.close(force: true);
    }
  }

  static void _unzip(File zip, Directory dest) {
    dest.createSync(recursive: true);
    final archive = ZipDecoder().decodeBytes(zip.readAsBytesSync());
    for (final item in archive) {
      final name = item.name.replaceAll('/', '\\');
      if (name.contains('..')) continue;
      final out = File('${dest.path}\\$name');
      if (item.isFile) {
        out.parent.createSync(recursive: true);
        out.writeAsBytesSync(item.content);
      }
    }
  }

  static List<String> _csv(String line) {
    final out = <String>[];
    var cur = StringBuffer();
    var q = false;
    for (var i = 0; i < line.length; i++) {
      final c = line[i];
      if (c == '"') {
        q = !q;
      } else if (c == ',' && !q) {
        out.add(cur.toString());
        cur = StringBuffer();
      } else {
        cur.write(c);
      }
    }
    out.add(cur.toString());
    return out;
  }
}
