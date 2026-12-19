import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';

import '../pad_state.dart';
import 'pad_drivers.dart';
import 'pad_host.dart';
import 'speaker_sink.dart';
import 'ui.dart';
import 'vigem_pad.dart';
import 'voice_io.dart';
import 'xbox_preview.dart';

String _plainError(Object error) {
  return '$error'.replaceFirst('Bad state: ', '').replaceFirst('Exception: ', '').replaceFirst('SocketException: ', '');
}

class DesktopApp extends StatefulWidget {
  const DesktopApp({super.key});

  @override
  State<DesktopApp> createState() => _DesktopAppState();
}

class _DesktopAppState extends State<DesktopApp> with WindowListener {
  static const _setupKey = 'setup_complete';
  int _step = 0;
  bool _loading = true;
  bool _working = false;
  bool _installFailed = false;
  bool _xboxReady = false;
  bool _cableReady = false;
  PadDriverId? _busyDriver;
  int _settingsTab = 0;
  ThemeMode _themeMode = ThemeMode.system;
  bool _setupForward = true;
  String _status = '';
  String _joinUrl = '';
  bool _connected = false;
  bool _padLive = false;
  bool _phoneMic = false;
  bool _pcMic = false;
  bool? _exclusive;
  bool _hearLocal = false;
  bool _browserOnly = false;
  bool _alwaysOnTop = false;
  bool _invertLook = false;
  double _lookSens = 2.0;
  double _moveSens = 1.0;
  List<LanAdapter> _adapters = const [];
  List<String> _outputs = const [];
  String _outputName = '';
  String _padError = '';
  final GlobalKey<NavigatorState> _nav = GlobalKey<NavigatorState>();
  String _copied = '';
  bool _audioBusy = false;
  bool _audioAgain = false;
  final ValueNotifier<PadFrame> _live = ValueNotifier<PadFrame>(PadFrame());
  Timer? _routeTimer;
  Timer? _driverWatch;
  final VigemPad _pad = VigemPad();
  final VoiceIo _voice = VoiceIo();
  late final PadHost _host = PadHost(
    onPad: _onPad,
    onPhoneMic: _onPhoneMic,
    onAudioFlags: _onAudioFlags,
    onConnection: _onConnection,
  );

  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
    unawaited(windowManager.setPreventClose(true));
    _boot();
  }

  Future<void> _boot() async {
    try {
      await PhoneSpeakers.repairWindowsAudio();
    } catch (error) {
      if (mounted) setState(() => _padError = 'Could not restore PC playback: $error');
    }
    final prefs = await SharedPreferences.getInstance();
    final done = prefs.getBool(_setupKey) ?? false;
    _browserOnly = prefs.getBool('browser_only') ?? false;
    _alwaysOnTop = prefs.getBool('always_on_top') ?? false;
    _invertLook = prefs.getBool('invert_look') ?? false;
    _lookSens = prefs.getDouble('look_sens') ?? 2.0;
    _moveSens = prefs.getDouble('move_sens') ?? 1.0;
    _hearLocal = prefs.getBool('hear_local') ?? false;
    _outputName = prefs.getString('output_device') ?? '';
    _themeMode = switch (prefs.getString('theme_mode')) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
    if (!mounted) return;
    setState(() {
      _loading = true;
      _status = 'Checking this PC…';
    });
    unawaited(windowManager.setIgnoreMouseEvents(false));
    if (_alwaysOnTop) unawaited(windowManager.setAlwaysOnTop(true));
    await DriverSetup.startInstalledDrivers();
    final xbox = await DriverSetup.driverInstalled();
    final cable = await PhoneSpeakers.endpointReady();
    if (!mounted) return;
    final ready = xbox && cable;
    setState(() {
      _loading = false;
      _xboxReady = xbox;
      _cableReady = cable;
      _step = ready ? 2 : (done ? 1 : 0);
      _status = '';
    });
    if (ready) {
      unawaited(_openSession());
    } else {
      _driverWatch?.cancel();
      _driverWatch = Timer.periodic(const Duration(seconds: 3), (_) async {
        if (!mounted || _step == 2 || _driversBusy) return;
        await DriverSetup.startInstalledDrivers();
        await _refreshDrivers();
        if (_xboxReady && _cableReady) {
          _driverWatch?.cancel();
          unawaited(_openSession());
        }
      });
    }
  }

  Future<void> _refreshDrivers() async {
    final xbox = await DriverSetup.driverInstalled();
    final cable = await PhoneSpeakers.endpointReady();
    if (!mounted) return;
    setState(() {
      _xboxReady = xbox;
      _cableReady = cable;
    });
  }

  bool _readyFor(PadDriverId id) => id == PadDriverId.xbox ? _xboxReady : _cableReady;

  void _goStep(int next) {
    if (next == _step) return;
    setState(() {
      _setupForward = next > _step;
      _step = next;
    });
  }

  ThemeData _themeData(Brightness brightness) {
    final colors = brightness == Brightness.dark ? PadColors.dark : PadColors.light;
    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      scaffoldBackgroundColor: colors.bg,
      fontFamily: 'Segoe UI Variable',
      fontFamilyFallback: PadTheme.fonts,
      colorScheme: ColorScheme.fromSeed(seedColor: PadTheme.accent, brightness: brightness),
      sliderTheme: const SliderThemeData(trackHeight: 3),
      splashFactory: InkRipple.splashFactory,
      switchTheme: SwitchThemeData(
        trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? PadTheme.accent : colors.line),
      ),
      tooltipTheme: TooltipThemeData(
        waitDuration: const Duration(milliseconds: 400),
        decoration: BoxDecoration(color: colors.text, borderRadius: BorderRadius.circular(8)),
        textStyle: TextStyle(color: colors.surface, fontSize: 12),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: colors.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 8,
      ),
      extensions: [colors],
    );
  }

  bool get _driversBusy => _working || _busyDriver != null;

  Future<void> _installDriver(PadDriverId id) async {
    if (_driversBusy) return;
    setState(() {
      _busyDriver = id;
      _installFailed = false;
      _status = 'Starting…';
    });
    try {
      await PadDrivers.install(id, (text) {
        if (mounted) setState(() => _status = text);
      });
      await _refreshDrivers();
      if (!mounted) return;
      final ready = _readyFor(id);
      if (!ready) {
        throw StateError(_missingReason(id));
      }
      setState(() {
        _busyDriver = null;
        _installFailed = false;
        _status = 'Installed';
      });
    } catch (error) {
      if (!mounted) return;
      await _showInstallError(error);
      if (!mounted) return;
      setState(() {
        _busyDriver = null;
        _installFailed = true;
        _status = _plainError(error).replaceFirst('RESTART: ', '');
      });
    }
  }

  String _missingReason(PadDriverId id) {
    if (id == PadDriverId.audio) {
      return 'The audio cable did not appear in Windows sound devices.';
    }
    return 'The Xbox driver did not start. Approve the ViGEmBus window, then press Install again.';
  }

  Future<void> _showInstallError(Object error) async {
    final text = _plainError(error);
    if (!text.startsWith('RESTART:')) return;
    final why = text.replaceFirst('RESTART: ', '');
    final ctx = _nav.currentContext;
    if (ctx == null) return;
    final restart = await showDialog<bool>(
      context: ctx,
      builder: (context) => AlertDialog(
        title: const Text('Restart to start the audio cable'),
        content: Text(why),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Not now')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Restart PC')),
        ],
      ),
    );
    if (restart == true) {
      await Process.run('shutdown', [
        '/r',
        '/t',
        '20',
        '/c',
        'Phone Pad: Windows starts the audio cable when the PC starts.',
      ]);
    }
  }

  Future<void> _installAllDrivers() async {
    if (_driversBusy) return;
    setState(() {
      _working = true;
      _installFailed = false;
      _status = 'Installing every required driver…';
    });
    final problems = <String>[];
    try {
      for (final driver in PadDrivers.all) {
        if (_readyFor(driver.id)) continue;
        setState(() {
          _busyDriver = driver.id;
          _status = 'Installing ${driver.title}…';
        });
        try {
          await PadDrivers.install(driver.id, (text) {
            if (mounted) setState(() => _status = text);
          });
          await _refreshDrivers();
          if (!_readyFor(driver.id)) problems.add('${driver.title}: ${_missingReason(driver.id)}');
        } catch (error) {
          await _showInstallError(error);
          problems.add('${driver.title}: ${_plainError(error).replaceFirst('RESTART: ', '')}');
        }
      }
      if (!mounted) return;
      setState(() {
        _working = false;
        _busyDriver = null;
        _installFailed = problems.isNotEmpty;
        _status = problems.isEmpty ? 'All drivers are ready' : problems.join('\n');
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _working = false;
        _busyDriver = null;
        _installFailed = true;
        _status = _plainError(error);
      });
    }
  }

  Future<void> _openSession() async {
    try {
      var padNote = '';
      if (Platform.isWindows) {
        try {
          await DriverSetup.ensureClientLibrary();
          if (await DriverSetup.driverInstalled()) {
            _pad.open(DriverSetup.dllFile.path);
            _pad.plug();
            _pad.update(PadFrame());
            _padLive = _pad.isReady;
            if (!_padLive) {
              padNote = 'The controller driver is installed. Close Phone Pad and open it again if a game still does not see it.';
            }
          } else {
            _padLive = false;
            padNote = '';
          }
        } catch (error) {
          _padLive = false;
          padNote = _plainError(error);
        }
      }
      _host.browserOnly = _browserOnly;
      await DriverSetup.startInstalledDrivers();
      final url = await _host.start();
      final adapters = await PadHost.listAdapters();
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_setupKey, true);
      if (!mounted) return;
      _ensureVoice();
      setState(() {
        _adapters = adapters;
        _joinUrl = url;
        _step = 2;
        _status = '';
        _padError = padNote;
      });
      unawaited(_watchJoinUrl());
      unawaited(_loadOutputs());
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _step = 2;
        _padError = _plainError(error);
        _status = '';
      });
    }
  }

  void _onConnection(bool connected) {
    if (!mounted) return;
    setState(() {
      _connected = connected;
      if (!connected) {
        _phoneMic = false;
        _pcMic = false;
        _padError = '';
      }
    });
    if (connected) {
      if (!_pad.isReady) {
        try {
          _pad.plug();
          _padLive = _pad.isReady;
        } catch (error) {
          _padLive = false;
          if (mounted) setState(() => _padError = _plainError(error));
        }
      }
      _pushCfg();
      unawaited(_applyAudioRoute());
    } else {
      try {
        _pad.update(PadFrame());
      } catch (_) {}
      _live.value = PadFrame();
      _routeTimer?.cancel();
      _phoneMic = false;
      _pcMic = false;
      unawaited(_applyAudioRoute());
    }
  }

  void _onPad(PadFrame frame) {
    _live.value = frame;
    try {
      _pad.update(frame);
    } catch (_) {}
  }

  void _onPhoneMic(Uint8List pcm) {
    if (!_phoneMic) return;
    _ensureVoice();
    _voice.play(pcm);
  }

  void _sendPcMic(Uint8List pcm) {
    if (_pcMic) _host.sendMic(pcm);
  }

  void _onAudioFlags(bool phoneMic, bool pcMic) {
    if (!mounted) return;
    setState(() { _phoneMic = phoneMic; _pcMic = pcMic; });
    unawaited(_applyAudioRoute());
  }

  void _setAudio({bool? phoneMic, bool? pcMic, bool? hearLocal}) {
    setState(() {
      _phoneMic = phoneMic ?? _phoneMic;
      _pcMic = pcMic ?? _pcMic;
      _hearLocal = hearLocal ?? _hearLocal;
      if (phoneMic == true) _hearLocal = true;
    });
    _savePref('hear_local', _hearLocal);
    _pushCfg();
    unawaited(_applyAudioRoute());
  }

  Future<void> _applyAudioRoute() async {
    if (_audioBusy) {
      _audioAgain = true;
      return;
    }
    if (mounted) setState(() => _audioBusy = true);
    else _audioBusy = true;
    try {
      _routeTimer?.cancel();
      if (!_pcMic || !_connected) {
        await PhoneSpeakers.endExclusive();
        _exclusive = null;
      } else if (_exclusive == null) {
        final choice = await showDialog<bool>(
          context: _nav.currentContext!,
          builder: (ctx) => AlertDialog(
            title: const Text('Play PC sound only on the phone?'),
            content: const Text('Phone only sends Windows playback to the virtual cable and silences this PC. Keep both copies sound to the phone and leaves your headset and speakers playing.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx,false), child: const Text('Keep both')),
              TextButton(onPressed: () => Navigator.pop(ctx,true), child: const Text('Phone only')),
            ],
          ),
        );
        if (!mounted || !_connected || !_pcMic) {
          await PhoneSpeakers.endExclusive();
          _exclusive = null;
          return;
        }
        if (choice == null) {
          setState(() => _pcMic = false);
          _pushCfg();
          _audioAgain = true;
          return;
        }
        if (choice) await PhoneSpeakers.startExclusive();
        _exclusive = choice;
      }
      final any = _phoneMic || _pcMic || _hearLocal;
      if (!any) {
        await _shutdownAudio(restore: true);
        if (mounted && (_padError.contains('copied') || _padError.contains('PC sound') || _padError.contains('CABLE') || _padError.contains('YouTube') || _padError.contains('muted') || _padError.contains('monitor') || _padError.contains('headset') || _padError.contains('phone only'))) {
          setState(() => _padError = '');
        }
        return;
      }
      try {
        if (_phoneMic) {
          await PhoneSpeakers.useCableAsMic();
          await Future<void>.delayed(const Duration(milliseconds: 250));
        } else {
          await PhoneSpeakers.restoreCapture();
        }
      } catch (_) {}
      _restartVoice();
      if (!mounted) return;
      if (_phoneMic && !_voice.hasCable) {
        setState(() => _padError = 'Phone mic is not reaching Discord or Voice Recorder. Toggle Hear the phone off and on.');
      } else if (_pcMic) {
        setState(() => _padError = _voice.hasCapture
            ? (_exclusive == true ? 'Phone only: this PC is silent and game sound is playing on the phone.' : 'PC sound is copied to the phone. Windows speakers or headset keep playing here.')
            : 'Could not copy PC sound. Toggle Send PC sound again.');
      } else if (_padError.contains('copied') || _padError.contains('PC sound') || _padError.contains('CABLE') || _padError.contains('YouTube') || _padError.contains('muted') || _padError.contains('monitor') || _padError.contains('phone only') || _padError.contains('headset') || _padError.contains('Discord') || _padError.contains('Voice Recorder')) {
        setState(() => _padError = '');
      }
      if (_exclusive == true && !_voice.hasCapture) throw StateError('Could not stream VB-CABLE to the phone');
    } catch (error) {
      if (mounted) setState(() { _pcMic = false; _padError = '$error'; });
      _pushCfg();
      await PhoneSpeakers.endExclusive();
      _exclusive = null;
      _restartVoice();
    } finally {
      if (mounted) setState(() => _audioBusy = false);
      else _audioBusy = false;
      if (_audioAgain) {
        _audioAgain = false;
        unawaited(_applyAudioRoute());
      }
    }
  }

  void _restartVoice() {
    if (_voice.isOpen) _voice.stop();
    _ensureVoice();
    if (_pcMic && !_voice.hasCapture && mounted) {
      setState(() => _padError = 'Could not copy PC sound. Keep your headset or speakers selected in Windows Sound, then toggle again.');
    }
  }

  Future<void> _loadOutputs() async {
    try {
      final outputs = PhoneSpeakers.playbackNames()
          .where((name) {
            final lower = name.toLowerCase();
            return !lower.contains('cable') && !lower.contains('vb-audio');
          })
          .toList();
      if (!mounted || outputs.isEmpty) return;
      setState(() => _outputs = outputs);
    } catch (_) {}
  }

  Future<void> _shutdownAudio({required bool restore}) async {
    await PhoneSpeakers.endExclusive();
    _exclusive = null;
    _routeTimer?.cancel();
    if (_voice.isOpen) _voice.stop();
    if (!restore || !PhoneSpeakers.micWasRerouted) return;
    try {
      await PhoneSpeakers.restoreWindowsAudio(preferredPlayback: _outputName)
          .timeout(const Duration(seconds: 8));
    } catch (_) {}
  }

  void _pushCfg() {
    _host.sendFlags(
      _phoneMic,
      _pcMic,
      lookSens: _lookSens,
      moveSens: _moveSens,
      invertLook: _invertLook,
    );
  }

  Future<void> _savePref(String key, Object value) async {
    final prefs = await SharedPreferences.getInstance();
    if (value is bool) await prefs.setBool(key, value);
    if (value is double) await prefs.setDouble(key, value);
    if (value is String) await prefs.setString(key, value);
  }

  Future<void> _copyLink() async {
    await Clipboard.setData(ClipboardData(text: _scanUrl));
    if (!mounted) return;
    setState(() => _copied = 'Link copied');
    await Future<void>.delayed(const Duration(seconds: 2));
    if (mounted) setState(() => _copied = '');
  }

  Future<void> _openLink() async {
    if (_scanUrl.isEmpty) return;
    await Process.run('cmd', ['/c', 'start', '', _scanUrl]);
  }

  Future<void> _refreshAdapters() async {
    final adapters = await PadHost.listAdapters();
    if (!mounted) return;
    setState(() => _adapters = adapters);
  }

  Future<void> _toggleOnTop(bool value) async {
    setState(() => _alwaysOnTop = value);
    await windowManager.setAlwaysOnTop(value);
    await _savePref('always_on_top', value);
  }

  void _ensureVoice() {
    final needPlay = _phoneMic && _hearLocal;
    final needLoop = _pcMic;
    final needCable = _phoneMic;
    if (!needPlay && !needLoop && !needCable) {
      if (_voice.isOpen) _voice.stop();
      return;
    }
    if (_voice.isOpen) {
      if ((needLoop && !_voice.hasCapture) || (needCable && !_voice.hasCable)) {
        _voice.stop();
      } else {
        return;
      }
    }
    try {
      _voice.start(_sendPcMic, preferCable: _exclusive == true, loopback: needLoop, playback: needPlay, tapCable: needCable);
    } catch (_) {}
  }

  Future<void> _pickOutput(String name) async {
    setState(() => _outputName = name);
    await _savePref('output_device', name);
  }

  void _disconnectPhone() => _host.disconnectPhone();

  String get _scanUrl => _host.lanJoinUrl;

  String get _endpoint {
    final port = Uri.tryParse(_host.lanJoinUrl)?.port ?? 8080;
    return '${_host.advertiseIp}:$port';
  }

  @override
  void onWindowClose() {
    unawaited(_closeWindow());
  }

  Future<void> _watchJoinUrl() async {
    for (var i = 0; i < 40; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      if (!mounted || _step != 2) return;
      final next = _host.lanJoinUrl;
      if (next.isNotEmpty && next != _joinUrl) {
        setState(() => _joinUrl = next);
      }
      if (_host.micOrigin.isNotEmpty) return;
    }
  }

  Future<void> _closeWindow() async {
    _routeTimer?.cancel();
    _driverWatch?.cancel();
    _pad.close();
    await _shutdownAudio(restore: true);
    await _host.close();
    try {
      await Process.run('taskkill', ['/IM', 'cloudflared.exe', '/F']);
    } catch (_) {}
    await windowManager.setPreventClose(false);
    await windowManager.destroy();
  }

  @override
  void dispose() {
    windowManager.removeListener(this);
    _live.dispose();
    _routeTimer?.cancel();
    _driverWatch?.cancel();
    _voice.stop();
    _pad.close();
    unawaited(_host.close());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorKey: _nav,
      debugShowCheckedModeBanner: false,
      title: 'Phone Pad',
      theme: _themeData(Brightness.light),
      darkTheme: _themeData(Brightness.dark),
      themeMode: _themeMode,
      themeAnimationDuration: PadMotion.page,
      themeAnimationCurve: PadMotion.curve,
      builder: (context, child) {
        return ScrollConfiguration(
          behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false, overscroll: false),
          child: child ?? const SizedBox.shrink(),
        );
      },
      home: Builder(
        builder: (context) {
          return PadBackdrop(
            child: Scaffold(
            backgroundColor: Colors.transparent,
            body: AnimatedSwitcher(
              duration: PadMotion.of(context, PadMotion.page),
              switchInCurve: PadMotion.curve,
              switchOutCurve: Curves.easeInCubic,
              child: _loading
                  ? Center(
                      key: const ValueKey('boot'),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const CircularProgressIndicator(color: PadTheme.accent),
                          const SizedBox(height: 18),
                          Text(
                            _status.isEmpty ? 'Starting…' : _status,
                            textAlign: TextAlign.center,
                            style: TextStyle(color: PadColors.of(context).secondary, fontSize: 15),
                          ),
                        ],
                      ),
                    )
                  : _step == 2
                      ? KeyedSubtree(key: const ValueKey('ready'), child: _ready(context))
                      : KeyedSubtree(key: const ValueKey('setup'), child: _setupShell(context)),
            ),
          ),
          );
        },
      ),
    );
  }

  Widget _setupShell(BuildContext context) => _setup(context);

  Widget _brandMark({bool small = false, Color? color}) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Image.asset(
          'assets/controller/xbox_icon.png',
          width: small ? 30 : 38,
          height: small ? 20 : 26,
          filterQuality: FilterQuality.high,
        ),
        const SizedBox(width: 10),
        Text('Phone Pad', style: TextStyle(fontSize: small ? 16 : 20, fontWeight: FontWeight.w700, letterSpacing: -0.4, color: color ?? PadTheme.text)),
      ],
    );
  }

  Widget _setupDots(PadColors p) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        for (var i = 0; i < 2; i++)
          AnimatedContainer(
            duration: PadMotion.hover,
            curve: PadMotion.curve,
            margin: const EdgeInsets.symmetric(horizontal: 4),
            width: _step == i ? 22 : 7,
            height: 7,
            decoration: BoxDecoration(
              color: _step == i ? p.text : p.line,
              borderRadius: BorderRadius.circular(8),
            ),
          ),
      ],
    );
  }

  Widget _setup(BuildContext context) {
    final welcome = _step == 0;
    final p = PadColors.of(context);
    return Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(28, 22, 28, 0),
            child: Row(
              children: [
                _brandMark(small: true, color: p.text),
                const Spacer(),
                _setupDots(p),
              ],
            ),
          ),
          Expanded(
            child: AnimatedSwitcher(
              duration: PadMotion.of(context, const Duration(milliseconds: 320)),
              switchInCurve: Curves.easeOutCubic,
              switchOutCurve: Curves.easeInCubic,
              layoutBuilder: (current, previous) => Stack(alignment: Alignment.center, children: [...previous, if (current != null) current]),
              transitionBuilder: (child, animation) {
                final curved = CurvedAnimation(parent: animation, curve: PadMotion.curve);
                final slide = Tween<Offset>(
                  begin: Offset(_setupForward ? 0.06 : -0.06, 0),
                  end: Offset.zero,
                ).animate(curved);
                final scale = Tween<double>(begin: 0.98, end: 1).animate(curved);
                return FadeTransition(
                  opacity: curved,
                  child: SlideTransition(
                    position: slide,
                    child: ScaleTransition(scale: scale, child: child),
                  ),
                );
              },
              child: Center(
                key: ValueKey(_step),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(48, 12, 48, 28),
                    child: SizedBox(
                      width: 540,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          welcome ? _welcomeBody(p) : _driverBody(p),
                          const SizedBox(height: 32),
                          _setupActions(welcome, p),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
    );
  }

  Widget _setupActions(bool welcome, PadColors p) {
    final missing = PadDrivers.all.where((d) => !_readyFor(d.id)).isNotEmpty;
    return PadEnter(
      delay: const Duration(milliseconds: 280),
      child: Row(
        children: [
          if (!welcome)
            TextButton(
              onPressed: _driversBusy ? null : () => _goStep(0),
              child: Text('Back', style: TextStyle(color: p.secondary, fontSize: 15, fontWeight: FontWeight.w500)),
            )
          else
            Text('Same Wi‑Fi on phone and PC', style: TextStyle(color: p.secondary, fontSize: 13)),
          const Spacer(),
          if (!welcome && missing)
            TextButton(
              onPressed: _driversBusy ? null : _openSession,
              child: Text('Later', style: TextStyle(color: p.secondary, fontSize: 15, fontWeight: FontWeight.w500)),
            ),
          if (!welcome && missing) const SizedBox(width: 8),
          PadPrimary(
            label: welcome
                ? 'Continue'
                : _driversBusy
                    ? 'Working…'
                    : missing
                        ? 'Install all'
                        : 'Get Started',
            onPressed: _driversBusy
                ? null
                : () {
                    if (welcome) {
                      unawaited(_refreshDrivers());
                      _goStep(1);
                    } else if (missing) {
                      unawaited(_installAllDrivers());
                    } else {
                      _openSession();
                    }
                  },
          ),
        ],
      ),
    );
  }

  Widget _welcomeBody(PadColors p) {
    return Column(
      children: [
        const PadEnter(
          duration: Duration(milliseconds: 520),
          fromY: 22,
          fromScale: 0.96,
          child: Image(
            image: AssetImage('assets/controller/xbox_photo.png'),
            height: 200,
            filterQuality: FilterQuality.high,
          ),
        ),
        const SizedBox(height: 28),
        PadEnter(
          delay: const Duration(milliseconds: 90),
          fromY: 16,
          child: Text(
            'Your phone,\nas a controller',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 40, fontWeight: FontWeight.w700, height: 1.05, letterSpacing: -1.4, color: p.text),
          ),
        ),
        const SizedBox(height: 12),
        PadEnter(
          delay: const Duration(milliseconds: 160),
          fromY: 12,
          child: Text(
            'Same Wi‑Fi. Scan once. Games see an Xbox pad.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 17, height: 1.45, color: p.secondary),
          ),
        ),
        const SizedBox(height: 32),
        _feature(p, Icons.sports_esports_outlined, 'Full Xbox layout', 'Sticks, D‑pad, ABXY, bumpers, and triggers.', 220),
        _feature(p, Icons.screen_rotation_alt_outlined, 'Tilt to steer', 'Use the phone’s motion when you want both hands free.', 280),
        _feature(p, Icons.graphic_eq, 'Optional voice', 'Hear the phone here, or send PC sound to the phone.', 340),
      ],
    );
  }

  Widget _feature(PadColors p, IconData icon, String title, String subtitle, int delayMs) {
    return PadEnter(
      delay: Duration(milliseconds: delayMs),
      fromY: 12,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(color: p.fill, borderRadius: BorderRadius.circular(12)),
              child: Icon(icon, size: 20, color: p.text),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: p.text)),
                  const SizedBox(height: 2),
                  Text(subtitle, style: TextStyle(fontSize: 13, height: 1.35, color: p.secondary)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _driverBody(PadColors p) {
    final allReady = PadDrivers.all.every((d) => _readyFor(d.id));
    return Column(
      children: [
        PadEnter(
          delay: const Duration(milliseconds: 40),
          child: Text(
            allReady ? 'You’re all set' : 'Install the drivers',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 32, fontWeight: FontWeight.w700, letterSpacing: -1.1, color: p.text),
          ),
        ),
        const SizedBox(height: 8),
        PadEnter(
          delay: const Duration(milliseconds: 90),
          child: Text(
            'Phone Pad uses a driver already on this PC when it can. Install only asks Windows if something is missing or broken.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 15, height: 1.45, color: p.secondary),
          ),
        ),
        const SizedBox(height: 18),
        for (var i = 0; i < PadDrivers.all.length; i++) ...[
          PadEnter(
            delay: Duration(milliseconds: 140 + i * 60),
            fromY: 12,
            child: _driverTile(p, PadDrivers.all[i]),
          ),
          if (i != PadDrivers.all.length - 1) const SizedBox(height: 10),
        ],
        if (_status.isNotEmpty || _installFailed || _padError.isNotEmpty) ...[
          const SizedBox(height: 12),
          if (_driversBusy)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: LinearProgressIndicator(color: PadTheme.accent, backgroundColor: p.fill),
            ),
          if (_status.isNotEmpty)
            Text(_status, textAlign: TextAlign.center, style: TextStyle(color: _installFailed ? p.danger : p.secondary, height: 1.4, fontSize: 13)),
          if (_padError.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(_padError, textAlign: TextAlign.center, style: TextStyle(color: p.danger, fontSize: 13)),
            ),
        ],
      ],
    );
  }

  Widget _driverTile(PadColors p, PadDriverInfo driver, {VoidCallback? onChanged}) {
    final ready = _readyFor(driver.id);
    final busy = _busyDriver == driver.id || (_working && !ready);
    final statusColor = ready ? p.ok : busy ? PadTheme.accent : p.secondary;
    return PadCard(
      padding: const EdgeInsets.fromLTRB(16, 14, 14, 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 36,
            height: 36,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: statusColor.withValues(alpha: 0.16), shape: BoxShape.circle),
            child: Icon(ready ? Icons.check : driver.icon, size: 18, color: statusColor),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(child: Text(driver.title, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: p.text))),
                    if (driver.important) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                        decoration: BoxDecoration(
                          color: PadTheme.accent.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: const Text('Important', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, letterSpacing: 0.2, color: PadTheme.accent)),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 3),
                Text(driver.subtitle, style: TextStyle(fontSize: 13, height: 1.35, color: p.secondary)),
                const SizedBox(height: 2),
                Text(ready ? 'Installed' : driver.permission, style: TextStyle(fontSize: 12, height: 1.35, color: ready ? p.ok : p.secondary)),
              ],
            ),
          ),
          const SizedBox(width: 10),
          if (ready)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text('Ready', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: p.ok)),
            )
          else
            PadGhost(
              label: busy ? '…' : 'Install',
              onPressed: _driversBusy
                  ? null
                  : () async {
                      await _installDriver(driver.id);
                      onChanged?.call();
                    },
            ),
        ],
      ),
    );
  }

  Widget _ready(BuildContext context) {
    final p = PadColors.of(context);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 20, 22, 0),
          child: Row(
            children: [
              _brandMark(small: true, color: p.text),
              const Spacer(),
              IconButton(
                tooltip: 'Keep on top of games',
                onPressed: () => _toggleOnTop(!_alwaysOnTop),
                icon: Icon(_alwaysOnTop ? Icons.push_pin : Icons.push_pin_outlined, color: p.text),
              ),
              PadGhost(label: 'Settings', icon: Icons.settings_outlined, onPressed: _openSettings),
            ],
          ),
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(28, 4, 28, 22),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                SizedBox(width: 292, child: _scanCard(p)),
                const SizedBox(width: 36),
                Expanded(child: _playColumn(p)),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _statusChip(PadColors p) {
    return AnimatedContainer(
      duration: PadMotion.page,
      curve: PadMotion.curve,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: _connected || _padLive ? p.ok.withValues(alpha: 0.16) : p.fill.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          AnimatedSwitcher(
            duration: PadMotion.press,
            child: Icon(_connected || _padLive ? Icons.check_circle : Icons.sensors, key: ValueKey('$_connected$_padLive'), size: 14, color: _connected || _padLive ? p.ok : p.secondary),
          ),
          const SizedBox(width: 6),
          AnimatedSwitcher(
            duration: PadMotion.hover,
            child: Text(
              _connected ? 'Xbox controller live' : (_padLive ? 'Xbox controller on' : 'Waiting for phone'),
              key: ValueKey('$_connected$_padLive'),
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: p.text),
            ),
          ),
        ],
      ),
    );
  }

  Widget _scanCard(PadColors p) {
    return PadCard(
      glass: true,
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 18),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Scan to connect', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700, letterSpacing: -0.6, color: p.text)),
          const SizedBox(height: 6),
          Text(
            'Scan with the phone camera. It opens the controller in the browser.',
            style: TextStyle(color: p.secondary, height: 1.4, fontSize: 13),
          ),
          const SizedBox(height: 18),
          Center(
            child: AnimatedContainer(
              duration: PadMotion.page,
              curve: PadMotion.curve,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(18)),
              child: AnimatedSwitcher(
                duration: PadMotion.pair,
                switchInCurve: PadMotion.curve,
                child: _joinUrl.isEmpty
                    ? const SizedBox(key: ValueKey('qr-wait'), width: 188, height: 188, child: Center(child: CircularProgressIndicator(color: PadTheme.accent)))
                    : QrImageView(
                        key: ValueKey(_scanUrl),
                        data: _scanUrl,
                        size: 188,
                        backgroundColor: Colors.white,
                        errorCorrectionLevel: QrErrorCorrectLevel.M,
                      ),
              ),
            ),
          ),
          if (_scanUrl.startsWith('http')) ...[
            const SizedBox(height: 10),
            Text(_scanUrl, textAlign: TextAlign.center, style: TextStyle(color: p.secondary, fontSize: 12, height: 1.3)),
          ],
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(child: PadGhost(label: _copied.isEmpty ? 'Copy link' : _copied, icon: Icons.copy, onPressed: _copyLink)),
              const SizedBox(width: 8),
              Expanded(child: PadGhost(label: 'Open', icon: Icons.open_in_browser, onPressed: _openLink)),
            ],
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Icon(Icons.wifi, size: 16, color: p.secondary),
              const SizedBox(width: 6),
              Text('Network', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: p.secondary)),
              const Spacer(),
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: 'Refresh addresses',
                onPressed: _refreshAdapters,
                icon: Icon(Icons.refresh, size: 18, color: p.text),
              ),
            ],
          ),
          PadMenu<String>(
            value: _adapters.any((a) => a.ip == _host.advertiseIp) ? _host.advertiseIp : null,
            hint: 'Choose an address',
            items: [for (final adapter in _adapters) DropdownMenuItem(value: adapter.ip, child: Text(adapter.label, overflow: TextOverflow.ellipsis))],
            onChanged: (ip) {
              if (ip == null) return;
              setState(() {
                _host.advertiseIp = ip;
                _joinUrl = _host.lanJoinUrl;
              });
            },
          ),
          const SizedBox(height: 8),
          Text('$_endpoint  ·  Use Wi-Fi when the phone is on Wi-Fi.', style: TextStyle(color: p.secondary, fontSize: 12, height: 1.35)),
          AnimatedSize(
            duration: PadMotion.page,
            curve: PadMotion.curve,
            alignment: Alignment.topCenter,
            child: _connected
                ? Padding(
                    padding: const EdgeInsets.only(top: 14),
                    child: PadEnter(
                      duration: PadMotion.pair,
                      child: Row(
                        children: [
                          Icon(Icons.smartphone, size: 16, color: p.ok),
                          const SizedBox(width: 8),
                          Expanded(child: Text('Phone connected', style: TextStyle(fontWeight: FontWeight.w600, color: p.text))),
                          TextButton(onPressed: _disconnectPhone, child: const Text('Disconnect')),
                        ],
                      ),
                    ),
                  )
                : const SizedBox.shrink(),
          ),
        ],
      ),
    );
  }

  Widget _playColumn(PadColors p) {
    return Column(
      children: [
        PadEnter(
          child: AnimatedSwitcher(
            duration: PadMotion.hover,
            child: Text(
              _connected ? 'Ready to play' : 'Waiting for a phone',
              key: ValueKey(_connected),
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 34, fontWeight: FontWeight.w700, letterSpacing: -1.1, color: p.text),
            ),
          ),
        ),
        const SizedBox(height: 8),
        PadEnter(
          delay: const Duration(milliseconds: 80),
          child: Text(
            _connected
                ? 'Games see an Xbox controller. Leave this window open while you play.'
                : _padLive
                    ? 'The Xbox controller is already on this PC. Scan the code, then press buttons on your phone. If a game was already open, close it and open it again.'
                    : 'Leave this window open. Scan the code from your phone.',
            textAlign: TextAlign.center,
            style: TextStyle(color: p.secondary, fontSize: 16, height: 1.4),
          ),
        ),
        const SizedBox(height: 12),
        PadEnter(delay: const Duration(milliseconds: 120), child: _statusChip(p)),
        Expanded(child: XboxPreview(live: _live)),
        _audioBar(p),
        if (_padError.isNotEmpty) ...[
          const SizedBox(height: 10),
          Text(_padError, textAlign: TextAlign.center, style: TextStyle(color: p.danger, height: 1.4)),
        ],
      ],
    );
  }

  Widget _audioBar(PadColors p) {
    return PadCard(
      glass: true,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
      child: Row(
        children: [
          _audioToggle(p, 'Play on this PC', 'Phone mic plays here', _hearLocal, (v) => _setAudio(hearLocal: v)),
          Container(width: 1, height: 42, color: p.line.withValues(alpha: 0.7)),
          _audioToggle(p, 'Hear the phone', 'Scan the code, tap Mic, then Allow', _phoneMic, _connected ? (v) => _setAudio(phoneMic: v) : null),
          Container(width: 1, height: 42, color: p.line.withValues(alpha: 0.7)),
          _audioToggle(p, 'PC sound to phone', 'YouTube and games also play on the phone', _pcMic, _connected && !_audioBusy ? (v) => _setAudio(pcMic: v) : null),
        ],
      ),
    );
  }

  Widget _audioToggle(PadColors p, String title, String hint, bool value, ValueChanged<bool>? onChanged) {
    return Expanded(
      child: Tooltip(
        message: hint,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: Row(
            children: [
              Expanded(child: Text(title, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: p.text))),
              Switch.adaptive(value: value, onChanged: onChanged),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _confirmUninstall() async {
    final nav = _nav.currentState;
    if (nav == null) return;
    final colors = Theme.of(nav.context).extension<PadColors>() ?? PadColors.light;
    final go = await showDialog<bool>(
      context: nav.context,
      builder: (context) => AlertDialog(
        title: const Text('Uninstall Phone Pad?'),
        content: const Text(
          'This removes the app, the virtual Xbox driver, and the virtual audio cable, and restores your microphone. Windows will ask for administrator approval.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text('Uninstall', style: TextStyle(color: colors.text)),
          ),
        ],
      ),
    );
    if (go != true) return;
    await _launchUninstaller();
  }

  Future<void> _launchUninstaller() async {
    if (!Platform.isWindows) return;
    const key = r'HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\{E8C4D2A1-7B5F-4E19-9A63-2F8C1D5E6B70}_is1';
    final query = await Process.run('reg', ['query', key, '/v', 'UninstallString']);
    final text = '${query.stdout}';
    final match = RegExp(r'UninstallString\s+REG_SZ\s+(.+)').firstMatch(text);
    if (match != null) {
      var command = match.group(1)!.trim();
      if (command.startsWith('"')) {
        final end = command.indexOf('"', 1);
        command = end > 1 ? command.substring(1, end) : command.replaceAll('"', '');
      }
      await Process.start(command, ['/SILENT'], mode: ProcessStartMode.detached);
    } else {
      final script = File('${File(Platform.resolvedExecutable).parent.path}\\uninstall_drivers.ps1');
      final fallback = File(r'installer\uninstall_drivers.ps1');
      final path = script.existsSync() ? script.path : fallback.path;
      final quoted = path.replaceAll("'", "''");
      await Process.start(
        'powershell',
        [
          '-NoProfile',
          '-ExecutionPolicy',
          'Bypass',
          '-Command',
          "Start-Process -FilePath powershell.exe -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-File','$quoted' -Verb RunAs",
        ],
        mode: ProcessStartMode.detached,
      );
    }
    await _closeWindow();
  }

  Future<void> _openSettings() async {
    final ctx = _nav.currentContext;
    if (ctx == null) return;
    await _refreshDrivers();
    _outputs = await PhoneSpeakers.listOutputs();
    if (_outputName.isEmpty || !_outputs.contains(_outputName)) {
      _outputName = PhoneSpeakers.pickDefault(_outputs);
    }
    if (mounted) setState(() {});
    await showGeneralDialog<void>(
      context: ctx,
      barrierDismissible: true,
      barrierLabel: 'Settings',
      barrierColor: const Color(0x66000000),
      transitionDuration: PadMotion.dialog,
      transitionBuilder: (context, animation, secondary, child) {
        final t = CurvedAnimation(parent: animation, curve: PadMotion.curve, reverseCurve: Curves.easeInCubic);
        return FadeTransition(
          opacity: t,
          child: ScaleTransition(scale: Tween<double>(begin: 0.98, end: 1).animate(t), child: child),
        );
      },
      pageBuilder: (context, _, __) {
        return StatefulBuilder(
          builder: (context, setLocal) {
            void apply(VoidCallback fn) {
              setState(fn);
              setLocal(() {});
            }
            final p = PadColors.of(context);
            final tabs = ['General', 'Controller', 'Audio', 'Connection', 'Drivers', 'About'];
            return Center(
            child: Dialog(
              backgroundColor: p.surface,
              surfaceTintColor: Colors.transparent,
              elevation: 18,
              insetPadding: const EdgeInsets.symmetric(horizontal: 48, vertical: 64),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22), side: BorderSide(color: p.line.withValues(alpha: 0.7))),
              child: LayoutBuilder(
                builder: (context, box) {
                  final w = box.maxWidth.clamp(420.0, 560.0);
                  final h = box.maxHeight.clamp(300.0, 460.0);
                  final slim = w < 500;
                  return SizedBox(
                    width: w,
                    height: h,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(20, 14, 8, 10),
                          child: Row(
                            children: [
                              Text('Settings', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, letterSpacing: -0.4, color: p.text)),
                              const Spacer(),
                              IconButton(onPressed: () => Navigator.pop(context), icon: Icon(Icons.close, color: p.secondary)),
                            ],
                          ),
                        ),
                        Divider(height: 1, color: p.line),
                        Expanded(
                          child: slim
                              ? Column(
                                  crossAxisAlignment: CrossAxisAlignment.stretch,
                                  children: [
                                    SizedBox(
                                      height: 48,
                                      child: ListView(
                                        scrollDirection: Axis.horizontal,
                                        padding: const EdgeInsets.symmetric(horizontal: 12),
                                        children: [
                                          for (var i = 0; i < tabs.length; i++)
                                            Padding(
                                              padding: const EdgeInsets.only(right: 6, top: 8),
                                              child: ChoiceChip(
                                                label: Text(tabs[i], style: TextStyle(color: p.text, fontSize: 13)),
                                                selected: _settingsTab == i,
                                                selectedColor: p.fill,
                                                backgroundColor: p.surface,
                                                side: BorderSide(color: p.line),
                                                onSelected: (_) => apply(() => _settingsTab = i),
                                              ),
                                            ),
                                        ],
                                      ),
                                    ),
                                    Expanded(child: _settingsBody(apply, p)),
                                  ],
                                )
                              : Row(
                                  crossAxisAlignment: CrossAxisAlignment.stretch,
                                  children: [
                                    SizedBox(
                                      width: 168,
                                      child: ListView(
                                        padding: const EdgeInsets.fromLTRB(10, 10, 10, 10),
                                        children: [
                                          for (var i = 0; i < tabs.length; i++)
                                            Padding(
                                              padding: const EdgeInsets.only(bottom: 4),
                                              child: Material(
                                                color: _settingsTab == i ? p.fill : Colors.transparent,
                                                borderRadius: BorderRadius.circular(10),
                                                child: InkWell(
                                                  borderRadius: BorderRadius.circular(10),
                                                  onTap: () => apply(() => _settingsTab = i),
                                                  child: Padding(
                                                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                                                    child: Text(
                                                      tabs[i],
                                                      style: TextStyle(
                                                        fontWeight: _settingsTab == i ? FontWeight.w600 : FontWeight.w500,
                                                        fontSize: 14,
                                                        color: _settingsTab == i ? p.text : p.secondary,
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ),
                                        ],
                                      ),
                                    ),
                                    VerticalDivider(width: 1, color: p.line),
                                    Expanded(child: _settingsBody(apply, p)),
                                  ],
                                ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
            );
          },
        );
      },
    );
  }

  Widget _settingsBody(void Function(VoidCallback fn) apply, PadColors p) {
    return Align(
      alignment: Alignment.topLeft,
      child: AnimatedSwitcher(
        duration: PadMotion.drop,
        switchInCurve: PadMotion.curve,
        child: SingleChildScrollView(
      key: ValueKey(_settingsTab),
      padding: const EdgeInsets.fromLTRB(22, 16, 22, 24),
      child: switch (_settingsTab) {
        0 => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const PadSection('General'),
              PadSwitchRow(title: 'Keep on top', subtitle: 'Stay above games while you play.', value: _alwaysOnTop, onChanged: (v) {
                unawaited(_toggleOnTop(v));
                apply(() {});
              }),
              const SizedBox(height: 12),
              const PadSection('Appearance'),
              PadMenu<ThemeMode>(
                value: _themeMode,
                hint: 'Appearance',
                items: const [
                  DropdownMenuItem(value: ThemeMode.system, child: Text('System')),
                  DropdownMenuItem(value: ThemeMode.light, child: Text('Light')),
                  DropdownMenuItem(value: ThemeMode.dark, child: Text('Dark')),
                ],
                onChanged: (mode) {
                  if (mode == null) return;
                  apply(() => _themeMode = mode);
                  _savePref('theme_mode', switch (mode) {
                    ThemeMode.light => 'light',
                    ThemeMode.dark => 'dark',
                    _ => 'system',
                  });
                },
              ),
            ],
          ),
        1 => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const PadSection('Controller'),
              PadSwitchRow(title: 'Invert look', subtitle: 'Flip the camera stick up and down.', value: _invertLook, onChanged: (v) {
                apply(() => _invertLook = v);
                _savePref('invert_look', v);
                _pushCfg();
              }),
              PadSliderRow(label: 'Look speed', value: _lookSens, min: 0.8, max: 3.2, onChanged: (v) => apply(() => _lookSens = v), onDone: () {
                _savePref('look_sens', _lookSens);
                _pushCfg();
              }),
              PadSliderRow(label: 'Move speed', value: _moveSens, min: 0.6, max: 1.6, onChanged: (v) => apply(() => _moveSens = v), onDone: () {
                _savePref('move_sens', _moveSens);
                _pushCfg();
              }),
              const SizedBox(height: 8),
              PadGhost(
                label: 'Recenter gyro',
                icon: Icons.filter_center_focus,
                onPressed: _connected ? _host.sendGyroRecenter : null,
              ),
            ],
          ),
        2 => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const PadSection('Audio'),
              Text('Keep both copies PC sound to the phone and leaves Windows playback alone. Phone only silences this PC until you turn Send PC sound off.', style: TextStyle(color: p.secondary, fontSize: 13)),
              const SizedBox(height: 12),
              PadSwitchRow(title: 'Play on this PC', subtitle: 'Play the phone microphone on this PC.', value: _hearLocal, onChanged: (v) {
                apply(() => _hearLocal = v);
                _setAudio(hearLocal: v);
              }),
              PadSwitchRow(
                title: 'Hear the phone',
                subtitle: 'Play the phone microphone through the Windows speakers or headset.',
                value: _phoneMic,
                onChanged: _connected ? (v) {
                  apply(() => _phoneMic = v);
                  _setAudio(phoneMic: v);
                } : null,
              ),
              PadSwitchRow(
                title: 'Send PC sound to the phone',
                subtitle: 'YouTube and games also play on the phone. Choose Keep both or Phone only.',
                value: _pcMic,
                onChanged: _connected && !_audioBusy ? (v) {
                  apply(() => _pcMic = v);
                  _setAudio(pcMic: v);
                } : null,
              ),
            ],
          ),
        3 => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const PadSection('Connection'),
              PadSwitchRow(title: 'Browser controller only', subtitle: 'Skip the installed app and open the web pad.', value: _browserOnly, onChanged: (v) {
                apply(() {
                  _browserOnly = v;
                  _host.browserOnly = v;
                  _joinUrl = _host.joinUrl;
                });
                _savePref('browser_only', v);
              }),
              const SizedBox(height: 8),
              Text('Current endpoint  ·  $_endpoint', style: TextStyle(color: p.secondary, fontSize: 13)),
            ],
          ),
        4 => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const PadSection('Drivers'),
              Text(
                'Already installed drivers are detected automatically. Install repairs a broken driver or adds a missing one.',
                style: TextStyle(color: p.secondary, height: 1.4, fontSize: 13),
              ),
              const SizedBox(height: 12),
              for (var i = 0; i < PadDrivers.all.length; i++) ...[
                _driverTile(p, PadDrivers.all[i], onChanged: () => apply(() {})),
                if (i != PadDrivers.all.length - 1) const SizedBox(height: 8),
              ],
              if (PadDrivers.all.any((d) => !_readyFor(d.id))) ...[
                const SizedBox(height: 12),
                PadGhost(
                  label: _driversBusy ? 'Working…' : 'Install all',
                  onPressed: _driversBusy
                      ? null
                      : () async {
                          await _installAllDrivers();
                          apply(() {});
                        },
                ),
              ],
              if (_status.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text(_status, style: TextStyle(color: p.secondary, fontSize: 12, height: 1.4)),
              ],
            ],
          ),
        _ => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const PadSection('About'),
              Text('Phone Pad', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: p.text)),
              const SizedBox(height: 4),
              Text('Version 1.0.3', style: TextStyle(color: p.secondary)),
              const SizedBox(height: 12),
              Text('Use your phone as an Xbox controller on the same Wi-Fi. Games see a virtual Xbox 360 pad.', style: TextStyle(height: 1.4, color: p.secondary)),
              const SizedBox(height: 16),
              const PadSection('Uninstall'),
              Text(
                'Removes Phone Pad, the virtual Xbox driver, and the virtual audio cable, and puts your microphone back.',
                style: TextStyle(color: p.secondary, height: 1.4, fontSize: 13),
              ),
              const SizedBox(height: 12),
              PadGhost(
                label: 'Uninstall Phone Pad',
                icon: Icons.delete_outline,
                onPressed: () => unawaited(_confirmUninstall()),
              ),
            ],
          ),
      },
    ),
    ),
    );
  }
}
