import 'dart:async';
import 'dart:ffi';
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart';

import 'speaker_sink.dart';

/// Voice through the Windows speakers and headset.
/// PC mix is copied with WASAPI loopback so the headset stays the default device.
/// The wire format is 48 kHz mono 16-bit.
class VoiceIo {
  static const int wireRate = 48000;
  static const int _loopbackFlag = 0x00020000;
  static const int _silentFlag = 0x2;

  Pointer<Pointer>? _inHandle;
  Pointer<Pointer>? _outHandle;
  Pointer<Pointer>? _cableHandle;
  IAudioClient? _cableClient;
  IAudioRenderClient? _cableRender;
  int _cableBufFrames = 0;
  int _cableMixRate = 48000;
  int _cableMixCh = 2;
  bool _cableMixFloat = true;
  final List<_LoopTap> _taps = [];
  final List<Pointer<WAVEHDR>> _inHeaders = [];
  final List<Pointer<Uint8>> _inBuffers = [];
  final List<Pointer<WAVEHDR>> _outHeaders = [];
  final List<Pointer<Uint8>> _outBuffers = [];
  int _outIndex = 0;
  int _inRate = 48000;
  int _outRate = 48000;
  int _inChannels = 1;
  int _outChannels = 1;
  int _inFrameBytes = 1920;
  int _outFrameBytes = 1920;
  int _outWriteBytes = 1920;
  int _cableRate = 48000;
  int _cableChannels = 2;
  int _cableFrame = 1920;
  int _cableWrite = 1920;
  int _cableIndex = 0;
  bool _playReady = false;
  bool _cableRun = false;
  double _cableFade = 0;
  int _cableQuiet = 0;
  int _outTick = 0;
  final List<Pointer<WAVEHDR>> _cableHeaders = [];
  final List<Pointer<Uint8>> _cableBuffers = [];
  final BytesBuilder _cablePending = BytesBuilder(copy: false);
  Timer? _timer;
  final BytesBuilder _pending = BytesBuilder(copy: false);
  void Function(Uint8List pcm)? onMic;

  bool get isOpen => _inHandle != null || _outHandle != null || _taps.isNotEmpty || _cableHandle != null || _cableRender != null;
  bool get hasCapture => _taps.isNotEmpty || _inHandle != null;
  bool get hasCable => _cableHandle != null || _cableRender != null;

  void start(void Function(Uint8List pcm) onMicrophone, {bool preferCable = false, bool loopback = false, bool playback = true, bool tapCable = true, String playbackDevice = ''}) {
    if (isOpen) return;
    onMic = onMicrophone;
    try {
      CoInitializeEx(COINIT_APARTMENTTHREADED);
    } catch (_) {}
    if (playback) _openPlayback(avoidCable: true, prefer: playbackDevice);
    if (tapCable) _openCablePlayback();
    if (loopback || preferCable) {
      _openLoopback(preferCable);
    }
    if (_taps.isEmpty && preferCable) {
      _openCapture(preferCable: true);
    }
    if (_inHandle != null) {
      for (var i = 0; i < 6; i++) {
        _prepareIn();
      }
      waveInStart(HWAVEIN(_inHandle!.value));
    }
    if (_outHandle != null) {
      for (var i = 0; i < 6; i++) {
        _prepareOut();
      }
    }
    if (_cableHandle != null) {
      for (var i = 0; i < 8; i++) {
        _prepareCable();
      }
    }
    if (isOpen) {
      if (_cableRender != null) _primeCableSilence();
      _timer = Timer.periodic(const Duration(milliseconds: 10), (_) => _pump());
    }
  }

  void _openCablePlayback() {
    if (_openCableWasapi()) return;
    final caps = calloc<WAVEOUTCAPS>();
    final ids = <int>[];
    final count = waveOutGetNumDevs();
    for (var i = 0; i < count; i++) {
      if (waveOutGetDevCaps(i, caps, sizeOf<WAVEOUTCAPS>()) != 0) continue;
      final name = caps.ref.szPname.toLowerCase();
      if (name.contains('16ch')) continue;
      if (_cableScore(caps.ref.szPname) == 0) ids.add(i);
    }
    calloc.free(caps);
    for (final device in ids) {
      for (final rate in const [48000, 44100]) {
        for (final channels in const [2, 1]) {
          if (_tryCable(device, rate, channels)) return;
        }
      }
    }
  }

  bool _openCableWasapi() {
    try {
      CoInitializeEx(COINIT_APARTMENTTHREADED);
    } catch (_) {}
    try {
      final enumerator = createInstance<IMMDeviceEnumerator>(MMDeviceEnumerator);
      final collection = enumerator.enumAudioEndpoints(eRender, DEVICE_STATE(DEVICE_STATE_ACTIVE));
      if (collection == null) {
        enumerator.release();
        return false;
      }
      final count = collection.getCount();
      final flags = <int>[0, 0x80000000 | 0x08000000];
      final durations = <int>[2000000, 10000000, 0];
      for (var pass = 0; pass < 2; pass++) {
        for (var i = 0; i < count; i++) {
          final device = collection.item(i);
          if (device == null) continue;
          try {
            final name = _deviceName(device).toLowerCase();
            if (!PhoneSpeakers.isVirtual(name) || name.contains('16ch') || name.contains('16 ch') || name.contains('output')) continue;
            if (pass == 0 && name.contains('16')) continue;
            for (final duration in durations) {
              for (final flag in flags) {
                if (_tryCableClient(device, duration, flag)) {
                  collection.release();
                  enumerator.release();
                  return true;
                }
              }
            }
          } finally {
            device.release();
          }
        }
      }
      collection.release();
      enumerator.release();
    } catch (_) {}
    return false;
  }

  bool _tryCableClient(IMMDevice device, int duration, int flag) {
    IAudioClient? client;
    Pointer<WAVEFORMATEX>? mix;
    try {
      client = device.activate<IAudioClient>(CLSCTX_ALL, null);
      mix = client.getMixFormat();
      client.initialize(AUDCLNT_SHAREMODE_SHARED, flag, duration, 0, mix, null);
      _cableMixRate = mix.ref.nSamplesPerSec == 0 ? 48000 : mix.ref.nSamplesPerSec;
      _cableMixCh = mix.ref.nChannels == 0 ? 2 : mix.ref.nChannels;
      _cableMixFloat = _mixIsFloat(mix);
      _cableRate = _cableMixRate;
      CoTaskMemFree(mix);
      mix = null;
      _cableRender = client.getService<IAudioRenderClient>();
      _cableBufFrames = client.getBufferSize();
      _cableFrame = (_cableRate * 2 * 20) ~/ 1000;
      try {
        final volume = client.getService<ISimpleAudioVolume>();
        volume.setMute(false, nullptr.cast());
        volume.setMasterVolume(1.0, nullptr.cast());
      } catch (_) {}
      client.start();
      _cableClient = client;
      _primeCableSilence();
      return true;
    } catch (_) {
      try {
        client?.release();
      } catch (_) {}
      if (mix != null) {
        try {
          CoTaskMemFree(mix);
        } catch (_) {}
      }
      _cableRender = null;
      _cableClient = null;
      return false;
    }
  }

  bool _tryCable(int device, int rate, int channels) {
    final format = _format(rate, channels);
    _cableHandle = calloc<Pointer>();
    final ok = waveOutOpen(_cableHandle, device, format, 0, 0, CALLBACK_NULL);
    calloc.free(format);
    if (ok == 0) {
      _cableRate = rate;
      _cableChannels = channels;
      _cableFrame = (rate * 2 * 20) ~/ 1000;
      _cableWrite = _cableFrame * channels;
      return true;
    }
    calloc.free(_cableHandle!);
    _cableHandle = null;
    return false;
  }

  void _openLoopback(bool cableOnly) {
    try {
      CoInitializeEx(COINIT_APARTMENTTHREADED);
    } catch (_) {}
    try {
      final enumerator = createInstance<IMMDeviceEnumerator>(MMDeviceEnumerator);
      final seen = <String>{};
      void consider(IMMDevice? device) {
        if (device == null) return;
        try {
          final id = _deviceId(device);
          if (id.isEmpty || !seen.add(id)) return;
          final name = _deviceName(device);
          final lower = name.toLowerCase();
          if (PhoneSpeakers.isVirtual(name)) {
            if (!cableOnly || lower.contains('16ch') || lower.contains('16 ch')) return;
          }
          final tap = _tryLoop(device);
          if (tap != null) _taps.add(tap);
        } finally {
          device.release();
        }
      }

      consider(enumerator.getDefaultAudioEndpoint(eRender, eMultimedia));
      consider(enumerator.getDefaultAudioEndpoint(eRender, eConsole));
      consider(enumerator.getDefaultAudioEndpoint(eRender, eCommunications));
      final collection = enumerator.enumAudioEndpoints(eRender, DEVICE_STATE(DEVICE_STATE_ACTIVE));
      if (collection != null) {
        final count = collection.getCount();
        for (var i = 0; i < count; i++) {
          consider(collection.item(i));
        }
        collection.release();
      }
      enumerator.release();
    } catch (_) {}
  }

  String _deviceId(IMMDevice device) {
    try {
      final id = device.getId();
      try {
        return id.toDartString();
      } finally {
        CoTaskMemFree(id);
      }
    } catch (_) {
      return '';
    }
  }

  String _deviceProp(IMMDevice device, PROPERTYKEY pkey) {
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

  String _deviceName(IMMDevice device) {
    return [
      _deviceProp(device, PKEY_Device_FriendlyName),
      _deviceProp(device, PKEY_Device_DeviceDesc),
      _deviceProp(device, PKEY_DeviceInterface_FriendlyName),
    ].where((part) => part.isNotEmpty).join(' ');
  }

  _LoopTap? _tryLoop(IMMDevice device) {
    const flags = [
      0x00020000 | 0x80000000 | 0x08000000, // LOOPBACK | AUTOCONVERTPCM | SRC_DEFAULT_QUALITY
      0x00020000,
    ];
    const durations = [0, 500000];
    for (final duration in durations) {
    for (final flag in flags) {
      IAudioClient? client;
      Pointer<WAVEFORMATEX>? mix;
      try {
        client = device.activate<IAudioClient>(CLSCTX_ALL, null);
        mix = client.getMixFormat();
        client.initialize(AUDCLNT_SHAREMODE_SHARED, flag, duration, 0, mix, null);
        final tap = _LoopTap()
          ..client = client
          ..rate = mix.ref.nSamplesPerSec == 0 ? 48000 : mix.ref.nSamplesPerSec
          ..channels = mix.ref.nChannels == 0 ? 2 : mix.ref.nChannels
          ..bits = mix.ref.wBitsPerSample == 0 ? 32 : mix.ref.wBitsPerSample
          ..isFloat = _mixIsFloat(mix);
        CoTaskMemFree(mix);
        mix = null;
        tap.capture = client.getService<IAudioCaptureClient>();
        client.start();
        return tap;
      } catch (_) {
        try {
          client?.release();
        } catch (_) {}
        if (mix != null) {
          try {
            CoTaskMemFree(mix);
          } catch (_) {}
        }
      }
    }
    }
    return null;
  }

  bool _mixIsFloat(Pointer<WAVEFORMATEX> mix) {
    final tag = mix.ref.wFormatTag;
    if (tag == WAVE_FORMAT_IEEE_FLOAT) return true;
    if (tag == WAVE_FORMAT_PCM) return false;
    if (tag == WAVE_FORMAT_EXTENSIBLE) {
      final data1 = mix.cast<Uint8>().elementAt(24).cast<Uint32>().value;
      return data1 == 3;
    }
    return mix.ref.wBitsPerSample == 32;
  }

  void _openPlayback({bool avoidCable = false, String prefer = ''}) {
    const mapper = -1;
    for (final rate in const [48000, 44100, 16000]) {
      for (final channels in const [2, 1]) {
        if (_tryPlayback(mapper, rate, channels)) return;
      }
    }
    for (final device in _playbackIds(avoidCable: avoidCable, prefer: prefer)) {
      for (final rate in const [48000, 44100, 16000]) {
        for (final channels in const [2, 1]) {
          if (_tryPlayback(device, rate, channels)) return;
        }
      }
    }
  }

  List<int> _playbackIds({required bool avoidCable, String prefer = ''}) {
    final named = <({int id, String name})>[];
    final caps = calloc<WAVEOUTCAPS>();
    final count = waveOutGetNumDevs();
    for (var i = 0; i < count; i++) {
      if (waveOutGetDevCaps(i, caps, sizeOf<WAVEOUTCAPS>()) == 0) {
        named.add((id: i, name: caps.ref.szPname));
      }
    }
    calloc.free(caps);
    if (avoidCable) {
      named.removeWhere((d) => _cableScore(d.name) == 0);
    }
    if (prefer.isNotEmpty) {
      final p = prefer.toLowerCase();
      named.sort((a, b) {
        int score(String name) {
          final n = name.toLowerCase();
          if (n == p) return 0;
          if (n.contains(p) || p.contains(n)) return 1;
          return 2;
        }
        return score(a.name).compareTo(score(b.name));
      });
    }
    final ids = [for (final d in named) d.id];
    if (ids.isEmpty) ids.add(-1);
    return ids;
  }

  bool _tryPlayback(int device, int rate, int channels) {
    final format = _format(rate, channels);
    _outHandle = calloc<Pointer>();
    final ok = waveOutOpen(_outHandle, device, format, 0, 0, CALLBACK_NULL);
    calloc.free(format);
    if (ok == 0) {
      _outRate = rate;
      _outChannels = channels;
      _outFrameBytes = (rate * 2 * 20) ~/ 1000;
      _outWriteBytes = _outFrameBytes * channels;
      return true;
    }
    calloc.free(_outHandle!);
    _outHandle = null;
    return false;
  }

  void _openCapture({bool preferCable = false}) {
    final devices = _captureIds(preferCable: preferCable);
    for (final device in devices) {
      for (final rate in const [48000, 44100, 16000]) {
        for (final channels in const [2, 1]) {
          if (_tryCapture(device, rate, channels)) return;
        }
      }
    }
  }

  List<int> _captureIds({required bool preferCable}) {
    final named = <({int id, String name})>[];
    final caps = calloc<WAVEINCAPS>();
    final count = waveInGetNumDevs();
    for (var i = 0; i < count; i++) {
      if (waveInGetDevCaps(i, caps, sizeOf<WAVEINCAPS>()) == 0) {
        named.add((id: i, name: caps.ref.szPname));
      }
    }
    calloc.free(caps);
    if (preferCable) {
      named.removeWhere((d) => _cableScore(d.name) != 0);
    }
    return [for (final d in named) d.id];
  }

  int _cableScore(String name) {
    final s = name.toLowerCase();
    if (s.contains('cable') || s.contains('vb-audio')) return 0;
    if (s.contains('mix') || s.contains('stereo mix')) return 1;
    return 2;
  }

  bool _tryCapture(int device, int rate, int channels) {
    final format = _format(rate, channels);
    _inHandle = calloc<Pointer>();
    final ok = waveInOpen(_inHandle, device, format, 0, 0, CALLBACK_NULL);
    calloc.free(format);
    if (ok == 0) {
      _inRate = rate;
      _inChannels = channels;
      _inFrameBytes = (rate * channels * 2 * 20) ~/ 1000;
      return true;
    }
    calloc.free(_inHandle!);
    _inHandle = null;
    return false;
  }

  Pointer<WAVEFORMATEX> _format(int rate, int channels) {
    final format = calloc<WAVEFORMATEX>();
    format.ref
      ..wFormatTag = WAVE_FORMAT_PCM
      ..nChannels = channels
      ..nSamplesPerSec = rate
      ..wBitsPerSample = 16
      ..nBlockAlign = 2 * channels
      ..nAvgBytesPerSec = rate * 2 * channels
      ..cbSize = 0;
    return format;
  }

  void play(Uint8List pcm) {
    if (pcm.isEmpty) return;
    final even = pcm.length & ~1;
    if (even < 2) return;
    final aligned = (pcm.offsetInBytes == 0 && even == pcm.length)
        ? pcm
        : Uint8List.fromList(pcm.sublist(0, even));
    _feedCable(aligned);
    if (_outHandle == null) return;
    _pending.add(_resample(aligned, wireRate, _outRate));
    if (!_playReady && _pending.length >= _outFrameBytes * 4) _playReady = true;
    if (_pending.length > _outFrameBytes * 20) {
      final extra = _pending.toBytes();
      _pending.clear();
      _pending.add(extra.sublist(extra.length - _outFrameBytes * 6));
    }
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
    for (final tap in _taps) {
      try {
        tap.client?.stop();
      } catch (_) {}
      try {
        tap.capture?.release();
      } catch (_) {}
      try {
        tap.client?.release();
      } catch (_) {}
    }
    _taps.clear();
    final input = _inHandle;
    if (input != null && input.value != nullptr) {
      waveInStop(HWAVEIN(input.value));
      waveInReset(HWAVEIN(input.value));
      for (var i = 0; i < _inHeaders.length; i++) {
        waveInUnprepareHeader(HWAVEIN(input.value), _inHeaders[i], sizeOf<WAVEHDR>());
        calloc.free(_inHeaders[i]);
        calloc.free(_inBuffers[i]);
      }
      waveInClose(HWAVEIN(input.value));
    }
    final output = _outHandle;
    if (output != null && output.value != nullptr) {
      waveOutReset(HWAVEOUT(output.value));
      for (var i = 0; i < _outHeaders.length; i++) {
        waveOutUnprepareHeader(HWAVEOUT(output.value), _outHeaders[i], sizeOf<WAVEHDR>());
        calloc.free(_outHeaders[i]);
        calloc.free(_outBuffers[i]);
      }
      waveOutClose(HWAVEOUT(output.value));
    }
    if (_inHandle != null) calloc.free(_inHandle!);
    if (_outHandle != null) calloc.free(_outHandle!);
    final cable = _cableHandle;
    if (cable != null && cable.value != nullptr) {
      waveOutReset(HWAVEOUT(cable.value));
      for (var i = 0; i < _cableHeaders.length; i++) {
        waveOutUnprepareHeader(HWAVEOUT(cable.value), _cableHeaders[i], sizeOf<WAVEHDR>());
        calloc.free(_cableHeaders[i]);
        calloc.free(_cableBuffers[i]);
      }
      waveOutClose(HWAVEOUT(cable.value));
    }
    if (_cableHandle != null) calloc.free(_cableHandle!);
    try {
      _cableClient?.stop();
    } catch (_) {}
    try {
      _cableRender?.release();
    } catch (_) {}
    try {
      _cableClient?.release();
    } catch (_) {}
    _cableClient = null;
    _cableRender = null;
    _cableBufFrames = 0;
    _inHandle = null;
    _outHandle = null;
    _cableHandle = null;
    _inHeaders.clear();
    _inBuffers.clear();
    _outHeaders.clear();
    _outBuffers.clear();
    _cableHeaders.clear();
    _cableBuffers.clear();
    _pending.clear();
    _cablePending.clear();
    _playReady = false;
    _cableRun = false;
    _cableFade = 0;
    _cableQuiet = 0;
    _outTick = 0;
  }

  void _prepareIn() {
    final buffer = calloc<Uint8>(_inFrameBytes);
    final header = calloc<WAVEHDR>();
    header.ref
      ..lpData = PSTR(buffer.cast())
      ..dwBufferLength = _inFrameBytes;
    waveInPrepareHeader(HWAVEIN(_inHandle!.value), header, sizeOf<WAVEHDR>());
    waveInAddBuffer(HWAVEIN(_inHandle!.value), header, sizeOf<WAVEHDR>());
    _inHeaders.add(header);
    _inBuffers.add(buffer);
  }

  void _prepareOut() {
    final buffer = calloc<Uint8>(_outWriteBytes);
    final header = calloc<WAVEHDR>();
    header.ref
      ..lpData = PSTR(buffer.cast())
      ..dwBufferLength = _outWriteBytes
      ..dwFlags = 1;
    waveOutPrepareHeader(HWAVEOUT(_outHandle!.value), header, sizeOf<WAVEHDR>());
    _outHeaders.add(header);
    _outBuffers.add(buffer);
  }

  void _prepareCable() {
    final buffer = calloc<Uint8>(_cableWrite);
    final header = calloc<WAVEHDR>();
    header.ref
      ..lpData = PSTR(buffer.cast())
      ..dwBufferLength = _cableWrite
      ..dwFlags = 1;
    waveOutPrepareHeader(HWAVEOUT(_cableHandle!.value), header, sizeOf<WAVEHDR>());
    _cableHeaders.add(header);
    _cableBuffers.add(buffer);
  }

  static const int _cablePreBytes = 48000 * 2 * 40 ~/ 1000; // 40ms
  static const int _cableHoldBytes = 48000 * 2 * 20 ~/ 1000; // 20ms

  void _feedCable(Uint8List pcm) {
    if ((_cableHandle == null && _cableRender == null) || pcm.isEmpty) return;
    final data = _cableRender != null ? pcm : _resample(pcm, wireRate, _cableRate);
    _cablePending.add(data);
    if (!_cableRun && _cablePending.length >= _cablePreBytes) _cableRun = true;
    final cap = _cableRender != null ? wireRate : _cableFrame * 12;
    if (_cablePending.length > cap) {
      final extra = _cablePending.toBytes();
      _cablePending.clear();
      _cablePending.add(extra.sublist(extra.length - cap ~/ 2));
    }
  }

  void _primeCableSilence() {
    final client = _cableClient;
    final render = _cableRender;
    if (client == null || render == null || _cableBufFrames < 8) return;
    try {
      final padding = client.getCurrentPadding();
      final keep = max(8, (_cableMixRate * 50) ~/ 1000);
      var want = keep - padding;
      if (want < 1) return;
      final free = _cableBufFrames - padding;
      if (want > free) want = free;
      if (want < 1) return;
      final ptr = render.getBuffer(want);
      if (ptr.address == 0) return;
      if (_cableMixFloat) {
        ptr.cast<Float>().asTypedList(want * _cableMixCh).fillRange(0, want * _cableMixCh, 0);
      } else {
        ptr.asTypedList(want * _cableMixCh * 2).fillRange(0, want * _cableMixCh * 2, 0);
      }
      render.releaseBuffer(want, 0);
    } catch (_) {}
  }

  void _pump() {
    _pumpLoopback();
    _pumpCableWasapi();
    const done = 0x00000001;
    final input = _inHandle;
    if (input != null) {
      for (var i = 0; i < _inHeaders.length; i++) {
        final header = _inHeaders[i];
        if ((header.ref.dwFlags & done) == 0) continue;
        final count = header.ref.dwBytesRecorded;
        if (count > 1) {
          final captured = Uint8List.fromList(_inBuffers[i].asTypedList(count));
          onMic?.call(_resample(_toMono(captured), _inRate, wireRate));
        }
        header.ref.dwFlags = 0;
        header.ref.dwBytesRecorded = 0;
        waveInAddBuffer(HWAVEIN(input.value), header, sizeOf<WAVEHDR>());
      }
    }
    _outTick++;
    if (_outHandle != null && _playReady && _outTick.isEven && _pending.length >= _outFrameBytes) {
      final header = _outHeaders[_outIndex];
      if ((header.ref.dwFlags & 0x10) == 0) {
        final bytes = _pending.toBytes();
        final chunk = bytes.sublist(0, _outFrameBytes);
        _pending.clear();
        if (bytes.length > _outFrameBytes) _pending.add(bytes.sublist(_outFrameBytes));
        final out = _outChannels == 2 ? _upmix(chunk) : chunk;
        _outBuffers[_outIndex].asTypedList(_outWriteBytes).setAll(0, out);
        header.ref.dwBufferLength = _outWriteBytes;
        waveOutWrite(HWAVEOUT(_outHandle!.value), header, sizeOf<WAVEHDR>());
        _outIndex = (_outIndex + 1) % _outHeaders.length;
      }
    } else if (_playReady && _pending.length < _outFrameBytes) {
      var queued = false;
      for (final header in _outHeaders) {
        if ((header.ref.dwFlags & 0x10) != 0) {
          queued = true;
          break;
        }
      }
      if (!queued) _playReady = false;
    }
    if (_cableHandle != null && _cablePending.length >= _cableFrame && _cableHeaders.isNotEmpty) {
      final header = _cableHeaders[_cableIndex];
      if ((header.ref.dwFlags & 0x10) == 0) {
        final bytes = _cablePending.toBytes();
        final chunk = bytes.sublist(0, _cableFrame);
        _cablePending.clear();
        if (bytes.length > _cableFrame) _cablePending.add(bytes.sublist(_cableFrame));
        final out = _cableChannels == 2 ? _upmix(chunk) : chunk;
        _cableBuffers[_cableIndex].asTypedList(_cableWrite).setAll(0, out);
        header.ref.dwBufferLength = _cableWrite;
        waveOutWrite(HWAVEOUT(_cableHandle!.value), header, sizeOf<WAVEHDR>());
        _cableIndex = (_cableIndex + 1) % _cableHeaders.length;
      }
    }
  }

  void _pumpCableWasapi() {
    final client = _cableClient;
    final render = _cableRender;
    if (client == null || render == null || _cableBufFrames < 8) return;
    try {
      final padding = client.getCurrentPadding();
      final free = _cableBufFrames - padding;
      final keep = max(8, (_cableMixRate * 50) ~/ 1000);
      final slice = max(1, (_cableMixRate * 20) ~/ 1000);
      var want = keep - padding;
      if (want < 1) return;
      if (want > free) want = free;
      if (want > slice) want = slice;
      if (want < 1) return;
      final ptr = render.getBuffer(want);
      if (ptr.address == 0) return;
      final bytes = _cablePending.isEmpty ? Uint8List(0) : _cablePending.toBytes();
      final srcFrames = bytes.length ~/ 2;
      if (!_cableRun && srcFrames * 2 >= _cablePreBytes) _cableRun = true;
      final hold = _cableHoldBytes ~/ 2;
      var takeSrc = 0;
      if (_cableRun) {
        takeSrc = max(0, srcFrames - hold);
        final need = max(1, (want * wireRate) ~/ _cableMixRate);
        if (takeSrc > need) takeSrc = need;
      }
      final fadeStep = 1.0 / max(1, (_cableMixRate * 0.012).round());
      final ch = _cableMixCh;
      if (_cableMixFloat) {
        final floats = ptr.cast<Float>().asTypedList(want * ch);
        floats.fillRange(0, floats.length, 0);
        for (var i = 0; i < want; i++) {
          final i0 = (i * wireRate) ~/ _cableMixRate;
          var sample = 0.0;
          if (i0 < takeSrc) {
            final s0 = bytes[i0 * 2] | (bytes[i0 * 2 + 1] << 8);
            sample = (s0 >= 0x8000 ? s0 - 0x10000 : s0) / 32768.0;
            _cableFade = min(1.0, _cableFade + fadeStep);
            sample *= _cableFade;
          } else {
            _cableFade = max(0.0, _cableFade - fadeStep);
          }
          if (sample == 0) continue;
          final base = i * ch;
          floats[base] = sample;
          if (ch > 1) floats[base + 1] = sample;
        }
      } else {
        final out = ptr.asTypedList(want * ch * 2);
        out.fillRange(0, out.length, 0);
        for (var i = 0; i < want; i++) {
          final i0 = (i * wireRate) ~/ _cableMixRate;
          if (i0 >= takeSrc) {
            _cableFade = max(0.0, _cableFade - fadeStep);
            continue;
          }
          _cableFade = min(1.0, _cableFade + fadeStep);
          var s0 = bytes[i0 * 2] | (bytes[i0 * 2 + 1] << 8);
          if (s0 >= 0x8000) s0 -= 0x10000;
          final scaled = (s0 * _cableFade).round().clamp(-32768, 32767) & 0xFFFF;
          final b0 = scaled & 0xFF;
          final b1 = (scaled >> 8) & 0xFF;
          final base = i * ch * 2;
          out[base] = b0;
          out[base + 1] = b1;
          if (ch > 1) {
            out[base + 2] = b0;
            out[base + 3] = b1;
          }
        }
      }
      render.releaseBuffer(want, 0);
      if (takeSrc > 0) {
        _cableQuiet = 0;
        _cablePending.clear();
        final take = min(bytes.length, takeSrc * 2);
        if (bytes.length > take) _cablePending.add(bytes.sublist(take));
      } else {
        _cableQuiet++;
        if (_cableQuiet > 10) {
          _cableRun = false;
          _cableFade = 0;
        }
      }
    } catch (_) {}
  }

  void _pumpLoopback() {
    if (_taps.isEmpty) return;
    Uint8List? mix;
    for (final tap in _taps) {
      final chunk = _drainTap(tap);
      if (chunk == null || chunk.isEmpty) continue;
      mix = mix == null ? chunk : _mixPcm(mix, chunk);
    }
    if (mix != null && mix.isNotEmpty) onMic?.call(mix);
  }

  Uint8List? _drainTap(_LoopTap tap) {
    final capture = tap.capture;
    if (capture == null) return null;
    final builder = BytesBuilder(copy: false);
    try {
      while (true) {
        final frames = capture.getNextPacketSize();
        if (frames == 0) break;
        final data = calloc<Pointer<Uint8>>();
        final nframes = calloc<Uint32>();
        final flags = calloc<Uint32>();
        try {
          capture.getBuffer(data, nframes, flags, null, null);
          final count = nframes.value;
          if (count > 0 && data.value != nullptr && (flags.value & _silentFlag) == 0) {
            final bytesPerFrame = max(1, tap.channels * (tap.bits ~/ 8));
            final raw = Uint8List.fromList(data.value.asTypedList(count * bytesPerFrame));
            builder.add(_resample(_loopToMono(raw, tap), tap.rate, wireRate));
          }
          capture.releaseBuffer(count);
          if (builder.length >= 1920) break;
        } finally {
          calloc.free(data);
          calloc.free(nframes);
          calloc.free(flags);
        }
      }
    } catch (_) {}
    if (builder.isEmpty) return null;
    return builder.toBytes();
  }

  Uint8List _mixPcm(Uint8List a, Uint8List b) {
    final n = min(a.length, b.length) & ~1;
    final out = Uint8List(max(a.length, b.length));
    out.setAll(0, a.length >= b.length ? a : b);
    for (var i = 0; i < n; i += 2) {
      final s = a[i] | (a[i + 1] << 8);
      final t = b[i] | (b[i + 1] << 8);
      final sa = s >= 0x8000 ? s - 0x10000 : s;
      final sb = t >= 0x8000 ? t - 0x10000 : t;
      final mixed = (sa + sb).clamp(-32768, 32767);
      final u = mixed & 0xFFFF;
      out[i] = u & 0xFF;
      out[i + 1] = (u >> 8) & 0xFF;
    }
    return out;
  }

  Uint8List _loopToMono(Uint8List raw, _LoopTap tap) {
    if (tap.isFloat) {
      final floats = Float32List.view(raw.buffer, raw.offsetInBytes, raw.lengthInBytes ~/ 4);
      final frames = floats.length ~/ tap.channels;
      if (frames <= 0) return Uint8List(0);
      final mono = Int16List(frames);
      final ch = min(2, tap.channels);
      for (var i = 0; i < frames; i++) {
        var sum = 0.0;
        for (var c = 0; c < ch; c++) {
          sum += floats[i * tap.channels + c];
        }
        mono[i] = ((sum / ch) * 32767).clamp(-32768, 32767).round();
      }
      return Uint8List.view(mono.buffer, mono.offsetInBytes, mono.length * 2);
    }
    _inChannels = tap.channels;
    return _toMono(raw);
  }

  Uint8List _upmix(Uint8List mono) {
    final stereo = Uint8List(mono.length * 2);
    for (var i = 0; i < mono.length; i += 2) {
      stereo[i * 2] = mono[i];
      stereo[i * 2 + 1] = mono[i + 1];
      stereo[i * 2 + 2] = mono[i];
      stereo[i * 2 + 3] = mono[i + 1];
    }
    return stereo;
  }

  Uint8List _toMono(Uint8List pcm) {
    if (_inChannels != 2 || pcm.length < 4) return pcm;
    final stereo = Int16List.view(pcm.buffer, pcm.offsetInBytes, pcm.lengthInBytes ~/ 2);
    final mono = Int16List(stereo.length ~/ 2);
    for (var i = 0; i < mono.length; i++) {
      mono[i] = ((stereo[i * 2] + stereo[i * 2 + 1]) ~/ 2);
    }
    return Uint8List.view(mono.buffer);
  }

  Uint8List _resample(Uint8List pcm, int from, int to) {
    if (from == to || pcm.length < 4) return pcm;
    final input = Int16List.view(pcm.buffer, pcm.offsetInBytes, pcm.lengthInBytes ~/ 2);
    final outLen = max(1, (input.length * to / from).floor());
    final out = Int16List(outLen);
    for (var i = 0; i < outLen; i++) {
      final src = i * from / to;
      final i0 = src.floor().clamp(0, input.length - 1);
      final i1 = min(i0 + 1, input.length - 1);
      final t = src - i0;
      out[i] = (input[i0] * (1 - t) + input[i1] * t).round();
    }
    return Uint8List.view(out.buffer);
  }
}

class _LoopTap {
  IAudioClient? client;
  IAudioCaptureClient? capture;
  int rate = 48000;
  int channels = 2;
  int bits = 32;
  bool isFloat = true;
}
