import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:webview_all/webview_all.dart';

const _geniusOrigin = 'https://genius.com';
const _searchPath = '/api/search/multi';
const _browserTimeout = Duration(seconds: 6);

bool _isGeniusUrl(Uri? url) =>
    url != null &&
    url.scheme == 'https' &&
    url.host == 'genius.com' &&
    url.port == 443 &&
    url.userInfo.isEmpty;

/// Reads a public Genius search response or lyric page in the system WebView.
Future<String?> loadGeniusPageInBrowser(String location) async {
  final url = Uri.tryParse(location);
  if (!_isGeniusUrl(url) ||
      WebViewPlatform.instance?.supportsOffscreenWebViews != true) {
    return null;
  }
  final target = url!;
  final isSearch = target.path == _searchPath;
  if (!isSearch && !target.path.endsWith('-lyrics')) return null;

  OffscreenWebViewSession? session;
  try {
    session = await OffscreenWebViewSession.create(
      onPermissionRequest: (request) => unawaited(request.deny()),
    );
    return await _readGeniusPage(session, target, isSearch);
  } on Object catch (error) {
    debugPrint('Genius WebView: $error');
    return null;
  } finally {
    if (session != null) {
      try {
        await session.close();
      } on Object catch (error) {
        debugPrint('Genius WebView close: $error');
      }
    }
  }
}

Future<String?> _readGeniusPage(
  OffscreenWebViewSession session,
  Uri target,
  bool isSearch,
) async {
  final controller = session.controller;
  final elapsed = Stopwatch()..start();
  Duration remaining() => _browserTimeout - elapsed.elapsed;
  await controller
      .setJavaScriptMode(JavaScriptMode.unrestricted)
      .timeout(remaining());
  await controller
      .setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: (request) =>
              !request.isMainFrame || _isGeniusUrl(Uri.tryParse(request.url))
              ? NavigationDecision.navigate
              : NavigationDecision.prevent,
        ),
      )
      .timeout(remaining());
  await controller.loadRequest(target).timeout(remaining());

  const ready =
      "location.origin === '$_geniusOrigin' && document.readyState !== 'loading'";
  const readSearch =
      '''
  (() => {
    if (!($ready) || location.pathname !== '$_searchPath') return '';
    const body = document.querySelector('pre')?.textContent ?? document.body?.textContent ?? '';
    try { return Array.isArray(JSON.parse(body).response?.sections) ? body : ''; }
    catch (_) { return ''; }
  })()
  ''';
  const readLyrics =
      '''
  (() => {
    if (!($ready) || !location.pathname.endsWith('-lyrics')) return '';
    const containers = document.querySelectorAll('[data-lyrics-container="true"]');
    return Array.from(containers, container => container.outerHTML).join('');
  })()
  ''';
  while (remaining() > Duration.zero) {
    try {
      final result = await controller
          .runJavaScriptReturningResult(isSearch ? readSearch : readLyrics)
          .timeout(remaining());
      if (result is String) {
        final value = result.startsWith('"') ? jsonDecode(result) : result;
        if (value is String && value.isNotEmpty) return value;
      }
    } on Exception {
      // The WebView may still be switching from its initial document.
    }
    await Future<void>.delayed(const Duration(milliseconds: 150));
  }
  return null;
}
