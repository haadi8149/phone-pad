import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart';

import 'vigem_pad.dart';

/// Keep both copies PC audio to the phone and leaves Windows playback alone.
/// Phone only sends playback to the virtual cable, then restores the saved
/// Windows devices when the feature turns off.
class PhoneSpeakers {
  static const _cableUrl =
      'https://download.vb-audio.com/Download_CABLE/VBCABLE_Driver_Pack45.zip';
  static const _svvUrl =
      'https://www.nirsoft.net/utils/soundvolumeview-x64.zip';

  static Directory get _dir => DriverSetup.folder;
  static File get _prev => File('${_dir.path}\\prev_playback.txt');
  static File get _routed => File('${_dir.path}\\mic_routed.txt');

  static bool get micWasRerouted => _routed.existsSync();
  static File get _svv => File('${_dir.path}\\SoundVolumeView.exe');

  static bool _isCable(String name) {
    final lower = name.toLowerCase();
    return lower.contains('cable') || lower.contains('vb-audio');
  }

  static String deviceBlob(Map<String, String> row) {
    return '${row['Name'] ?? ''} ${row['Device Name'] ?? ''} ${row['Command-Line Friendly ID'] ?? ''} ${row['Item ID'] ?? ''}';
  }

  static bool isCableRow(Map<String, String> row) => _isCable(deviceBlob(row));

  static bool isStereoCableRender(Map<String, String> row) {
    if ((row['Direction'] ?? '') != 'Render') return false;
    if (!isCableRow(row)) return false;
    final blob = deviceBlob(row).toLowerCase();
    return !blob.contains('16ch') && !blob.contains('16 ch');
  }

  static bool get installed {
    if (playbackNames().any(_isCable) || captureNames().any(_isCable)) return true;
    return _knownReady;
  }

  static bool _knownReady = false;

  /// True when Windows has a working VB-Cable endpoint, not merely a broken device.
  static Future<bool> endpointReady() async {
    if (playbackNames().any(_isCable) || captureNames().any(_isCable)) {
      _knownReady = true;
      return true;
    }
    if (!Platform.isWindows) return false;
    await Process.run('sc', ['start', 'VBAudioVACMME']);
    if (playbackNames().any(_isCable) || captureNames().any(_isCable)) {
      _knownReady = true;
      return true;
    }
    final result = await Process.run('powershell', [
      '-NoProfile',
      '-Command',
      "(Get-PnpDevice -ErrorAction SilentlyContinue | Where-Object { \$_.FriendlyName -match 'VB-Audio|CABLE Input|CABLE Output' -and \$_.Status -eq 'OK' } | Measure-Object).Count",
    ]);
    final count = int.tryParse('${result.stdout}'.trim()) ?? 0;
    if (count > 0) {
      _knownReady = true;
      return true;
    }
    final detected = await DriverSetup.runHelper('detect-audio');
    _knownReady = detected == 'ok';
    return _knownReady;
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
          final blob = '${cols[0]} ${cols.length > 3 ? cols[3] : ''}';
          if (_isCable(blob) || isVirtual(blob)) continue;
          add(cols[0]);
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
      final count = collection.getCount();
      for (var i = 0; i < count; i++) {
        final device = collection.item(i);
        if (device == null) continue;
        try {
          final blob = _endpointBlob(device);
          if (blob.isEmpty || isVirtual(blob) || _isCable(blob)) continue;
          final name = _endpointProp(device, PKEY_Device_FriendlyName);
          if (name.isNotEmpty) names.add(name);
        } catch (_) {
        } finally {
          device.release();
        }
      }
      collection.release();
      enumerator.release();
    } catch (_) {}
    return names;
  }

  static String _endpointProp(IMMDevice device, PROPERTYKEY pkey) {
    try {
      final store = device.openPropertyStore(STGM_READ);
      if (store == null) return '';
      try {
        final key = calloc<PROPERTYKEY>();
        key.ref.fmtid = pkey.fmtid;
        key.ref.pid = pkey.pid;
        final pv = store.getValue(key);
        try {
          final value = pv.ref.pwszVal;
          if (value.address == 0) return '';
          return value.toDartString();
        } finally {
          PropVariantClear(pv);
          free(pv);
          free(key);
        }
      } finally {
        store.release();
      }
    } catch (_) {
      return '';
    }
  }

  static String _endpointBlob(IMMDevice device) {
    return [
      _endpointProp(device, PKEY_Device_FriendlyName),
      _endpointProp(device, PKEY_Device_DeviceDesc),
      _endpointProp(device, PKEY_DeviceInterface_FriendlyName),
    ].where((part) => part.isNotEmpty).join(' ');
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
      final count = collection.getCount();
      for (var i = 0; i < count; i++) {
        final device = collection.item(i);
        if (device == null) continue;
        try {
          final blob = _endpointBlob(device);
          if (blob.isEmpty || isVirtual(blob) || _isCable(blob)) continue;
          final name = _endpointProp(device, PKEY_Device_FriendlyName);
          if (name.isNotEmpty) names.add(name);
        } catch (_) {
        } finally {
          device.release();
        }
      }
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

  /// Phone voice is played into the virtual cable so Windows apps record it
  /// from CABLE Output. Playback on the headset is not changed.
  static Future<void> useCableAsMic() async {
    if (!Platform.isWindows) return;
    await _ensureSvv();
    await _saveCaptureSnapshot();
    final devices = await _devices();
    for (final row in devices) {
      if (!isCableRow(row)) continue;
      final id = row['Item ID'] ?? '';
      if (id.isEmpty) continue;
      await _svvCmd(['/Enable', id]);
      await _svvCmd(['/Unmute', id]);
      if (isStereoCableRender(row)) await _svvCmd(['/SetVolume', id, '100']);
    }
    final capture = devices.cast<Map<String, String>?>().firstWhere(
      (row) => row != null && row['Direction'] == 'Capture' && isCableRow(row),
      orElse: () => null,
    );
    final captureId = capture?['Item ID'] ?? 'VB-Audio Virtual Cable\\Device\\CABLE Output\\Capture';
    await _svvCmd(['/SetDefault', captureId, 'all']);
    try {
      _routed.writeAsStringSync('1');
    } catch (_) {}
    for (final exe in const [
      'SoundRec.exe',
      'VoiceRecorder.exe',
      'ApplicationFrameHost.exe',
      'Discord.exe',
      'DiscordPTB.exe',
      'DiscordCanary.exe',
      'chrome.exe',
      'msedge.exe',
      'firefox.exe',
      'WhatsApp.exe',
    ]) {
      await _svvCmd(['/SetAppDefault', captureId, 'all', exe]);
    }
  }

  static File get _session => File('${_dir.path}\\phone-only.json');
  static File get _capturePrev => File('${_dir.path}\\capture-prev.json');

  static Future<List<Map<String, String>>> _devices() async {
    await _ensureSvv();
    final f = File('${_dir.path}\\session-devices.csv');
    if (f.existsSync()) f.deleteSync();
    await _svvCmd(['/scomma', f.path]);
    for (var i = 0; i < 20 && (!f.existsSync() || f.lengthSync() < 20); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    if (!f.existsSync()) throw StateError('Cannot verify Windows playback devices');
    final lines = const LineSplitter().convert(f.readAsStringSync());
    if (lines.isEmpty) throw StateError('Cannot verify Windows playback devices');
    final keys = _csv(lines.first.replaceFirst('\uFEFF', ''));
    if (!keys.contains('Item ID') || !keys.contains('Device State')) {
      throw StateError('Cannot verify Windows playback devices');
    }
    return [
      for (final row in lines.skip(1).map(_csv))
        if (row.length == keys.length) Map<String, String>.fromIterables(keys, row)
    ].where((r) => r['Type'] == 'Device').toList();
  }

  static Future<List<Map<String, String>>> _renders() async {
    return (await _devices()).where((r) => r['Direction'] == 'Render').toList();
  }

  static Map<String, String>? _stereoCable(List<Map<String, String>> renders) {
    for (final row in renders) {
      if (isStereoCableRender(row)) return row;
    }
    return null;
  }

  static Future<void> _saveCaptureSnapshot() async {
    if (_capturePrev.existsSync()) return;
    final captures = (await _devices()).where((r) => r['Direction'] == 'Capture').toList();
    await _capturePrev.writeAsString(jsonEncode(captures), flush: true);
  }

  static const _roles = ['Default', 'Default Multimedia', 'Default Communications'];

  static Future<void> _restoreRoles(List<Map<String, String>> rows, String direction) async {
    for (final row in rows) {
      final id = row['Item ID'] ?? '';
      if (id.isEmpty) continue;
      for (var i = 0; i < _roles.length; i++) {
        if (row[_roles[i]] == direction) await _svvCmd(['/SetDefault', id, '$i']);
      }
    }
  }

  static Future<void> endExclusive() async {
    if (!_session.existsSync()) return;
    final decoded = jsonDecode(_session.readAsStringSync());
    final renders = <Map<String, String>>[];
    if (decoded is List) {
      for (final row in decoded) {
        if (row is Map) renders.add(row.map((key, value) => MapEntry('$key', '$value')));
      }
    } else if (decoded is Map) {
      for (final row in (decoded['renders'] as List? ?? const [])) {
        if (row is Map) renders.add(row.map((key, value) => MapEntry('$key', '$value')));
      }
    }
    for (final row in renders) {
      final id = row['Item ID'] ?? '';
      if (id.isEmpty) continue;
      if ((row['Device State'] ?? '') != 'Disabled') await _svvCmd(['/Enable', id]);
      if ((row['Muted'] ?? 'No') == 'Yes') {
        await _svvCmd(['/Mute', id]);
      } else {
        await _svvCmd(['/Unmute', id]);
      }
    }
    await _restoreRoles(renders, 'Render');
    final restored = await _renders();
    for (final row in renders) {
      final id = row['Item ID'] ?? '';
      if (id.isEmpty) continue;
      if ((row['Device State'] ?? '') == 'Disabled') continue;
      final now = restored.cast<Map<String, String>?>().firstWhere(
        (item) => item?['Item ID'] == id,
        orElse: () => null,
      );
      if (now == null || now['Device State'] == 'Disabled') {
        throw StateError('Could not restore ${row['Name']}');
      }
    }
    final cableStillDefault = restored.any((row) => isStereoCableRender(row) && (row['Default'] ?? '').contains('Render'));
    if (cableStillDefault) {
      await keepPhysicalOutput();
    }
    _session.deleteSync();
    await keepPhysicalOutput();
  }

  static Future<void> startExclusive() async {
    await endExclusive();
    var renders = await _renders();
    var cable = _stereoCable(renders);
    if (cable == null) throw StateError('Enable the VB-Audio virtual cable first');
    final cableId = cable['Item ID'] ?? '';
    if (cableId.isEmpty) throw StateError('Enable the VB-Audio virtual cable first');
    if ((cable['Device State'] ?? '') != 'Active') {
      await _svvCmd(['/Enable', cableId]);
      renders = await _renders();
      cable = _stereoCable(renders);
      if (cable == null || (cable['Device State'] ?? '') != 'Active') {
        throw StateError('Enable the VB-Audio virtual cable first');
      }
    }
    await _session.writeAsString(jsonEncode({'renders': renders}), flush: true);
    try {
      await _svvCmd(['/Unmute', cableId]);
      await _svvCmd(['/SetVolume', cableId, '100']);
      await _svvCmd(['/SetDefault', cableId, 'all']);
      for (final row in renders) {
        if (isCableRow(row)) continue;
        if ((row['Device State'] ?? '') != 'Active') continue;
        final id = row['Item ID'] ?? '';
        if (id.isEmpty) continue;
        await _svvCmd(['/Mute', id]);
      }
      final after = await _renders();
      final nowCable = _stereoCable(after);
      if (nowCable == null || !(nowCable['Default'] ?? '').contains('Render')) {
        throw StateError('Windows did not send playback to the virtual cable');
      }
    } catch (_) {
      await endExclusive();
      rethrow;
    }
  }

  static Future<void> repairWindowsAudio() async {
    if (!Platform.isWindows) return;
    try {
      await endExclusive();
    } catch (_) {}
    try {
      await restoreCapture();
    } catch (_) {}
    try {
      await keepPhysicalOutput();
    } catch (_) {}
  }

  static Future<void> setOutput(String device, {bool phoneOnly = false}) async {
    // Leave Windows Sound alone. Phone Pad plays through WAVE_MAPPER.
  }

  static Future<void> restoreCapture() async {
    if (!Platform.isWindows) return;
    if (!_routed.existsSync() && !_capturePrev.existsSync()) return;
    try {
      if (_routed.existsSync()) _routed.deleteSync();
    } catch (_) {}
    if (!_svv.existsSync()) return;
    if (_capturePrev.existsSync()) {
      try {
        final decoded = jsonDecode(_capturePrev.readAsStringSync());
        final captures = <Map<String, String>>[];
        if (decoded is List) {
          for (final row in decoded) {
            if (row is Map) captures.add(row.map((key, value) => MapEntry('$key', '$value')));
          }
        }
        await _restoreRoles(captures, 'Capture');
        _capturePrev.deleteSync();
        return;
      } catch (_) {}
    }
    final physical = captureNames().where((name) {
      final lower = name.toLowerCase();
      return !lower.contains('cable') && !lower.contains('vb-audio');
    });
    if (physical.isEmpty) return;
    await _svvCmd(['/SetDefault', physical.first, 'all']);
  }

  static Future<void> _unmutePhysical() async {}

  static Future<void> restoreWindowsAudio({String preferredPlayback = ''}) async {
    await endExclusive();
    await restoreCapture();
    await keepPhysicalOutput();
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
    await DriverSetup.startInstalledDrivers();
    if (await endpointReady()) return;
    final started = await DriverSetup.runHelper('audio');
    if (started == 'ok' || await endpointReady()) return;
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
    if (!inf.existsSync()) {
      throw StateError('The audio driver package was incomplete. Try Install again.');
    }
    // pnputil alone only stores the driver. VB-Cable is a virtual device, so
    // Windows never creates CABLE Input / CABLE Output unless something
    // registers that device. The official setup window then only offers
    // Remove. Create the device directly and bind this inf to it.
    final scriptFile = File('${_dir.path}\\install_cable.ps1');
    final resultFile = File('${_dir.path}\\cable_result.txt');
    final logFile = File('${_dir.path}\\cable_log.txt');
    try {
      if (resultFile.existsSync()) resultFile.deleteSync();
    } catch (_) {}
    final infLiteral = inf.path.replaceAll("'", "''");
    final resultLiteral = resultFile.path.replaceAll("'", "''");
    final logLiteral = logFile.path.replaceAll("'", "''");
    await scriptFile.writeAsString(_cableScript(infLiteral, resultLiteral, logLiteral));
    final scriptLiteral = scriptFile.path.replaceAll("'", "''");
    await Process.run('powershell', [
      '-NoProfile',
      '-ExecutionPolicy',
      'Bypass',
      '-Command',
      "Start-Process -FilePath powershell.exe -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-File','$scriptLiteral' -Verb RunAs -Wait",
    ]);
    await keepPhysicalOutput();
    for (var i = 0; i < 12; i++) {
      if (await endpointReady()) return;
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    if (await endpointReady()) return;
    final result = resultFile.existsSync() ? resultFile.readAsStringSync().trim() : '';
    final log = logFile.existsSync() ? logFile.readAsStringSync().trim() : '';
    if (result == 'reboot' || log.contains('detail=reboot')) {
      throw StateError(
        'RESTART: The audio cable is installed, but Windows only starts this kind of driver when the PC starts. '
        'It is a system audio driver, so it cannot turn on while Windows is already running. '
        'Restart once, then open Phone Pad again. The phone microphone will reach Discord and Voice Recorder. Your speakers stay as they are.',
      );
    }
    if (result.isEmpty) {
      throw StateError('Windows asked for permission to install the audio cable, and that window was closed.');
    }
    final detail = RegExp(r'detail=([^\r\n]+)').firstMatch(log)?.group(1) ?? result.replaceFirst('fail', '').trim();
    if (detail.contains('1223') || detail.contains('denied') || detail.endsWith(' 5')) {
      throw StateError('Windows asked for permission to install the audio cable, and it was not approved.');
    }
    if (detail.startsWith('class') || detail.startsWith('list')) {
      throw StateError('Windows could not read the audio driver file. $detail');
    }
    if (detail.startsWith('create') || detail.startsWith('register') || detail.startsWith('hwid') || detail.startsWith('bind') || detail.startsWith('update')) {
      throw StateError('Windows did not create the virtual audio device. $detail');
    }
    throw StateError(detail.isEmpty ? 'The audio cable did not appear in Windows sound devices.' : 'The audio cable did not start. $detail');
  }

  static String _cableScript(String inf, String result, String log) => r'''
$ErrorActionPreference = 'Continue'
$inf = '__INF__'
$result = '__RESULT__'
$log = '__LOG__'
function Write-Log([string]$line) { Add-Content -Path $log -Value $line -ErrorAction SilentlyContinue }
function Test-CableReady {
  $d = @(Get-PnpDevice -ErrorAction SilentlyContinue | Where-Object {
    $_.Status -eq 'OK' -and $_.FriendlyName -match 'VB-Audio Virtual Cable|CABLE Input|CABLE Output'
  })
  return $d.Count -gt 0
}
function Set-Result([string]$value) { Set-Content -Path $result -Value $value -Encoding ascii }
Set-Content -Path $log -Value 'start' -ErrorAction SilentlyContinue
if (Test-CableReady) { Set-Result 'ok'; exit 0 }
Get-PnpDevice -ErrorAction SilentlyContinue | Where-Object {
  $_.Status -ne 'OK' -and ($_.FriendlyName -match 'VB-Audio Virtual Cable' -or $_.InstanceId -match 'VBAudioVACWDM')
} | ForEach-Object { & pnputil.exe /remove-device $_.InstanceId | Out-Null }
& pnputil.exe /add-driver $inf | Out-Null
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class PhonePadCable {
  public static string LastError = "";
  const int DICD_GENERATE_ID = 1;
  const int DIF_REGISTERDEVICE = 0x19;
  const int SPDRP_HARDWAREID = 1;
  const int INSTALLFLAG_FORCE = 1;
  const int INSTALLFLAG_NONINTERACTIVE = 4;
  [StructLayout(LayoutKind.Sequential)]
  public struct SP_DEVINFO_DATA {
    public int cbSize;
    public Guid ClassGuid;
    public int DevInst;
    public IntPtr Reserved;
  }
  [DllImport("setupapi.dll", CharSet = CharSet.Unicode, SetLastError = true)]
  static extern bool SetupDiGetINFClass(string InfName, ref Guid ClassGuid, StringBuilder ClassName, int ClassNameSize, out int RequiredSize);
  [DllImport("setupapi.dll", CharSet = CharSet.Unicode, SetLastError = true)]
  static extern IntPtr SetupDiCreateDeviceInfoList(ref Guid ClassGuid, IntPtr hwndParent);
  [DllImport("setupapi.dll", CharSet = CharSet.Unicode, SetLastError = true)]
  static extern bool SetupDiCreateDeviceInfo(IntPtr DeviceInfoSet, string DeviceName, ref Guid classGuid, string DeviceDescription, IntPtr hwndParent, int CreationFlags, ref SP_DEVINFO_DATA DeviceInfoData);
  [DllImport("setupapi.dll", CharSet = CharSet.Unicode, SetLastError = true)]
  static extern bool SetupDiSetDeviceRegistryProperty(IntPtr DeviceInfoSet, ref SP_DEVINFO_DATA DeviceInfoData, int Property, byte[] PropertyBuffer, int PropertyBufferSize);
  [DllImport("setupapi.dll", SetLastError = true)]
  static extern bool SetupDiCallClassInstaller(uint InstallFunction, IntPtr DeviceInfoSet, ref SP_DEVINFO_DATA DeviceInfoData);
  [DllImport("setupapi.dll", SetLastError = true)]
  static extern bool SetupDiDestroyDeviceInfoList(IntPtr DeviceInfoSet);
  [DllImport("newdev.dll", CharSet = CharSet.Unicode, SetLastError = true)]
  static extern bool UpdateDriverForPlugAndPlayDevices(IntPtr hwndParent, string HardwareId, string FullInfPath, uint InstallFlags, ref bool bRebootRequired);
  public static int Run(string infPath) {
    bool reboot = false;
    uint flags = INSTALLFLAG_FORCE | INSTALLFLAG_NONINTERACTIVE;
    if (UpdateDriverForPlugAndPlayDevices(IntPtr.Zero, "VBAudioVACWDM", infPath, flags, ref reboot)) {
      LastError = reboot ? "reboot" : "updated";
      return reboot ? 3 : 0;
    }
    int err = Marshal.GetLastWin32Error();
    if (err != unchecked((int)0xE000020B)) LastError = "update " + err;
    Guid classGuid = Guid.Empty;
    StringBuilder className = new StringBuilder(64);
    int required = 0;
    if (!SetupDiGetINFClass(infPath, ref classGuid, className, className.Capacity, out required)) {
      LastError = "class " + Marshal.GetLastWin32Error();
      return 10;
    }
    IntPtr set = SetupDiCreateDeviceInfoList(ref classGuid, IntPtr.Zero);
    if (set == IntPtr.Zero || set == new IntPtr(-1)) {
      LastError = "list " + Marshal.GetLastWin32Error();
      return 11;
    }
    SP_DEVINFO_DATA data = new SP_DEVINFO_DATA();
    data.cbSize = Marshal.SizeOf(typeof(SP_DEVINFO_DATA));
    if (!SetupDiCreateDeviceInfo(set, className.ToString(), ref classGuid, "VB-Audio Virtual Cable", IntPtr.Zero, DICD_GENERATE_ID, ref data)) {
      LastError = "create " + Marshal.GetLastWin32Error();
      SetupDiDestroyDeviceInfoList(set);
      return 12;
    }
    byte[] hwid = Encoding.Unicode.GetBytes("VBAudioVACWDM\0\0");
    if (!SetupDiSetDeviceRegistryProperty(set, ref data, SPDRP_HARDWAREID, hwid, hwid.Length)) {
      LastError = "hwid " + Marshal.GetLastWin32Error();
      SetupDiDestroyDeviceInfoList(set);
      return 13;
    }
    if (!SetupDiCallClassInstaller(DIF_REGISTERDEVICE, set, ref data)) {
      LastError = "register " + Marshal.GetLastWin32Error();
      SetupDiDestroyDeviceInfoList(set);
      return 14;
    }
    SetupDiDestroyDeviceInfoList(set);
    reboot = false;
    if (!UpdateDriverForPlugAndPlayDevices(IntPtr.Zero, "VBAudioVACWDM", infPath, flags, ref reboot)) {
      LastError = "bind " + Marshal.GetLastWin32Error();
      return 15;
    }
    LastError = reboot ? "reboot" : "created";
    return reboot ? 3 : 0;
  }
}
'@
$code = 1
try { $code = [PhonePadCable]::Run($inf) } catch { Write-Log $_.Exception.Message; $code = 1 }
Write-Log ("code=" + $code + " detail=" + [PhonePadCable]::LastError)
if (-not (Test-CableReady)) {
  & sc.exe start VBAudioVACMME | Out-Null
  Get-PnpDevice -ErrorAction SilentlyContinue | Where-Object {
    $_.FriendlyName -match 'VB-Audio Virtual Cable|CABLE Input|CABLE Output' -and $_.Status -ne 'OK'
  } | ForEach-Object { Enable-PnpDevice -InstanceId $_.InstanceId -Confirm:$false -ErrorAction SilentlyContinue }
}
if (-not (Test-CableReady)) {
  & net.exe stop Audiosrv /y | Out-Null
  & net.exe start AudioEndpointBuilder | Out-Null
  & net.exe start Audiosrv | Out-Null
  Start-Sleep -Seconds 2
}
if (Test-CableReady) { Set-Result 'ok'; exit 0 }
$needs = @(Get-PnpDevice -ErrorAction SilentlyContinue | Where-Object {
  $_.FriendlyName -match 'VB-Audio Virtual Cable|CABLE Input|CABLE Output' -and $_.Problem -match 'NEED_RESTART|NEED_REBOOT'
})
$stuck = @(Get-PnpDevice -ErrorAction SilentlyContinue | Where-Object {
  $_.FriendlyName -match 'VB-Audio Virtual Cable|CABLE Input|CABLE Output' -and $_.Status -ne 'OK'
})
$detail = ''
try { $detail = [PhonePadCable]::LastError } catch { }
if ($code -eq 3 -or $detail -eq 'reboot' -or $needs.Count -gt 0) { Set-Result 'reboot'; exit 3 }
if ($stuck.Count -gt 0) {
  $st = ($stuck | ForEach-Object { "$($_.FriendlyName) status=$($_.Status) problem=$($_.Problem)" }) -join '; '
  Set-Result ("fail $st $detail")
  exit 1
}
Set-Result ("fail $detail")
exit 1
'''.replaceAll('__INF__', inf).replaceAll('__RESULT__', result).replaceAll('__LOG__', log);

  /// A new virtual cable often becomes the Windows default and silences
  /// the real speakers. Put the previous speakers or headset back.
  static Future<void> keepPhysicalOutput() async {
    if (!Platform.isWindows) return;
    try {
      await _ensureSvv();
      final csv = File('${_dir.path}\\defaults.csv');
      await _svvCmd(['/scomma', csv.path]);
      if (!csv.existsSync()) return;
      final lines = const LineSplitter().convert(csv.readAsStringSync());
      String? cableIsDefault;
      String? headphoneId;
      String? speakerId;
      String? otherId;
      for (final line in lines.skip(1)) {
        final cols = _csv(line);
        if (cols.length < 19) continue;
        final name = cols[0];
        final type = cols[1].toLowerCase();
        final dir = cols[2].toLowerCase();
        final device = cols[3];
        final roles = '${cols[4]} ${cols[5]} ${cols[6]}'.toLowerCase();
        final id = cols[18];
        if (!type.contains('device') || !dir.contains('render')) continue;
        final virtual = _isCable('$name $device $id');
        if (virtual) {
          if (roles.contains('render')) cableIsDefault = id;
          continue;
        }
        if (isMonitor(name) || isMonitor(device)) continue;
        final blob = '$name $device'.toLowerCase();
        if (blob.contains('headphone') || blob.contains('headset') || blob.contains('earphone') || blob.contains('buds')) {
          headphoneId ??= id;
        } else if (blob.contains('speaker')) {
          speakerId ??= id;
        } else {
          otherId ??= id;
        }
      }
      final target = headphoneId ?? speakerId ?? otherId;
      if (cableIsDefault != null && target != null) {
        await _svvCmd(['/SetDefault', target, 'all']);
      }
    } catch (_) {}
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
    if (!_svv.existsSync()) return;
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
