import 'package:material_ui/material_ui.dart';
import 'package:yayma/src/features/core/views/widgets/common_ui.dart';

class ArtistAudience extends StatelessWidget {
  final int? yandexListeners;
  const ArtistAudience({this.yandexListeners, super.key});
  @override
  Widget build(BuildContext context) {
    final count = yandexListeners;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        ClipOval(
          child: Image.asset(
            'assets/icons/yandex_music.png',
            width: 24,
            height: 24,
            fit: BoxFit.cover,
            semanticLabel: 'Яндекс Музыка',
          ),
        ),
        const SizedBox(width: 8),
        Text(
          count == null ? '—' : '${formatCompactAudience(count)} в месяц',
          style: TextStyle(
            fontSize: 18,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}
