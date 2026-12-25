import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:signals_flutter/signals_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:yayma/src/app/init.dart';
import 'package:yayma/src/app/session.dart';
import 'package:yayma/src/features/auth/views/yandex_id_view.dart';
import 'package:yayma/src/features/core/providers/navigation_provider.dart';
import 'package:yayma/src/features/core/providers/notification_provider.dart';
import 'package:yayma/src/features/core/providers/visual_effects_provider.dart';
import 'package:yayma/src/features/core/services/global_hotkey_service.dart';
import 'package:yayma/src/features/core/services/rust_bridge.dart';
import 'package:yayma/src/features/core/theme/app_tokens.dart';
import 'package:yayma/src/features/core/views/widgets/audio_quality_sheet.dart';
import 'package:yayma/src/features/core/views/widgets/choice_sheet.dart';
import 'package:yayma/src/features/core/views/widgets/common_ui.dart';
import 'package:yayma/src/features/core/views/widgets/responsive.dart';
import 'package:yayma/src/features/core/views/widgets/rust_cached_image.dart';
import 'package:yayma/src/features/core/views/widgets/smooth_scroll.dart';
import 'package:yayma/src/features/library/providers/library_provider.dart';
import 'package:yayma/src/features/playback/providers/lyrics_provider.dart';
import 'package:yayma/src/features/playback/providers/playback_provider.dart'
    show PlaybackController, audioQualitySignal;
import 'package:yayma/src/features/settings/views/ai_content_reduction_setting.dart';
import 'package:yayma/src/features/settings/views/lyrics_providers_dialog.dart';
import 'package:yayma/src/features/settings/views/update_dialog.dart';
import 'package:yayma/src/rust/api/audio_fx.dart' as audio_settings;
import 'package:yayma/src/rust/api/content.dart' as rust;
import 'package:yayma/src/rust/api/models.dart' show AudioQuality;
import 'package:yayma/src/rust/api/recommendations.dart' as recommendations;
import 'package:yayma/src/rust/api/simple.dart' as simple;

class SettingsView extends StatefulWidget {
  const SettingsView({super.key});

  @override
  State<SettingsView> createState() => _SettingsViewState();
}

class _SettingsViewState extends State<SettingsView> {
  late final FutureSignal<bool> _adultContentSignal;
  late final FutureSignal<String?> _pathSignal;
  late final FutureSignal<String> _formatSignal;
  late final FutureSignal<int> _cacheSizeSignal;
  late final FutureSignal<int> _trackCacheSizeSignal;
  late final FutureSignal<String> _versionSignal;
  late final FutureSignal<bool> _customTitlebarSignal;
  late final FutureSignal<bool> _autoHideNavbarSignal;
  late final FutureSignal<bool> _closeToTraySignal;
  late final FutureSignal<bool> _updateCheckSignal;
  final _scrollController = SmoothScrollController(debugLabel: 'settings');

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    if (Platform.isAndroid) {
      unawaited(refreshLyricsProviderSettings());
    }
    _adultContentSignal = futureSignal(
      () async =>
          await runRustFetch(
            (ctx) => audio_settings.getAdultContentEnabled(ctx: ctx),
          ) ??
          true,
    );
    _formatSignal = futureSignal(() async {
      final ctx = appContextSignal.value;
      return ctx == null ? 'auto' : await rust.getDownloadFormat(ctx: ctx);
    });
    _pathSignal = futureSignal(() async {
      final ctx = appContextSignal.value;
      if (ctx == null) return null;
      return await rust.getDownloadPath(ctx: ctx);
    });
    _cacheSizeSignal = futureSignal(() async {
      final ctx = appContextSignal.value;
      if (ctx == null) return 0;
      return await simple.getCacheSize(ctx: ctx);
    });
    _trackCacheSizeSignal = futureSignal(() async {
      final ctx = appContextSignal.value;
      if (ctx == null) return 0;
      return await simple.getTrackCacheSize(ctx: ctx);
    });
    _versionSignal = futureSignal(() async {
      return await simple.getAppVersion();
    });
    _customTitlebarSignal = futureSignal(() async {
      final ctx = appContextSignal.value;
      if (ctx == null) return true;
      return await simple.isCustomTitlebarEnabled(ctx: ctx);
    });
    _autoHideNavbarSignal = futureSignal(
      () => Future.value(autoHideNavbarSignal.value),
    );
    _closeToTraySignal = futureSignal(
      () => Future.value(closeToTraySignal.value),
    );
    _updateCheckSignal = futureSignal(() async {
      final ctx = appContextSignal.value;
      if (ctx == null) return true;
      return await simple.isUpdateCheckEnabled(ctx: ctx);
    });
  }

  Future<void> _toggleCustomTitlebar(bool enabled) async {
    final ctx = appContextSignal.value;
    if (ctx != null) {
      await simple.setCustomTitlebarEnabled(ctx: ctx, enabled: enabled);
      unawaited(_customTitlebarSignal.refresh());
      showAppSuccess('Изменения вступят в силу после перезапуска приложения');
    }
  }

  Future<void> _toggleAutoHideNavbar(bool enabled) async {
    final ctx = appContextSignal.value;
    if (ctx != null) {
      await simple.setAutoHideNavbarEnabled(ctx: ctx, enabled: enabled);
      autoHideNavbarSignal.value = enabled;
      unawaited(_autoHideNavbarSignal.refresh());
    }
  }

  Future<void> _toggleCloseToTray(bool enabled) async {
    final ctx = appContextSignal.value;
    if (ctx != null) {
      await simple.setCloseToTrayEnabled(ctx: ctx, enabled: enabled);
      closeToTraySignal.value = enabled;
      unawaited(_closeToTraySignal.refresh());
    }
  }

  Future<void> _toggleUpdateCheck(bool enabled) async {
    final ctx = appContextSignal.value;
    if (ctx != null) {
      await simple.setUpdateCheckEnabled(ctx: ctx, enabled: enabled);
      unawaited(_updateCheckSignal.refresh());
    }
  }

  Future<void> _toggleVibeVisibility(bool enabled) async {
    vibeVisibleSignal.value = enabled;
    final ctx = appContextSignal.value;
    if (ctx != null) {
      await simple.setVibeAnimationEnabled(ctx: ctx, enabled: enabled);
    }
  }

  Future<void> _saveVibeRenderScale(double scale) async {
    final normalized = scale.clamp(minVibeRenderScale, maxVibeRenderScale);
    vibeRenderScaleSignal.value = normalized;
    final ctx = appContextSignal.value;
    if (ctx != null) {
      await simple.setVibeRenderScale(ctx: ctx, scale: normalized);
    }
  }

  Future<void> _pickPath() async {
    final result = await FilePicker.getDirectoryPath();
    if (result != null) {
      final ctx = appContextSignal.value;
      if (ctx != null) {
        await rust.setDownloadPath(ctx: ctx, path: result);
        unawaited(_pathSignal.refresh());
      }
    }
  }

  String _formatBytes(int bytes) {
    if (bytes <= 0) return '0 Б';
    const suffixes = ['Б', 'КБ', 'МБ', 'ГБ', 'ТБ'];
    var i = 0;
    var size = bytes.toDouble();
    while (size >= 1024 && i < suffixes.length - 1) {
      size /= 1024;
      i++;
    }
    return '${size.toStringAsFixed(1)} ${suffixes[i]}';
  }

  Future<void> _clearCache() async {
    final ctx = appContextSignal.value;
    if (ctx == null) return;
    await simple.clearCache(ctx: ctx);
    unawaited(_cacheSizeSignal.refresh());
    showAppSuccess('Кэш успешно очищен');
  }

  Future<void> _clearTrackCache() async {
    final ctx = appContextSignal.value;
    if (ctx == null) return;
    await simple.clearTrackCache(ctx: ctx);
    unawaited(_trackCacheSizeSignal.refresh());
    // Also notify the downloaded tracks signal
    unawaited(refreshDownloadedTracks());
    showAppSuccess('Скачанные треки успешно удалены');
  }

  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final isNarrow = screenWidth < 600;

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: ScrollHeader(
        header: Platform.isAndroid
            ? const Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: AppSpacing.md,
                  vertical: 8,
                ),
                child: Row(
                  children: [
                    MobileBackButton(onPressed: closeMobileSettings),
                    SizedBox(width: 8),
                    Expanded(child: CommonPageTitle(title: 'Настройки')),
                  ],
                ),
              )
            : const SizedBox.shrink(),
        body: Builder(
          builder: (bodyContext) => CustomScrollView(
            controller: _scrollController,
            slivers: [
              if (Platform.isAndroid)
                SliverToBoxAdapter(
                  child: SizedBox(height: bodyContext.headerInset),
                ),
              if (!Platform.isAndroid)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      isNarrow ? 20 : 40,
                      isNarrow ? 16 : 40,
                      isNarrow ? 20 : 40,
                      isNarrow ? 20 : 40,
                    ),
                    child: const CommonPageTitle(title: 'Настройки'),
                  ),
                ),
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: Platform.isAndroid
                        ? AppSpacing.md
                        : context.horizontalPadding,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (Platform.isAndroid)
                        SignalBuilder(
                          builder: (context) {
                            final account = accountSignal();
                            if (account == null) {
                              return const SizedBox.shrink();
                            }
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const _SectionTitle(title: 'Аккаунт'),
                                const SizedBox(height: 20),
                                _SettingItem(
                                  icon: Icons.person_rounded,
                                  leading: ClipOval(
                                    child: RustCachedImage(
                                      imageUrl: account.avatarUrl,
                                      width: 36,
                                      height: 36,
                                      placeholder: const Icon(
                                        Icons.person_rounded,
                                      ),
                                      errorWidget: const Icon(
                                        Icons.person_rounded,
                                      ),
                                    ),
                                  ),
                                  title:
                                      account.displayName ??
                                      account.fullName ??
                                      account.login,
                                  subtitle: account.login,
                                  trailing: const SizedBox.shrink(),
                                ),
                                _SettingItem(
                                  icon: Icons.badge_outlined,
                                  title: 'Управление аккаунтом',
                                  subtitle: 'Яндекс ID',
                                  onTap: () => Navigator.push<void>(
                                    context,
                                    MaterialPageRoute<void>(
                                      builder: (_) =>
                                          const YandexIdView(fullscreen: true),
                                    ),
                                  ),
                                ),
                                _SettingItem(
                                  icon: Icons.logout_rounded,
                                  title: 'Выйти из аккаунта',
                                  subtitle:
                                      'Завершить сеанс на этом устройстве',
                                  onTap: () async {
                                    final confirmed = await showDialog<bool>(
                                      useRootNavigator: !Platform.isAndroid,
                                      context: context,
                                      builder: (dialog) => AlertDialog(
                                        title: const Text('Выйти из аккаунта?'),
                                        content: const Text(
                                          'Для доступа к библиотеке потребуется снова войти.',
                                        ),
                                        actions: [
                                          TextButton(
                                            onPressed: () =>
                                                Navigator.pop(dialog, false),
                                            child: const Text('Отмена'),
                                          ),
                                          FilledButton(
                                            onPressed: () =>
                                                Navigator.pop(dialog, true),
                                            child: const Text('Выйти'),
                                          ),
                                        ],
                                      ),
                                    );
                                    if (confirmed == true && context.mounted) {
                                      await AppInit.logout();
                                    }
                                  },
                                ),
                                const SizedBox(height: 24),
                              ],
                            );
                          },
                        ),
                      const _SectionTitle(title: 'Загрузки'),
                      const SizedBox(height: 20),
                      SignalBuilder(
                        builder: (context) {
                          final path = _pathSignal.value;
                          return _SettingItem(
                            title: 'Путь для сохранения треков',
                            subtitle: path.value ?? 'По умолчанию (Загрузки)',
                            icon: Icons.folder_open_rounded,
                            onTap: () => unawaited(_pickPath()),
                          );
                        },
                      ),
                      SignalBuilder(
                        builder: (context) {
                          final format = _formatSignal.value.value;
                          return _ChoiceSetting<String>(
                            title: 'Формат аудиофайла',
                            description:
                                'Выберите формат для загрузки треков. В режиме «Авто» он зависит от качества воспроизведения.',
                            icon: Icons.audio_file_rounded,
                            selected: format ?? 'auto',
                            options: const [
                              ('auto', 'Авто'),
                              ('mp3', 'MP3'),
                              ('flac', 'FLAC'),
                            ],
                            onSelected: format == null
                                ? null
                                : (value) async {
                                    if (value == format) return;
                                    if (await runRustAction(
                                      (ctx) => rust.setDownloadFormat(
                                        ctx: ctx,
                                        format: value,
                                      ),
                                    )) {
                                      await _formatSignal.refresh();
                                    }
                                  },
                          );
                        },
                      ),
                      const SizedBox(height: 32),
                      const _SectionTitle(title: 'Визуальные эффекты'),
                      const SizedBox(height: 20),
                      if (Platform.isAndroid) ...[
                        SignalBuilder(
                          builder: (context) {
                            final compact = compactNavigationSignal.value;
                            return _SettingItem(
                              title: 'Компактный режим',
                              subtitle:
                                  'Уменьшить высоту нижней панели и скрыть подписи',
                              icon: Icons.view_compact_rounded,
                              onTap: () => unawaited(
                                setCompactNavigation(compact: !compact),
                              ),
                              trailing: Switch(
                                value: compact,
                                onChanged: (value) => unawaited(
                                  setCompactNavigation(compact: value),
                                ),
                              ),
                            );
                          },
                        ),
                        const SizedBox(height: 8),
                      ],
                      SignalBuilder(
                        builder: (context) {
                          final enabled = vibeVisibleSignal.value;
                          return _SettingItem(
                            title: 'Показывать волну',
                            subtitle: Platform.isAndroid
                                ? 'Динамический фон и размытие интерфейса'
                                : 'Динамический фон, реагирующий на музыку',
                            icon: Icons.waves_rounded,
                            onTap: () =>
                                unawaited(_toggleVibeVisibility(!enabled)),
                            trailing: Switch(
                              value: enabled,
                              onChanged: (value) =>
                                  unawaited(_toggleVibeVisibility(value)),
                            ),
                          );
                        },
                      ),
                      const SizedBox(height: 8),
                      SignalBuilder(
                        builder: (context) {
                          final scale = vibeRenderScaleSignal.value;
                          final slider = Slider(
                            value: scale,
                            min: minVibeRenderScale,
                            max: maxVibeRenderScale,
                            divisions: 5,
                            label: '${(scale * 100).round()}%',
                            onChanged: vibeVisibleSignal.value
                                ? (value) {
                                    vibeRenderScaleSignal.value = value;
                                  }
                                : null,
                            onChangeEnd: (value) =>
                                unawaited(_saveVibeRenderScale(value)),
                          );
                          if (Platform.isAndroid) {
                            return _WideSlider(
                              title: 'Разрешение волны',
                              icon: Icons.high_quality_rounded,
                              label: slider.label!,
                              slider: slider,
                            );
                          }

                          return _SettingItem(
                            title: 'Разрешение волны',
                            subtitle:
                                '${(scale * 100).round()}% — выше качество, выше нагрузка',
                            icon: Icons.high_quality_rounded,
                            onTap: () {},
                            trailing: SizedBox(
                              width: isNarrow ? 120 : 200,
                              child: slider,
                            ),
                          );
                        },
                      ),
                      const SizedBox(height: 8),
                      SignalBuilder(
                        builder: (context) => _ChoiceSetting<ProgressAppearance>(
                          title: 'Вид бегущей полосы',
                          description:
                              'Выберите, как будет выглядеть шкала прогресса в плеере.',
                          icon: Icons.graphic_eq_rounded,
                          selected: progressAppearanceSignal.value,
                          options: SettingsProgressAppearanceMenu._styles,
                          onSelected: (value) =>
                              unawaited(setProgressAppearance(value)),
                        ),
                      ),
                      if (context.isDesktop) ...[
                        const SizedBox(height: 32),
                        const _SectionTitle(title: 'Горячие клавиши'),
                        const SizedBox(height: 20),
                        _SettingItem(
                          title: 'Управление горячими клавишами',
                          subtitle:
                              'Глобальные сочетания клавиш, работающие вне окна',
                          icon: Icons.keyboard_command_key_rounded,
                          onTap: () => unawaited(
                            showDialog<void>(
                              useRootNavigator: false,
                              context: context,
                              builder: (context) =>
                                  const _GlobalHotkeysDialog(),
                            ),
                          ),
                        ),
                      ],
                      if (context.isDesktop) ...[
                        const SizedBox(height: 32),
                        const _SectionTitle(title: 'Внешний вид'),
                        const SizedBox(height: 20),
                        SignalBuilder(
                          builder: (context) {
                            final enabled = _customTitlebarSignal.value;
                            return _SettingItem(
                              title: 'Собственная рамка окна',
                              subtitle: 'Отключает стандартную рамку ОС',
                              icon: Icons.web_asset_rounded,
                              onTap: () => unawaited(
                                _toggleCustomTitlebar(
                                  !(enabled.value ?? false),
                                ),
                              ),
                              trailing: Switch(
                                value: enabled.value ?? false,
                                onChanged: (v) =>
                                    unawaited(_toggleCustomTitlebar(v)),
                              ),
                            );
                          },
                        ),
                        const SizedBox(height: 8),
                        SignalBuilder(
                          builder: (context) {
                            final enabled = _autoHideNavbarSignal.value;
                            return _SettingItem(
                              title: 'Скрывать боковую панель',
                              subtitle:
                                  'Автоматически скрывать навигацию на всех страницах',
                              icon: Icons.vertical_split_rounded,
                              onTap: () => unawaited(
                                _toggleAutoHideNavbar(
                                  !(enabled.value ?? false),
                                ),
                              ),
                              trailing: Switch(
                                value: enabled.value ?? false,
                                onChanged: (v) =>
                                    unawaited(_toggleAutoHideNavbar(v)),
                              ),
                            );
                          },
                        ),
                        const SizedBox(height: 32),
                      ],
                      const _SectionTitle(title: 'Система'),
                      const SizedBox(height: 20),
                      if (Platform.isAndroid) ...[
                        SignalBuilder(
                          builder: (context) => _ChoiceSetting<AudioQuality>(
                            title: 'Качество звука',
                            description:
                                'Чем выше качество, тем больше трафика расходуется при прослушивании онлайн.',
                            icon: Icons.high_quality_rounded,
                            selected: audioQualitySignal.value,
                            options: const [
                              (AudioQuality.low, 'Низкое (LQ)'),
                              (AudioQuality.normal, 'Стандартное (NQ)'),
                              (AudioQuality.high, 'Высокое (HQ)'),
                            ],
                            onSelected: (value) =>
                                unawaited(PlaybackController.setQuality(value)),
                          ),
                        ),
                        const SizedBox(height: 8),
                        _SettingItem(
                          title: 'Эквалайзер',
                          subtitle: 'Частоты, пресеты и эффекты',
                          icon: Icons.equalizer_rounded,
                          onTap: () => openEqualizerPage(context),
                        ),
                        const SizedBox(height: 8),
                      ],
                      const _AudioSlider(crossfade: true),
                      const SizedBox(height: 8),
                      const _AudioSlider(crossfade: false),
                      if (context.isDesktop) ...[
                        const SizedBox(height: 8),
                        SignalBuilder(
                          builder: (context) {
                            final enabled = _closeToTraySignal.value;
                            return _SettingItem(
                              title: 'Сворачивать в трей при закрытии',
                              subtitle:
                                  'При нажатии на крестик приложение будет скрыто в трей',
                              icon: Icons.window_rounded,
                              onTap: () => unawaited(
                                _toggleCloseToTray(!(enabled.value ?? true)),
                              ),
                              trailing: Switch(
                                value: enabled.value ?? true,
                                onChanged: (v) =>
                                    unawaited(_toggleCloseToTray(v)),
                              ),
                            );
                          },
                        ),
                      ],
                      const SizedBox(height: 32),
                      const _SectionTitle(title: 'Рекомендации'),
                      const SizedBox(height: 20),
                      AiContentReductionSetting(
                        read: () async {
                          final ctx = appContextSignal.value;
                          if (ctx == null) throw StateError('Not signed in');
                          return await recommendations.getAiContentReduction(
                            ctx: ctx,
                          );
                        },
                        write: ({required enabled}) async {
                          final ctx = appContextSignal.value;
                          if (ctx == null) throw StateError('Not signed in');
                          return await recommendations.setAiContentReduction(
                            ctx: ctx,
                            enabled: enabled,
                          );
                        },
                        onSaveError: () => showAppError(
                          'Не удалось сохранить «Меньше ИИ». Проверьте подключение и повторите.',
                        ),
                      ),
                      const SizedBox(height: 8),
                      SignalBuilder(
                        builder: (context) {
                          final enabled =
                              _adultContentSignal.value.value ?? true;
                          return _SettingItem(
                            title: 'Взрослый контент',
                            subtitle:
                                'При выключении треки с пометкой explicit пропускаются',
                            icon: Icons.explicit_rounded,
                            trailing: Switch(
                              value: enabled,
                              onChanged: (value) async {
                                final ok = await runRustAction(
                                  (ctx) =>
                                      audio_settings.setAdultContentEnabled(
                                        ctx: ctx,
                                        enabled: value,
                                      ),
                                );
                                if (ok) await _adultContentSignal.refresh();
                              },
                            ),
                          );
                        },
                      ),
                      const SizedBox(height: 32),
                      const _SectionTitle(title: 'Тексты песен'),
                      const SizedBox(height: 20),
                      SignalBuilder(
                        builder: (context) {
                          final sources = enabledLyricsSourcesSignal.value;
                          return _SettingItem(
                            title: 'Источники текста песен',
                            subtitle: !Platform.isAndroid
                                ? 'Включенные источники для поиска текста.'
                                : sources.isEmpty
                                ? 'Нет выбранных источников'
                                : sources
                                      .map((id) => lyricsSources[id] ?? id)
                                      .join(', '),
                            icon: Icons.lyrics_rounded,
                            onTap: () => LyricsProvidersDialog.show(context),
                          );
                        },
                      ),
                      if (context.isDesktop) ...[
                        const SizedBox(height: 8),
                        SignalBuilder(
                          builder: (context) => _SettingItem(
                            title: 'Расположение текста',
                            subtitle: 'Выравнивание строк на главном экране',
                            icon: Icons.format_align_center_rounded,
                            trailing: _SettingsChoiceMenu<LyricsAlignment>(
                              selected: lyricsAlignmentSignal.value,
                              options: const [
                                (LyricsAlignment.left, 'По левому краю'),
                                (LyricsAlignment.center, 'По центру'),
                                (LyricsAlignment.right, 'По правому краю'),
                              ],
                              onSelected: (value) =>
                                  unawaited(setLyricsAlignment(value)),
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(height: 32),
                      const _SectionTitle(title: 'Кэш'),
                      const SizedBox(height: 20),
                      SignalBuilder(
                        builder: (context) {
                          final size = _cacheSizeSignal.value;
                          return _SettingItem(
                            title: 'Очистить кэш изображений и данных',
                            subtitle: size.map(
                              data: (d) => 'Занято: ${_formatBytes(d)}',
                              error: (e, s) => 'Ошибка при получении размера',
                              loading: () => 'Подсчет...',
                            ),
                            icon: Icons.image_not_supported_rounded,
                            onTap: () => unawaited(_clearCache()),
                          );
                        },
                      ),
                      const SizedBox(height: 8),
                      SignalBuilder(
                        builder: (context) {
                          final size = _trackCacheSizeSignal.value;
                          return _SettingItem(
                            title: 'Удалить скачанные треки',
                            subtitle: size.map(
                              data: (d) => 'Занято: ${_formatBytes(d)}',
                              error: (e, s) => 'Ошибка при получении размера',
                              loading: () => 'Подсчет...',
                            ),
                            icon: Icons.music_off_rounded,
                            onTap: () => unawaited(_clearTrackCache()),
                          );
                        },
                      ),
                      const SizedBox(height: 32),
                      const _SectionTitle(title: 'О приложении'),
                      const SizedBox(height: 20),
                      _AboutAppCard(versionSignal: _versionSignal),
                      const SizedBox(height: 8),
                      SignalBuilder(
                        builder: (context) {
                          final enabled = _updateCheckSignal.value;
                          return _SettingItem(
                            title: Platform.isAndroid
                                ? 'Проверять при запуске'
                                : 'Проверка обновлений при запуске',
                            subtitle: Platform.isAndroid
                                ? 'Искать новые версии SOYAM'
                                : 'Проверять наличие новых версий на GitHub при запуске',
                            icon: Icons.system_update_rounded,
                            onTap: () => unawaited(
                              _toggleUpdateCheck(!(enabled.value ?? true)),
                            ),
                            trailing: Switch(
                              value: enabled.value ?? true,
                              onChanged: (v) =>
                                  unawaited(_toggleUpdateCheck(v)),
                            ),
                          );
                        },
                      ),
                    ],
                  ),
                ),
              ),
              SliverToBoxAdapter(
                child: SizedBox(
                  height: context.playerInset > 0
                      ? context.playerInset + 16
                      : 60,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _GlobalHotkeysSettings extends StatefulWidget {
  const _GlobalHotkeysSettings();

  @override
  State<_GlobalHotkeysSettings> createState() => _GlobalHotkeysSettingsState();
}

class _GlobalHotkeysSettingsState extends State<_GlobalHotkeysSettings> {
  @override
  void initState() {
    super.initState();
    // Pull fresh state from Rust every time settings are opened.
    unawaited(GlobalHotkeyService.refresh());
  }

  Future<void> _edit(GlobalHotkeyBinding binding) async {
    final combo = await showDialog<RecordedHotkey>(
      context: context,
      builder: (context) => _HotkeyDialog(binding: binding),
    );
    if (!mounted || combo == null) return;

    final error = await GlobalHotkeyService.updateBinding(
      binding.action,
      combo,
    );
    if (!mounted || error == null) return;
    showAppError(error);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isNarrow = context.isNarrow;

    return ValueListenableBuilder<int>(
      valueListenable: GlobalHotkeyService.changes,
      builder: (context, _, child) {
        final bindings = GlobalHotkeyService.bindings;
        return Container(
          decoration: BoxDecoration(
            color: cs.onSurface.withValues(alpha: 0.04),
            borderRadius: BorderRadius.circular(AppRadius.md),
            border: Border.all(color: cs.onSurface.withValues(alpha: 0.1)),
          ),
          child: Column(
            children: [
              _HotkeyMasterRow(
                enabled: GlobalHotkeyService.hotkeysEnabled,
                onChanged: (enabled) => unawaited(
                  GlobalHotkeyService.setAllEnabled(enabled: enabled),
                ),
              ),
              Divider(
                height: 1,
                indent: isNarrow ? 16 : 20,
                endIndent: isNarrow ? 16 : 20,
              ),
              for (var i = 0; i < bindings.length; i++) ...[
                _HotkeySettingRow(
                  binding: bindings[i],
                  hotkeysEnabled: GlobalHotkeyService.hotkeysEnabled,
                  onEnabledChanged: (enabled) => unawaited(
                    GlobalHotkeyService.setEnabled(
                      bindings[i].action,
                      enabled: enabled,
                    ),
                  ),
                  onEdit: () => unawaited(_edit(bindings[i])),
                ),
                if (i < bindings.length - 1)
                  Divider(
                    height: 1,
                    indent: isNarrow ? 16 : 20,
                    endIndent: isNarrow ? 16 : 20,
                  ),
              ],
            ],
          ),
        );
      },
    );
  }
}

class _GlobalHotkeysDialog extends StatefulWidget {
  const _GlobalHotkeysDialog();

  @override
  State<_GlobalHotkeysDialog> createState() => _GlobalHotkeysDialogState();
}

class _GlobalHotkeysDialogState extends State<_GlobalHotkeysDialog> {
  final _scrollController = SmoothScrollController(debugLabel: 'hotkeys');

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _reset() async {
    await GlobalHotkeyService.resetDefaults();
    if (mounted) showAppSuccess('Горячие клавиши сброшены по умолчанию');
  }

  @override
  Widget build(BuildContext context) {
    final screenHeight = MediaQuery.sizeOf(context).height;
    final maxContentHeight = (screenHeight * 0.82).clamp(360.0, 760.0);

    return AppDialog(
      title: 'Горячие клавиши',
      content: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: 560, maxHeight: maxContentHeight),
        child: SingleChildScrollView(
          controller: _scrollController,
          child: const _GlobalHotkeysSettings(),
        ),
      ),
      actions: [
        SizedBox(
          width: double.infinity,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              TextButton.icon(
                onPressed: () => unawaited(_reset()),
                icon: const Icon(Icons.restore_rounded, size: 18),
                label: const Text('Сбросить по умолчанию'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Закрыть'),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _HotkeyMasterRow extends StatelessWidget {
  final bool enabled;
  final ValueChanged<bool> onChanged;

  const _HotkeyMasterRow({required this.enabled, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isNarrow = context.isNarrow;
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: isNarrow ? 12 : 16,
        vertical: isNarrow ? 10 : 12,
      ),
      child: Row(
        children: [
          Icon(
            enabled ? Icons.keyboard_command_key_rounded : Icons.block_rounded,
            color: enabled ? cs.primary : cs.onSurfaceVariant,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Использовать горячие клавиши',
                  style: TextStyle(
                    color: cs.onSurface,
                    fontSize: isNarrow ? 14 : 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  enabled
                      ? 'Включённые сочетания работают и в фоне'
                      : 'Все системные сочетания временно отключены',
                  style: TextStyle(
                    color: cs.onSurfaceVariant,
                    fontSize: isNarrow ? 12 : 13,
                  ),
                ),
              ],
            ),
          ),
          Switch(value: enabled, onChanged: onChanged),
        ],
      ),
    );
  }
}

class _HotkeySettingRow extends StatelessWidget {
  final GlobalHotkeyBinding binding;
  final bool hotkeysEnabled;
  final ValueChanged<bool> onEnabledChanged;
  final VoidCallback onEdit;

  const _HotkeySettingRow({
    required this.binding,
    required this.hotkeysEnabled,
    required this.onEnabledChanged,
    required this.onEdit,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isNarrow = context.isNarrow;
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: isNarrow ? 12 : 16,
        vertical: isNarrow ? 8 : 10,
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  binding.action.title,
                  style: TextStyle(
                    color: binding.enabled && hotkeysEnabled
                        ? cs.onSurface
                        : cs.onSurfaceVariant,
                    fontSize: isNarrow ? 14 : 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                InkWell(
                  onTap: onEdit,
                  borderRadius: BorderRadius.circular(AppRadius.xs),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: binding.enabled && hotkeysEnabled
                          ? cs.primary.withValues(alpha: 0.12)
                          : cs.onSurface.withValues(alpha: 0.06),
                      borderRadius: BorderRadius.circular(AppRadius.xs),
                    ),
                    child: Text(
                      binding.formattedCombo,
                      style: TextStyle(
                        color: binding.enabled && hotkeysEnabled
                            ? cs.primary
                            : cs.onSurfaceVariant,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Изменить сочетание',
            onPressed: onEdit,
            icon: const Icon(Icons.edit_rounded),
          ),
          Switch(value: binding.enabled, onChanged: onEnabledChanged),
        ],
      ),
    );
  }
}

class _HotkeyDialog extends StatefulWidget {
  final GlobalHotkeyBinding binding;

  const _HotkeyDialog({required this.binding});

  @override
  State<_HotkeyDialog> createState() => _HotkeyDialogState();
}

class _HotkeyDialogState extends State<_HotkeyDialog> {
  RecordedHotkey? _combo;

  void _save() {
    final combo = _combo;
    if (combo != null) {
      Navigator.pop(context, combo);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppDialog(
      title: widget.binding.action.title,
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Нажмите нужное сочетание клавиш'),
            const SizedBox(height: 20),
            Center(
              child: _HotkeyRecorder(
                initial: _combo,
                onRecorded: (combo) => setState(() => _combo = combo),
              ),
            ),
          ],
        ),
      ),
      actions: [
        AppDialog.cancelButton(context),
        FilledButton(
          onPressed: _combo == null ? null : _save,
          child: const Text('Сохранить'),
        ),
      ],
    );
  }
}

/// In-app hotkey capture: records the first non-modifier physical key while
/// the field is focused, showing the pending combo live. Replaces the
/// `HotKeyRecorder` widget from the removed `hotkey_manager` plugin.
class _HotkeyRecorder extends StatefulWidget {
  final RecordedHotkey? initial;
  final ValueChanged<RecordedHotkey> onRecorded;

  const _HotkeyRecorder({required this.initial, required this.onRecorded});

  @override
  State<_HotkeyRecorder> createState() => _HotkeyRecorderState();
}

class _HotkeyRecorderState extends State<_HotkeyRecorder> {
  final _focusNode = FocusNode();
  bool _focused = false;
  RecordedHotkey? _combo;

  @override
  void initState() {
    super.initState();
    _combo = widget.initial;
  }

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.handled;

    final hardware = HardwareKeyboard.instance;
    final combo = RecordedHotkey(
      usbHidUsage: event.physicalKey.usbHidUsage,
      ctrl: hardware.isControlPressed,
      alt: hardware.isAltPressed,
      shift: hardware.isShiftPressed,
      meta: hardware.isMetaPressed,
    );

    if (_isModifierKey(event.logicalKey)) {
      // Show the held modifiers live, but wait for a real key to record.
      setState(() {});
      _pending = combo;
      return KeyEventResult.handled;
    }

    setState(() => _combo = combo);
    _pending = null;
    widget.onRecorded(combo);
    return KeyEventResult.handled;
  }

  RecordedHotkey? _pending;

  bool _isModifierKey(LogicalKeyboardKey key) {
    return key == LogicalKeyboardKey.controlLeft ||
        key == LogicalKeyboardKey.controlRight ||
        key == LogicalKeyboardKey.altLeft ||
        key == LogicalKeyboardKey.altRight ||
        key == LogicalKeyboardKey.shiftLeft ||
        key == LogicalKeyboardKey.shiftRight ||
        key == LogicalKeyboardKey.metaLeft ||
        key == LogicalKeyboardKey.metaRight;
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final shown = _pending ?? _combo;

    return Focus(
      focusNode: _focusNode,
      autofocus: true,
      onKeyEvent: _onKeyEvent,
      onFocusChange: (focused) => setState(() => _focused = focused),
      child: InkWell(
        onTap: _focusNode.requestFocus,
        borderRadius: BorderRadius.circular(AppRadius.sm),
        child: Container(
          width: 240,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          decoration: BoxDecoration(
            color: _focused
                ? cs.primary.withValues(alpha: 0.12)
                : cs.onSurface.withValues(alpha: 0.06),
            borderRadius: BorderRadius.circular(AppRadius.sm),
            border: Border.all(
              color: _focused
                  ? cs.primary
                  : cs.onSurface.withValues(alpha: 0.2),
            ),
          ),
          child: Text(
            shown == null
                ? 'Нажмите сочетание...'
                : [
                    if (shown.ctrl) 'Ctrl',
                    if (shown.alt) 'Alt',
                    if (shown.shift) 'Shift',
                    if (shown.meta) 'Win',
                    _keyLabel(shown.usbHidUsage),
                  ].join(' + '),
            textAlign: TextAlign.center,
            style: TextStyle(
              color: _focused ? cs.primary : cs.onSurface,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ),
    );
  }

  String _keyLabel(int usage) {
    // Live display during recording only; the canonical name comes back from
    // Rust once the binding is saved. Without a mapping table here the raw
    // usage is shown for yet-unmapped keys, which the save flow rejects.
    const known = <int, String>{
      0x0007002C: 'Пробел',
      0x00070050: '←',
      0x0007004F: '→',
      0x00070052: '↑',
      0x00070051: '↓',
    };
    return known[usage] ?? String.fromCharCode(usage & 0xFF).toUpperCase();
  }
}

class _SectionTitle extends StatelessWidget {
  final String title;

  const _SectionTitle({required this.title});

  @override
  Widget build(BuildContext context) {
    final isNarrow = context.isNarrow;
    return Text(
      title,
      style: TextStyle(
        color: Theme.of(context).colorScheme.primary,
        fontSize: isNarrow ? 20 : 24,
        fontWeight: FontWeight.w800,
      ),
    );
  }
}

class _AboutAppCard extends StatelessWidget {
  static const String _repoUrl = 'https://github.com/wlaster/SOYAM';

  final FutureSignal<String> versionSignal;

  const _AboutAppCard({required this.versionSignal});

  Future<void> _openRepo() async {
    final uri = Uri.parse(_repoUrl);
    try {
      if (await canLaunchUrl(uri)) {
        await launchUrl(uri, mode: LaunchMode.externalApplication);
        return;
      }
    } on Object catch (e) {
      debugPrint('Error opening repository page: $e');
    }
    showAppError('Не удалось открыть страницу проекта');
  }

  String get _platform {
    switch (Platform.operatingSystem) {
      case 'windows':
        return 'Windows';
      case 'macos':
        return 'macOS';
      case 'linux':
        return 'Linux';
      case 'android':
        return 'Android';
      default:
        return Platform.operatingSystem;
    }
  }

  Widget _chip(
    BuildContext context, {
    required IconData icon,
    required String label,
    required Color foreground,
    required Color background,
    required Color border,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(AppRadius.full),
        border: Border.all(color: border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: foreground),
          const SizedBox(width: 6),
          Text(
            label,
            style: TextStyle(
              color: foreground,
              fontSize: 12,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isNarrow = context.isNarrow;
    if (Platform.isAndroid) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(24),
              gradient: LinearGradient(
                colors: [
                  cs.primaryContainer.withValues(alpha: .58),
                  cs.surfaceContainer,
                ],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Image.asset(
                      'assets/icons/logo.webp',
                      width: 54,
                      height: 54,
                      fit: BoxFit.contain,
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'SOYAM',
                            style: TextStyle(
                              color: cs.onSurface,
                              fontWeight: FontWeight.w800,
                              fontSize: 23,
                            ),
                          ),
                          SignalBuilder(
                            builder: (context) => Text(
                              versionSignal.value.map(
                                data: (v) => 'Версия $v · Android',
                                error: (_, _) => 'Android',
                                loading: () => 'Android',
                              ),
                              style: TextStyle(
                                color: cs.onSurfaceVariant,
                                fontSize: 13,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Text(
                  'Независимый клиент Яндекс Музыки с открытым исходным кодом. Проект не связан с Яндексом.',
                  style: TextStyle(
                    color: cs.onSurfaceVariant,
                    fontSize: 13,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: () => UpdateDialog.show(context),
                  icon: const Icon(Icons.system_update_rounded, size: 20),
                  label: const Text('Проверить обновления'),
                  style: FilledButton.styleFrom(minimumSize: const Size(0, 48)),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          _SettingItem(
            title: 'Исходный код',
            subtitle: 'Открыть проект на GitHub',
            icon: Icons.code_rounded,
            onTap: () => unawaited(_openRepo()),
            trailing: Icon(
              Icons.open_in_new_rounded,
              color: cs.onSurfaceVariant,
              size: 20,
            ),
          ),
        ],
      );
    }
    final logoSize = isNarrow ? 56.0 : 68.0;

    return SizedBox(
      width: double.infinity,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(7),
                decoration: BoxDecoration(
                  color: cs.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  border: Border.all(
                    color: cs.onSurface.withValues(alpha: 0.08),
                  ),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                  child: Image.asset(
                    'assets/icons/logo.webp',
                    width: logoSize,
                    height: logoSize,
                    fit: BoxFit.cover,
                    errorBuilder: (context, error, stackTrace) => SizedBox(
                      width: logoSize,
                      height: logoSize,
                      child: Icon(
                        Icons.graphic_eq_rounded,
                        size: logoSize * 0.6,
                        color: cs.primary,
                      ),
                    ),
                  ),
                ),
              ),
              SizedBox(width: isNarrow ? 12 : 20),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'SOYAM',
                      style: TextStyle(
                        color: cs.onSurface,
                        fontSize: isNarrow ? 24 : 30,
                        fontWeight: FontWeight.w900,
                        letterSpacing: -1,
                        height: 1.05,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Клиент Яндекс Музыки',
                      style: TextStyle(
                        color: cs.onSurfaceVariant,
                        fontSize: isNarrow ? 13 : 14,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        SignalBuilder(
                          builder: (context) {
                            return _chip(
                              context,
                              icon: Icons.verified_rounded,
                              label: versionSignal.value.map(
                                data: (v) => 'Версия $v',
                                error: (e, s) => 'Версия неизвестна',
                                loading: () => 'Версия…',
                              ),
                              foreground: cs.primary,
                              background: cs.primary.withValues(alpha: 0.14),
                              border: cs.primary.withValues(alpha: 0.30),
                            );
                          },
                        ),
                        OutlinedButton.icon(
                          onPressed: () => UpdateDialog.show(context),
                          icon: const Icon(
                            Icons.system_update_rounded,
                            size: 18,
                          ),
                          label: const Text('Проверить обновления'),
                        ),
                        _chip(
                          context,
                          icon: Icons.devices_rounded,
                          label: _platform,
                          foreground: cs.onSurface,
                          background: cs.onSurface.withValues(alpha: 0.06),
                          border: cs.onSurface.withValues(alpha: 0.12),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              SizedBox(width: isNarrow ? 4 : 16),
              if (isNarrow)
                IconButton.filledTonal(
                  onPressed: () => unawaited(_openRepo()),
                  tooltip: 'Страница проекта на GitHub',
                  icon: const Icon(Icons.code_rounded, size: 20),
                )
              else
                OutlinedButton.icon(
                  onPressed: () => unawaited(_openRepo()),
                  icon: const Icon(Icons.code_rounded, size: 18),
                  label: const Text('GitHub'),
                ),
            ],
          ),
          const SizedBox(height: 18),
          Divider(height: 1, color: cs.onSurface.withValues(alpha: 0.08)),
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                Icons.info_outline_rounded,
                size: 16,
                color: cs.onSurfaceVariant,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'SOYAM — независимый проект с открытым исходным кодом и не '
                  'связан с Яндексом.',
                  style: TextStyle(
                    color: cs.onSurfaceVariant.withValues(alpha: 0.8),
                    fontSize: 12,
                    height: 1.4,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _SettingIcon extends StatelessWidget {
  const _SettingIcon(this.icon);
  final IconData icon;
  @override
  Widget build(BuildContext context) {
    final primaryColor = Theme.of(context).colorScheme.primary;
    final isNarrow = context.isNarrow;
    return Container(
      padding: EdgeInsets.all(isNarrow ? 8 : 10),
      decoration: BoxDecoration(
        color: primaryColor.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(AppRadius.sm),
      ),
      child: Icon(icon, color: primaryColor, size: isNarrow ? 20 : 22),
    );
  }
}

class _WideSlider extends StatelessWidget {
  const _WideSlider({
    required this.title,
    required this.icon,
    required this.label,
    required this.slider,
  });
  final String title;
  final String label;
  final IconData icon;
  final Slider slider;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final enabled = slider.onChanged != null;
    return Padding(
      padding: const EdgeInsets.only(top: 10, bottom: 2),
      child: Column(
        children: [
          Row(
            children: [
              _SettingIcon(icon),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: cs.onSurface,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              DecoratedBox(
                decoration: BoxDecoration(
                  color: cs.primary.withValues(alpha: .1),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  child: Text(
                    label,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: enabled ? cs.primary : cs.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            ],
          ),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 12,
              trackShape: const GappedSliderTrackShape(),
              trackGap: 5,
              thumbShape: const HandleThumbShape(),
              thumbSize: const WidgetStatePropertyAll(Size(5, 32)),
              padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 18),
              activeTrackColor: cs.primary,
              inactiveTrackColor: cs.surfaceContainerHighest,
              thumbColor: cs.primary,
              activeTickMarkColor: cs.onPrimary.withValues(alpha: .55),
              inactiveTickMarkColor: cs.onSurfaceVariant.withValues(alpha: .45),
              showValueIndicator: ShowValueIndicator.never,
            ),
            child: slider,
          ),
        ],
      ),
    );
  }
}

class _AudioSlider extends StatefulWidget {
  const _AudioSlider({required this.crossfade});
  final bool crossfade;

  @override
  State<_AudioSlider> createState() => _AudioSliderState();
}

class _AudioSliderState extends State<_AudioSlider> {
  static const levels = ['Выкл.', 'Слабая', 'Средняя', 'Сильная'];
  int? saved;
  int? preview;
  bool saving = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final value = await audio_settings.getTransitionSetting(
      crossfade: widget.crossfade,
    );
    if (mounted) setState(() => saved = value);
  }

  Future<void> _save(double value) async {
    final next = value.round();
    setState(() => saving = true);
    final ok = await runRustAction(
      (ctx) => audio_settings.setTransitionSetting(
        ctx: ctx,
        crossfade: widget.crossfade,
        value: next,
      ),
    );
    if (!mounted) return;
    setState(() {
      if (ok) saved = next;
      preview = null;
      saving = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final value = preview ?? saved ?? 0;
    final max = widget.crossfade ? 12 : levels.length - 1;
    final label = widget.crossfade && value > 0 ? '$value с' : levels[value];
    final slider = Slider(
      value: value.toDouble(),
      max: max.toDouble(),
      divisions: max,
      label: label,
      semanticFormatterCallback: (v) =>
          widget.crossfade ? '${v.round()} с' : levels[v.round()],
      onChanged: saved == null || saving
          ? null
          : (v) => setState(() => preview = v.round()),
      onChangeEnd: (v) => unawaited(_save(v)),
    );
    if (Platform.isAndroid) {
      return _WideSlider(
        title: widget.crossfade ? 'Crossfade' : 'Нормализация громкости',
        icon: widget.crossfade
            ? Icons.compare_arrows_rounded
            : Icons.equalizer_rounded,
        label: label,
        slider: slider,
      );
    }

    return _SettingItem(
      title: widget.crossfade ? 'Crossfade' : 'Нормализация громкости',
      subtitle: widget.crossfade
          ? 'Плавный переход между треками · $label'
          : 'Выравнивание громкости треков · $label',
      icon: widget.crossfade
          ? Icons.compare_arrows_rounded
          : Icons.equalizer_rounded,
      onTap: () {},
      trailing: SizedBox(width: context.isNarrow ? 120 : 200, child: slider),
    );
  }
}

class _SettingItem extends StatelessWidget {
  final String title;
  final String subtitle;
  final IconData icon;
  final VoidCallback? onTap;
  final Widget? trailing;

  final Widget? leading;
  const _SettingItem({
    required this.title,
    required this.subtitle,
    required this.icon,
    this.leading,
    this.onTap,
    this.trailing,
  });

  bool get _hasChoiceMenu =>
      trailing is SettingsProgressAppearanceMenu ||
      trailing is _SettingsChoiceMenu<String>;

  @override
  Widget build(BuildContext context) {
    final onSurfaceVariant = Theme.of(context).colorScheme.onSurfaceVariant;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final isNarrow = context.isNarrow;
    return InkWell(
      onTap: onTap,
      canRequestFocus: onTap != null && !_hasChoiceMenu,
      focusColor: _hasChoiceMenu ? Colors.transparent : null,
      onHover: (_) {},
      hoverColor: onSurface.withValues(alpha: 0.06),
      borderRadius: BorderRadius.circular(AppRadius.sm),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: Platform.isAndroid
              ? 0
              : isNarrow
              ? 8
              : 12,
          vertical: isNarrow ? 8 : 10,
        ),
        child: Row(
          children: [
            leading ?? _SettingIcon(icon),
            SizedBox(width: isNarrow ? 12 : 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      color: onSurface,
                      fontSize: isNarrow ? 15 : 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    subtitle,
                    style: TextStyle(
                      color: onSurfaceVariant,
                      fontSize: isNarrow ? 12 : 14,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            SizedBox(width: isNarrow ? 8 : 12),
            trailing ??
                Icon(
                  Icons.chevron_right_rounded,
                  color: onSurfaceVariant,
                  size: isNarrow ? 22 : 24,
                ),
          ],
        ),
      ),
    );
  }
}

class _ChoiceSetting<T> extends StatelessWidget {
  const _ChoiceSetting({
    required this.description,
    required this.title,
    required this.icon,
    required this.selected,
    required this.options,
    required this.onSelected,
  });
  final String title;
  final IconData icon;
  final String description;
  final T selected;
  final List<(T, String)> options;
  final ValueChanged<T>? onSelected;
  @override
  Widget build(BuildContext context) {
    final label = options
        .firstWhere(
          (entry) => entry.$1 == selected,
          orElse: () => options.first,
        )
        .$2;
    return _SettingItem(
      title: title,
      icon: icon,
      subtitle: Platform.isAndroid
          ? label
          : selected is ProgressAppearance
          ? 'Оформление полосы воспроизведения'
          : selected == 'auto'
          ? 'Авто учитывает качество воспроизведения'
          : 'Только выбранный формат, если он доступен',
      onTap: !Platform.isAndroid || onSelected == null
          ? null
          : () async {
              final choice = await showChoiceSheet(
                context,
                description: description,
                title: title,
                options: options,
                selected: selected,
              );
              if (context.mounted && choice != null && choice != selected) {
                onSelected!(choice);
              }
            },
      trailing: Platform.isAndroid
          ? null
          : _SettingsChoiceMenu<T>(
              selected: selected,
              options: options,
              onSelected: onSelected,
            ),
    );
  }
}

class SettingsProgressAppearanceMenu extends StatelessWidget {
  const SettingsProgressAppearanceMenu({required this.selected, super.key});

  final ProgressAppearance selected;

  static const List<(ProgressAppearance, String)> _styles = [
    (ProgressAppearance.standard, 'Стандартный'),
    (ProgressAppearance.android, 'Android'),
    (ProgressAppearance.visualizer, 'Визуализатор'),
  ];

  @override
  Widget build(BuildContext context) => _SettingsChoiceMenu(
    selected: selected,
    options: _styles,
    onSelected: (value) => unawaited(setProgressAppearance(value)),
  );
}

class _SettingsChoiceMenu<T> extends StatelessWidget {
  const _SettingsChoiceMenu({
    required this.selected,
    required this.options,
    required this.onSelected,
  });

  final T selected;
  final List<(T, String)> options;
  final ValueChanged<T>? onSelected;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final current = options.firstWhere((style) => style.$1 == selected);
    const menuWidth = 196.0;
    return MenuAnchor(
      alignmentOffset: const Offset(-menuWidth, 0),
      style: MenuStyle(
        alignment: Alignment.bottomRight,
        fixedSize: const WidgetStatePropertyAll(Size.fromWidth(menuWidth)),
        backgroundColor: WidgetStatePropertyAll(colors.surfaceContainerHigh),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        padding: const WidgetStatePropertyAll(EdgeInsets.all(8)),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        ),
      ),
      menuChildren: [
        for (final style in options)
          MenuItemButton(
            style: ButtonStyle(
              minimumSize: const WidgetStatePropertyAll(Size(180, 44)),
              padding: const WidgetStatePropertyAll(
                EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              ),
              shape: WidgetStatePropertyAll(
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
              backgroundColor: WidgetStateProperty.resolveWith((states) {
                if (states.contains(WidgetState.hovered) ||
                    states.contains(WidgetState.focused)) {
                  return colors.primary.withValues(alpha: 0.16);
                }
                return style.$1 == selected
                    ? colors.primary.withValues(alpha: 0.09)
                    : Colors.transparent;
              }),
              foregroundColor: WidgetStatePropertyAll(
                style.$1 == selected ? colors.primary : colors.onSurface,
              ),
            ),
            onPressed: () => onSelected?.call(style.$1),
            child: Text(style.$2),
          ),
      ],
      builder: (context, controller, child) => TextButton(
        style: ButtonStyle(
          padding: const WidgetStatePropertyAll(
            EdgeInsets.symmetric(horizontal: 16, vertical: 16),
          ),
          textStyle: const WidgetStatePropertyAll(
            TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
          ),
          minimumSize: const WidgetStatePropertyAll(Size(0, 52)),
          shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          ),
          side: WidgetStatePropertyAll(
            BorderSide(color: colors.outlineVariant.withValues(alpha: 0.5)),
          ),
          foregroundColor: WidgetStatePropertyAll(colors.onSurface),
          backgroundColor: WidgetStateProperty.resolveWith(
            (states) =>
                states.contains(WidgetState.hovered) || controller.isOpen
                ? colors.primary.withValues(alpha: 0.16)
                : Colors.transparent,
          ),
        ),
        onPressed: onSelected == null
            ? null
            : () => controller.isOpen ? controller.close() : controller.open(),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(current.$2),
            const SizedBox(width: 12),
            Icon(
              Icons.expand_more_rounded,
              size: 20,
              color: colors.onSurfaceVariant,
            ),
          ],
        ),
      ),
    );
  }
}
