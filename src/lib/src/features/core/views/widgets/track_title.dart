import 'package:material_ui/material_ui.dart';

/// Shared song title metrics from the desktop player. Weight stays local.
TextStyle trackTitleStyle(
  BuildContext context, {
  FontWeight weight = FontWeight.w800,
  TextDecoration? decoration,
}) => TextStyle(
  fontFamily: 'Google Sans',
  color: Theme.of(context).colorScheme.onSurface,
  fontSize: MediaQuery.sizeOf(context).width < 800 ? 15 : 17,
  fontWeight: weight,
  height: 1.15,
  letterSpacing: -0.4,
  decoration: decoration,
);

class TrackTitleWithBadge extends StatelessWidget {
  final Widget title;
  final bool isExplicit;
  final bool centerTitle;

  const TrackTitleWithBadge({
    required this.title,
    required this.isExplicit,
    this.centerTitle = false,
    super.key,
  });

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      if (isExplicit && centerTitle)
        const Visibility(
          visible: false,
          maintainState: true,
          maintainAnimation: true,
          maintainSize: true,
          child: ExplicitTrackBadge(),
        ),
      Flexible(child: title),
      if (isExplicit)
        const Padding(
          padding: EdgeInsets.only(top: 2),
          child: ExplicitTrackBadge(),
        ),
    ],
  );
}

class ExplicitTrackBadge extends StatelessWidget {
  const ExplicitTrackBadge({super.key});
  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.onSurfaceVariant;
    return Tooltip(
      message: 'Взрослый контент',
      child: Container(
        margin: const EdgeInsets.only(left: 6),
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.18),
          borderRadius: BorderRadius.circular(3),
        ),
        child: Text(
          'E',
          style: TextStyle(
            fontSize: 10,
            fontWeight: FontWeight.w700,
            color: color,
          ),
        ),
      ),
    );
  }
}
