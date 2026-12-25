import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:signals_flutter/signals_flutter.dart';

const double minVibeRenderScale = 0.25;
const double maxVibeRenderScale = 0.50;

final FlutterSignal<bool> vibeVisibleSignal = signal(true);
final FlutterSignal<double> vibeRenderScaleSignal = signal(0.50);
final ReadonlySignal<bool> _desktopBlurDisabled = computed(() => false);
ReadonlySignal<bool> get blurEffectsEnabledSignal =>
    Platform.isAndroid ? vibeVisibleSignal : _desktopBlurDisabled;

enum ProgressAppearance { standard, android, visualizer }

final FlutterSignal<ProgressAppearance> progressAppearanceSignal = signal(
  ProgressAppearance.standard,
);
File? _progressPreferences;
Future<void> _progressWrite = Future.value();
Future<void> loadProgressAppearance(String directory) async {
  _progressPreferences = File(
    '$directory${Platform.pathSeparator}progress-appearance.txt',
  );
  try {
    final name = await _progressPreferences!.readAsString();
    progressAppearanceSignal.value = ProgressAppearance.values.firstWhere(
      (v) => v.name == name.trim(),
      orElse: () => ProgressAppearance.standard,
    );
  } on FileSystemException catch (_) {}
}

Future<void> setProgressAppearance(ProgressAppearance value) {
  progressAppearanceSignal.value = value;
  return _progressWrite = _progressWrite.then((_) async {
    try {
      await _progressPreferences?.writeAsString(value.name, flush: true);
    } on FileSystemException catch (e) {
      debugPrint('Progress appearance save failed: $e');
    }
  });
}

enum LyricsAlignment { left, center, right }

final FlutterSignal<LyricsAlignment> lyricsAlignmentSignal = signal(
  LyricsAlignment.center,
);
File? _lyricsAlignmentFile;
Future<void> _lyricsAlignmentWrite = Future.value();

Future<void> loadLyricsAlignment(String directory) async {
  final file = File.fromUri(
    Directory(directory).uri.resolve('lyrics-alignment.txt'),
  );
  _lyricsAlignmentFile = file;
  try {
    final name = (await file.readAsString()).trim();
    lyricsAlignmentSignal.value = LyricsAlignment.values.firstWhere(
      (value) => value.name == name,
      orElse: () => LyricsAlignment.center,
    );
  } on FileSystemException catch (_) {
    lyricsAlignmentSignal.value = LyricsAlignment.center;
  }
}

Future<void> setLyricsAlignment(LyricsAlignment value) {
  lyricsAlignmentSignal.value = value;
  return _lyricsAlignmentWrite = _lyricsAlignmentWrite.then((_) async {
    try {
      await _lyricsAlignmentFile?.writeAsString(value.name, flush: true);
    } on FileSystemException catch (e) {
      debugPrint('Lyrics alignment save failed: $e');
    }
  });
}

final FlutterSignal<bool> compactNavigationSignal = signal(false);
File? _navigationFile;
Future<void> _navigationWrite = Future.value();
Future<void> loadCompactNavigation(String directory) async {
  final file = File.fromUri(
    Directory(directory).uri.resolve('compact-navigation.txt'),
  );
  _navigationFile = file;
  try {
    compactNavigationSignal.value =
        (await file.readAsString()).trim() == 'true';
  } on FileSystemException catch (_) {
    compactNavigationSignal.value = false;
  }
}

Future<void> setCompactNavigation({required bool compact}) {
  compactNavigationSignal.value = compact;
  final file = _navigationFile;
  return _navigationWrite = _navigationWrite.then((_) async {
    try {
      await file?.writeAsString(compact.toString(), flush: true);
    } on FileSystemException catch (e) {
      debugPrint('Navigation preference save failed: $e');
    }
  });
}
