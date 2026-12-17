import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../assembled_pad.dart';
import '../pad_state.dart';

class XboxPreview extends StatelessWidget {
  final ValueListenable<PadFrame> live;
  const XboxPreview({super.key, required this.live});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<PadFrame>(
      valueListenable: live,
      builder: (context, frame, _) => AssembledPad(frame: frame),
    );
  }
}
