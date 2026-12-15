import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:signals_flutter/signals_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

enum AppNotificationLevel { error, warning, success }

class AppNotification {
  final String message;
  final AppNotificationLevel level;
  final DateTime timestamp;
  final bool brief;
  final Object? operation;
  final Uri? folder;

  AppNotification({
    required this.message,
    this.operation,
    this.folder,
    this.brief = false,
    this.level = AppNotificationLevel.error,
  }) : timestamp = DateTime.now();

  bool get isError => level == AppNotificationLevel.error;
}

final FlutterSignal<AppNotification?> appNotificationSignal =
    signal<AppNotification?>(null);

void showAppError(String message, {Object? operation}) {
  var msg = message;
  final lowerMsg = message.toLowerCase();
  if (lowerMsg.contains('networkerror') ||
      lowerMsg.contains('network error') ||
      lowerMsg.contains('connection error') ||
      lowerMsg.contains('timed out') ||
      lowerMsg.contains('timeout')) {
    msg = 'Отсутствует подключение к сети. Проверьте интернет-соединение.';
  }
  appNotificationSignal.value = AppNotification(
    message: msg,
    operation: operation,
  );
}

void showAppWarning(String message) {
  appNotificationSignal.value = AppNotification(
    message: message,
    level: AppNotificationLevel.warning,
  );
}

void showAppSuccess(
  String message, {
  bool brief = false,
  Object? operation,
  Uri? folder,
}) {
  appNotificationSignal.value = AppNotification(
    message: message,
    brief: brief,
    folder: folder,
    operation: operation,
    level: AppNotificationLevel.success,
  );
}

class GlobalNotificationListener extends StatefulWidget {
  final Widget child;
  const GlobalNotificationListener({required this.child, super.key});

  @override
  State<GlobalNotificationListener> createState() =>
      _GlobalNotificationListenerState();
}

class _GlobalNotificationListenerState extends State<GlobalNotificationListener>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<Offset> _offsetAnimation;
  late final EffectCleanup _notificationEffect;
  AppNotification? _currentNotification;
  Timer? _hideTimer;
  int _showToken = 0;
  bool _disposed = false;
  DateTime? _lastShown;
  final _pending = <AppNotification>[];

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      duration: const Duration(milliseconds: 600),
      vsync: this,
    );
    _offsetAnimation = Tween<Offset>(
      begin: const Offset(0, -2),
      end: Offset.zero,
    ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeOutBack));

    _notificationEffect = effect(() {
      final notif = appNotificationSignal.value;
      if (notif == null) return;
      if (_lastShown != null && notif.timestamp.isBefore(_lastShown!)) return;

      _lastShown = notif.timestamp;

      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        unawaited(_showNotification(notif));
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    });
  }

  Future<void> _showNotification(AppNotification notif) async {
    if (_disposed) return;
    final current = _currentNotification;
    if (notif.operation != null) {
      _pending.removeWhere((item) => item.operation == notif.operation);
    }
    if (current != null) {
      final replace =
          notif.isError && !current.isError ||
          notif.operation != null && current.operation == notif.operation;
      if (!replace) {
        bool same(AppNotification other) =>
            other.message == notif.message &&
            other.level == notif.level &&
            other.folder == notif.folder;
        if (same(current) || _pending.any(same)) return;
        if (_pending.length >= 5) {
          final index = _pending.indexWhere((item) => !item.isError);
          if (index < 0 && !notif.isError) return;
          _pending.removeAt(index < 0 ? 0 : index);
        }
        if (notif.isError) {
          final index = _pending.indexWhere((item) => !item.isError);
          _pending.insert(index < 0 ? _pending.length : index, notif);
        } else {
          _pending.add(notif);
        }
        return;
      }
    }

    _hideTimer?.cancel();
    final token = ++_showToken;
    if (!mounted || _disposed) return;
    setState(() {
      _currentNotification = notif;
    });

    if (!mounted || _disposed) return;
    if (!_controller.isCompleted) {
      try {
        await _controller.forward().orCancel;
      } on TickerCanceled {
        return;
      }
      if (!mounted || _disposed || token != _showToken) return;
    }

    _hideTimer = Timer(Duration(seconds: notif.brief ? 3 : 4), () {
      if (!mounted || _disposed || token != _showToken) return;
      unawaited(_hide(token));
    });
  }

  Future<void> _openFolder(Uri folder) async {
    try {
      if (await launchUrl(folder, mode: LaunchMode.externalApplication)) return;
    } on Object catch (error) {
      debugPrint('Open folder failed: $error');
    }
    if (mounted) showAppError('Не удалось открыть папку');
  }

  Future<void> _hide(int token) async {
    if (!mounted || _disposed || token != _showToken) return;
    try {
      await _controller.reverse().orCancel;
    } on TickerCanceled {
      return;
    }
    if (!mounted || _disposed || token != _showToken) return;
    setState(() {
      _currentNotification = null;
    });
    if (_pending.isNotEmpty) {
      unawaited(_showNotification(_pending.removeAt(0)));
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _pending.clear();
    _showToken++;
    _hideTimer?.cancel();
    _hideTimer = null;
    _notificationEffect();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _offsetAnimation,
      builder: (context, child) {
        return Stack(
          alignment: Alignment.topCenter,
          children: [
            widget.child,
            if (_currentNotification != null)
              Positioned(
                top: 40,
                left: 0,
                right: 0,
                child: SlideTransition(
                  position: _offsetAnimation,
                  child: Center(
                    child: Material(
                      color: Colors.transparent,
                      child: Builder(
                        builder: (context) {
                          final cs = Theme.of(context).colorScheme;
                          final (
                            bgColor,
                            fgColor,
                          ) = switch (_currentNotification!.level) {
                            AppNotificationLevel.error => (
                              cs.error,
                              cs.onError,
                            ),
                            AppNotificationLevel.warning => (
                              cs.tertiary,
                              cs.onTertiary,
                            ),
                            AppNotificationLevel.success => (
                              cs.primary,
                              cs.onPrimary,
                            ),
                          };
                          return Container(
                            padding: EdgeInsets.symmetric(
                              horizontal: 24,
                              vertical: _currentNotification!.folder == null
                                  ? 12
                                  : 4,
                            ),
                            decoration: BoxDecoration(
                              color: bgColor,
                              borderRadius: BorderRadius.circular(100),
                              border: Border.all(
                                color: cs.onSurface.withValues(alpha: 0.1),
                              ),
                              boxShadow: const [
                                BoxShadow(
                                  color: Colors.black26,
                                  blurRadius: 20,
                                  offset: Offset(0, 10),
                                ),
                              ],
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  switch (_currentNotification!.level) {
                                    AppNotificationLevel.error =>
                                      Icons.error_outline_rounded,
                                    AppNotificationLevel.warning =>
                                      Icons.warning_amber_rounded,
                                    AppNotificationLevel.success =>
                                      Icons.check_circle_outline_rounded,
                                  },
                                  color: fgColor,
                                  size: 20,
                                ),
                                const SizedBox(width: 12),
                                Flexible(
                                  child: Text(
                                    _currentNotification!.message,
                                    style: TextStyle(
                                      color: fgColor,
                                      fontWeight: FontWeight.w600,
                                      fontSize: 14,
                                    ),
                                  ),
                                ),
                                if (_currentNotification!.folder
                                    case final folder?) ...[
                                  const SizedBox(width: 8),
                                  TextButton.icon(
                                    onPressed: () =>
                                        unawaited(_openFolder(folder)),
                                    style: TextButton.styleFrom(
                                      foregroundColor: fgColor,
                                    ),
                                    icon: const Icon(
                                      Icons.folder_open_rounded,
                                      size: 18,
                                    ),
                                    label: const Text('Открыть папку'),
                                  ),
                                ],
                              ],
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
