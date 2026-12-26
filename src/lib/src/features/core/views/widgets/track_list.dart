import 'dart:io';

import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:material_ui/material_ui.dart';

abstract final class DesktopTrackLayout {
  static const double leadingInset = 20;

  static double horizontalPadding({required bool isNarrow}) =>
      isNarrow ? 8 : 12;

  static double coverInset({required bool isNarrow}) =>
      horizontalPadding(isNarrow: isNarrow) + leadingInset;
}

abstract final class MobileTrackLayout {
  static const double coverSize = 40;
  static const double rowHeight = 64;
  static const double gap = 9;
  static const double inset = 20;
  static const double textGap = 10;
  static const double coverInset = (rowHeight - coverSize) / 2;
  static const contentPadding = EdgeInsets.fromLTRB(
    coverInset,
    coverInset,
    4,
    coverInset,
  );
  static EdgeInsets rowPadding(
    int index,
    int count, [
    double inset = MobileTrackLayout.inset,
  ]) => EdgeInsets.fromLTRB(inset, 0, inset, index + 1 < count ? gap : 0);
}

/// Rows own their interactions. An extra focusable segmented card can change
/// the child tree when a menu gains focus, disposing the open MenuAnchor.
class AppTrackList extends StatelessWidget {
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final EdgeInsetsGeometry padding;
  final EdgeInsetsGeometry margin;
  final EdgeInsetsGeometry listPadding;
  final ScrollPhysics? physics;
  final bool addAutomaticKeepAlives;
  final double? cacheExtent;
  final double mobileInset;

  const AppTrackList.builder({
    required this.itemCount,
    required this.itemBuilder,
    this.padding = EdgeInsets.zero,
    this.margin = EdgeInsets.zero,
    this.listPadding = EdgeInsets.zero,
    this.physics,
    this.addAutomaticKeepAlives = true,
    this.cacheExtent,
    this.mobileInset = MobileTrackLayout.inset,
    super.key,
  });

  @override
  Widget build(BuildContext context) => Padding(
    padding: Platform.isAndroid ? EdgeInsets.zero : margin,
    child: ListView.builder(
      physics: physics,
      itemCount: itemCount,
      padding: listPadding,
      scrollCacheExtent: cacheExtent == null
          ? null
          : ScrollCacheExtent.pixels(cacheExtent!),
      addAutomaticKeepAlives: addAutomaticKeepAlives,
      itemBuilder: (context, index) => _trackListItem(
        context,
        index,
        itemCount,
        padding,
        itemBuilder,
        mobileInset,
      ),
    ),
  );
}

class AppSliverTrackList extends StatelessWidget {
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final EdgeInsetsGeometry padding;
  final bool addAutomaticKeepAlives;

  const AppSliverTrackList({
    required this.itemCount,
    required this.itemBuilder,
    this.padding = EdgeInsets.zero,
    this.addAutomaticKeepAlives = true,
    super.key,
  });

  @override
  Widget build(BuildContext context) => SliverList(
    delegate: SliverChildBuilderDelegate(
      (context, index) =>
          _trackListItem(context, index, itemCount, padding, itemBuilder),
      childCount: itemCount,
      addAutomaticKeepAlives: addAutomaticKeepAlives,
    ),
  );
}

Widget _trackListItem(
  BuildContext context,
  int index,
  int count,
  EdgeInsetsGeometry padding,
  IndexedWidgetBuilder builder, [
  double mobileInset = MobileTrackLayout.inset,
]) => Padding(
  padding: Platform.isAndroid
      ? MobileTrackLayout.rowPadding(index, count, mobileInset)
      : padding.add(EdgeInsets.only(bottom: index + 1 < count ? 3 : 0)),
  child: builder(context, index),
);
