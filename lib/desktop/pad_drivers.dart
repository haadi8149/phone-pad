import 'package:flutter/widgets.dart';
import 'package:material_ui/material_ui.dart';

import 'speaker_sink.dart';
import 'vigem_pad.dart';

enum PadDriverId { xbox, audio }

class PadDriverInfo {
  final PadDriverId id;
  final String title;
  final String subtitle;
  final String permission;
  final bool important;
  final IconData icon;

  const PadDriverInfo({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.permission,
    required this.important,
    required this.icon,
  });
}

class PadDrivers {
  static const all = <PadDriverInfo>[
    PadDriverInfo(
      id: PadDriverId.xbox,
      title: 'Virtual Xbox controller',
      subtitle: 'Games on this PC see your phone as an Xbox pad.',
      permission: 'Windows will ask you to allow ViGEmBus 1.22.0.',
      important: true,
      icon: Icons.sports_esports_outlined,
    ),
    PadDriverInfo(
      id: PadDriverId.audio,
      title: 'Virtual audio cable',
      subtitle: 'Phone mic reaches Discord, WhatsApp, and Voice Recorder.',
      permission: 'Windows will ask you to allow the audio cable.',
      important: true,
      icon: Icons.graphic_eq,
    ),
  ];

  static Future<bool> installed(PadDriverId id) async {
    switch (id) {
      case PadDriverId.xbox:
        return DriverSetup.driverInstalled();
      case PadDriverId.audio:
        return PhoneSpeakers.installed;
    }
  }

  static Future<void> install(PadDriverId id, void Function(String) onStatus) async {
    switch (id) {
      case PadDriverId.xbox:
        await DriverSetup.downloadRequirements(onStatus);
        for (var i = 0; i < 40; i++) {
          if (await DriverSetup.driverInstalled()) return;
          await Future<void>.delayed(const Duration(seconds: 2));
          onStatus('Waiting for the Xbox driver to finish…');
        }
        throw StateError('The Xbox driver did not start. Windows shows a permission window for ViGEmBus. Approve it, then press Install again.');
      case PadDriverId.audio:
        onStatus('Starting the audio cable…');
        await PhoneSpeakers.ensureInstalled();
    }
  }
}
