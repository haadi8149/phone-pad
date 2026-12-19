import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

import '../pad_state.dart';

final class XusbReport extends Struct {
  @Uint16()
  external int wButtons;
  @Uint8()
  external int bLeftTrigger;
  @Uint8()
  external int bRightTrigger;
  @Int16()
  external int sThumbLX;
  @Int16()
  external int sThumbLY;
  @Int16()
  external int sThumbRX;
  @Int16()
  external int sThumbRY;
}

class VigemPad {
  static const int _ok = 0x20000000;
  Pointer? _client;
  Pointer? _target;
  late final Pointer Function() _alloc;
  late final void Function(Pointer) _free;
  late final int Function(Pointer) _connect;
  late final void Function(Pointer) _disconnect;
  late final Pointer Function() _x360Alloc;
  late final void Function(Pointer) _targetFree;
  late final int Function(Pointer, Pointer) _targetAdd;
  late final int Function(Pointer, Pointer) _targetRemove;
  late final int Function(Pointer, Pointer, Pointer<XusbReport>) _update;

  bool get isReady => _target != null;

  void open(String dllPath) {
    if (!Platform.isWindows) return;
    if (_client != null) return;
    final dll = DynamicLibrary.open(dllPath);
    _alloc = dll.lookupFunction<Pointer Function(), Pointer Function()>('vigem_alloc');
    _free = dll.lookupFunction<Void Function(Pointer), void Function(Pointer)>('vigem_free');
    _connect = dll.lookupFunction<Uint32 Function(Pointer), int Function(Pointer)>('vigem_connect');
    _disconnect = dll.lookupFunction<Void Function(Pointer), void Function(Pointer)>('vigem_disconnect');
    _x360Alloc = dll.lookupFunction<Pointer Function(), Pointer Function()>('vigem_target_x360_alloc');
    _targetFree = dll.lookupFunction<Void Function(Pointer), void Function(Pointer)>('vigem_target_free');
    _targetAdd = dll.lookupFunction<Uint32 Function(Pointer, Pointer), int Function(Pointer, Pointer)>('vigem_target_add');
    _targetRemove = dll.lookupFunction<Uint32 Function(Pointer, Pointer), int Function(Pointer, Pointer)>('vigem_target_remove');
    _update = dll.lookupFunction<Uint32 Function(Pointer, Pointer, Pointer<XusbReport>), int Function(Pointer, Pointer, Pointer<XusbReport>)>('vigem_target_x360_update');
    final client = _alloc();
    if (client == nullptr) {
      throw StateError('Could not start the virtual controller');
    }
    final connected = _connect(client);
    if (connected != _ok) {
      _free(client);
      throw StateError(_message(connected));
    }
    _client = client;
  }

  void plug() {
    final client = _client;
    if (client == null || _target != null) return;
    final target = _x360Alloc();
    final added = _targetAdd(client, target);
    if (added != _ok) {
      _targetFree(target);
      throw StateError(_message(added));
    }
    _target = target;
  }

  void update(PadFrame frame) {
    if (_client == null || _target == null) return;
    if (_send(frame) == _ok) return;
    unplug();
    plug();
    _send(frame);
  }

  int _send(PadFrame frame) {
    final client = _client;
    final target = _target;
    if (client == null || target == null) return _ok;
    final report = calloc<XusbReport>();
    try {
      report.ref
        ..wButtons = _buttons(frame.buttons)
        ..bLeftTrigger = (frame.lt.clamp(0, 1) * 255).round()
        ..bRightTrigger = (frame.rt.clamp(0, 1) * 255).round()
        ..sThumbLX = _axis(frame.lx)
        ..sThumbLY = _axis(frame.ly)
        ..sThumbRX = _axis(frame.rx)
        ..sThumbRY = _axis(-frame.ry);
      return _update(client, target, report);
    } finally {
      calloc.free(report);
    }
  }

  void unplug() {
    final client = _client;
    final target = _target;
    if (client != null && target != null) {
      _targetRemove(client, target);
      _targetFree(target);
    }
    _target = null;
  }

  void close() {
    unplug();
    final client = _client;
    if (client != null) {
      _disconnect(client);
      _free(client);
    }
    _client = null;
  }

  int _axis(double v) => (v.clamp(-1, 1) * 32767).round();

  int _buttons(int mask) {
    var out = 0;
    if ((mask & PadButtons.up) != 0) out |= 0x0001;
    if ((mask & PadButtons.down) != 0) out |= 0x0002;
    if ((mask & PadButtons.left) != 0) out |= 0x0004;
    if ((mask & PadButtons.right) != 0) out |= 0x0008;
    if ((mask & PadButtons.start) != 0) out |= 0x0010;
    if ((mask & PadButtons.back) != 0) out |= 0x0020;
    if ((mask & PadButtons.ls) != 0) out |= 0x0040;
    if ((mask & PadButtons.rs) != 0) out |= 0x0080;
    if ((mask & PadButtons.lb) != 0) out |= 0x0100;
    if ((mask & PadButtons.rb) != 0) out |= 0x0200;
    if ((mask & PadButtons.a) != 0) out |= 0x1000;
    if ((mask & PadButtons.b) != 0) out |= 0x2000;
    if ((mask & PadButtons.x) != 0) out |= 0x4000;
    if ((mask & PadButtons.y) != 0) out |= 0x8000;
    return out;
  }

  String _message(int code) {
    if (code == 0xE0000001) return 'The controller driver is not installed yet';
    return 'Virtual controller failed (${code.toRadixString(16)})';
  }
}

class DriverSetup {
  static const busUrl = 'https://github.com/nefarius/ViGEmBus/releases/download/v1.22.0/ViGEmBus_1.22.0_x64_x86_arm64.exe';
  static const clientUrl = 'https://raw.githubusercontent.com/yannbouteiller/vgamepad/main/vgamepad/win/vigem/client/x64/ViGEmClient.dll';

  static String get osLabel {
    if (Platform.isWindows) return 'Windows';
    if (Platform.isMacOS) return 'macOS';
    if (Platform.isLinux) return 'Linux';
    return 'this system';
  }

  static String get setupBlurb {
    if (Platform.isWindows) {
      return 'This installs the virtual Xbox driver (ViGEm). Windows will ask you to approve it. You can install again later in Settings.';
    }
    if (Platform.isLinux) {
      return 'This enables the uinput device so games see an Xbox pad. Your system will ask for an administrator password. You can do this again later in Settings.';
    }
    return 'macOS uses a built-in virtual controller. Setup prepares Phone Pad folders. You can run this again later in Settings.';
  }

  static Directory get folder {
    if (Platform.isWindows) {
      final root = Platform.environment['LOCALAPPDATA'] ?? Directory.systemTemp.path;
      return Directory('$root\\PhonePad');
    }
    final home = Platform.environment['HOME'] ?? Directory.systemTemp.path;
    if (Platform.isMacOS) return Directory('$home/Library/Application Support/PhonePad');
    return Directory('$home/.local/share/phonepad');
  }

  static File get dllFile => File('${folder.path}${Platform.isWindows ? '\\' : '/'}ViGEmClient.dll');

  static Future<String> _busStatus() async {
    final result = await Process.run('sc', ['query', 'ViGEmBus']);
    return '${result.stdout}\n${result.stderr}';
  }

  static bool _busPresent(String text) => text.contains('SERVICE_NAME') && text.contains('ViGEmBus') && !text.contains('1060');

  static File? helperScript(String name) {
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    for (final path in [
      '$exeDir\\$name',
      '$exeDir\\installer\\$name',
      '${Directory.current.path}\\installer\\$name',
    ]) {
      final file = File(path);
      if (file.existsSync()) return file;
    }
    return null;
  }

  static Future<String> runHelper(String action, {String setupExe = ''}) async {
    final script = helperScript('ensure_drivers.ps1');
    if (script == null) return '';
    final resultFile = File('${folder.path}\\driver_result.txt');
    try {
      if (resultFile.existsSync()) resultFile.deleteSync();
    } catch (_) {}
    await folder.create(recursive: true);
    final args = <String>[
      '-NoProfile',
      '-ExecutionPolicy',
      'Bypass',
      '-File',
      script.path,
      '-Action',
      action,
      '-ResultFile',
      resultFile.path,
    ];
    if (setupExe.isNotEmpty) {
      args.addAll(['-SetupExe', setupExe]);
    }
    final result = await Process.run('powershell', args);
    if (resultFile.existsSync()) return resultFile.readAsStringSync().trim();
    return '${result.stdout}'.trim();
  }

  static Future<void> startInstalledDrivers() async {
    if (!Platform.isWindows) return;
    await folder.create(recursive: true);
    try {
      await ensureClientLibrary();
    } catch (_) {}
    final status = await _busStatus();
    if (_busPresent(status) && !status.contains('RUNNING')) {
      await Process.run('sc', ['start', 'ViGEmBus']);
    }
    await Process.run('sc', ['start', 'VBAudioVACMME']);
    if (_busPresent(await _busStatus()) && (await _busStatus()).contains('RUNNING')) return;
    await runHelper('start');
  }

  static Future<bool> driverInstalled() async {
    if (Platform.isWindows) {
      try {
        await ensureClientLibrary();
      } catch (_) {}
      var status = await _busStatus();
      if (_busPresent(status) && status.contains('RUNNING') && _validLibrary(dllFile)) return true;
      if (_busPresent(status) && !status.contains('RUNNING')) {
        await Process.run('sc', ['start', 'ViGEmBus']);
        status = await _busStatus();
        if (status.contains('RUNNING') && _validLibrary(dllFile)) return true;
      }
      final detected = await runHelper('detect-xbox');
      if (detected == 'ok') {
        try {
          await ensureClientLibrary();
        } catch (_) {}
        return _validLibrary(dllFile) && (await _busStatus()).contains('RUNNING');
      }
      return false;
    }
    if (Platform.isLinux) {
      return File('/dev/uinput').existsSync();
    }
    return folder.existsSync();
  }

  static Future<void> ensureClientLibrary() async {
    await folder.create(recursive: true);
    if (!Platform.isWindows) return;
    await _useBundled(dllFile, 'ViGEmClient.dll');
    if (_validLibrary(dllFile)) return;
    await _download(clientUrl, dllFile);
    if (!_validLibrary(dllFile)) {
      if (dllFile.existsSync()) await dllFile.delete();
      throw StateError('Could not prepare the controller library. You can skip this and add it later in Settings.');
    }
  }

  static bool _validLibrary(File file) {
    if (!file.existsSync() || file.lengthSync() < 50000) return false;
    final header = file.openSync();
    try {
      final bytes = header.readSync(2);
      return bytes.length == 2 && bytes[0] == 0x4D && bytes[1] == 0x5A;
    } finally {
      header.closeSync();
    }
  }

  static Future<void> downloadRequirements(void Function(String) onStatus) async {
    await folder.create(recursive: true);
    if (Platform.isWindows) {
      await _installWindows(onStatus);
      return;
    }
    if (Platform.isLinux) {
      await _installLinux(onStatus);
      return;
    }
    onStatus('Preparing Phone Pad on macOS…');
    await folder.create(recursive: true);
    onStatus('macOS is ready. No extra kernel driver is required.');
  }

  static File? _bundled(String name) {
    final dir = File(Platform.resolvedExecutable).parent.path;
    for (final path in ['$dir\\setup\\$name', '$dir\\$name']) {
      final file = File(path);
      if (file.existsSync() && file.lengthSync() > 50000) return file;
    }
    return null;
  }

  static Future<void> _useBundled(File dest, String name) async {
    final bundled = _bundled(name);
    if (bundled == null) return;
    dest.parent.createSync(recursive: true);
    if (!dest.existsSync() || dest.lengthSync() != bundled.lengthSync()) {
      await bundled.copy(dest.path);
    }
  }

  static Future<void> _installWindows(void Function(String) onStatus) async {
    await folder.create(recursive: true);
    onStatus('Checking for an existing Xbox driver…');
    await ensureClientLibrary();
    if (await driverInstalled()) {
      onStatus('Xbox driver already installed');
      return;
    }
    onStatus('Preparing the controller driver…');
    final exe = File('${folder.path}\\ViGEmBusSetup.exe');
    await _useBundled(exe, 'ViGEmBusSetup.exe');
    if (!exe.existsSync() || exe.lengthSync() < 100000) {
      onStatus('Downloading the controller driver…');
      await _download(busUrl, exe);
    }
    onStatus('Windows will ask to install or repair the driver. Approve it.');
    final script = helperScript('ensure_drivers.ps1');
    final resultFile = File('${folder.path}\\driver_result.txt');
    if (script != null) {
      final scriptLiteral = script.path.replaceAll("'", "''");
      final exeLiteral = exe.path.replaceAll("'", "''");
      final resultLiteral = resultFile.path.replaceAll("'", "''");
      await Process.run('powershell', [
        '-NoProfile',
        '-ExecutionPolicy',
        'Bypass',
        '-Command',
        "Start-Process -FilePath powershell.exe -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-File','$scriptLiteral','-Action','xbox','-SetupExe','$exeLiteral','-ResultFile','$resultLiteral' -Verb RunAs -Wait",
      ]);
    } else {
      await Process.run('powershell', [
        '-NoProfile',
        '-ExecutionPolicy',
        'Bypass',
        '-Command',
        "Start-Process -FilePath '${exe.path.replaceAll("'", "''")}' -ArgumentList '/quiet','/norestart' -Verb RunAs -Wait",
      ]);
    }
    await startInstalledDrivers();
    if (await driverInstalled()) return;
    final detail = resultFile.existsSync() ? resultFile.readAsStringSync().trim() : '';
    if (detail.startsWith('fail ')) {
      throw StateError(detail.substring(5));
    }
    throw StateError('The Xbox driver did not start. Approve the Windows prompt, then press Install again.');
  }

  static Future<void> _installLinux(void Function(String) onStatus) async {
    onStatus('Enabling the Linux controller device…');
    const script =
        'modprobe uinput; mkdir -p /etc/udev/rules.d; '
        'printf \'KERNEL=="uinput", MODE="0660", GROUP="input", OPTIONS+="static_node=uinput"\\n\' > /etc/udev/rules.d/99-phonepad-uinput.rules; '
        'udevadm control --reload-rules; udevadm trigger; '
        'groupadd -f input; usermod -aG input "\$SUDO_USER"';
    var result = await Process.run('pkexec', ['sh', '-c', script]);
    if (result.exitCode != 0) {
      result = await Process.run('sudo', ['sh', '-c', script]);
    }
    if (result.exitCode != 0) {
      throw StateError('Could not enable uinput. Run setup again and approve the password prompt.');
    }
    onStatus('Linux controller device is ready. Log out and back in if this is the first time.');
  }

  static Future<void> _download(String url, File dest) async {
    final client = HttpClient();
    try {
      final request = await client.getUrl(Uri.parse(url));
      request.followRedirects = true;
      final response = await request.close();
      if (response.statusCode != 200) {
        throw StateError('Download failed (${response.statusCode})');
      }
      final sink = dest.openWrite();
      await response.pipe(sink);
    } finally {
      client.close();
    }
  }
}
