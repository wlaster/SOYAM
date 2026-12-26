import 'package:material_ui/material_ui.dart';

class SearchFieldIcon extends StatelessWidget {
  const SearchFieldIcon({
    required this.coverInset,
    required this.size,
    this.color,
    this.icon = Icons.search,
    super.key,
  });

  final double coverInset;
  final double size;
  final Color? color;
  final IconData icon;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(
      // The Material search glyph starts 3 units into its 24-unit box.
      left: coverInset - size / 8,
      right: 12,
    ),
    child: Align(
      alignment: Alignment.centerLeft,
      widthFactor: 1,
      heightFactor: 1,
      child: Icon(icon, size: size, color: color),
    ),
  );
}
