import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:yayma/src/features/core/views/widgets/audio_settings.dart';
import 'package:yayma/src/features/playback/providers/playback_provider.dart';

Future<void> openEqualizerPage(BuildContext context) async {
  unawaited(refreshEqualizer());
  unawaited(refreshAudioEffects());

  await Navigator.of(
    context,
  ).push<void>(MaterialPageRoute<void>(builder: (_) => const EqualizerPage()));
}
