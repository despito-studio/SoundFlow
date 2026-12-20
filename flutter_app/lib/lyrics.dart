import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';

import 'design.dart';
import 'l10n.dart';
import 'text_polish.dart';

class LyricLine {
  const LyricLine({required this.seconds, required this.text});
  final double seconds;
  final String text;
}

class LyricsResult {
  const LyricsResult({
    this.synced = const [],
    this.plain = const [],
    this.instrumental = false,
    this.source = '',
  });

  final List<LyricLine> synced;
  final List<String> plain;
  final bool instrumental;
  final String source;

  bool get hasSynced => synced.isNotEmpty;
  bool get hasPlain => plain.isNotEmpty;
  bool get isEmpty => !hasSynced && !hasPlain && !instrumental;
}

final RegExp _lrcLineRe = RegExp(r'\[(\d{1,3}):(\d{2})(?:\.(\d{1,3}))?\]');
final RegExp _featRe = RegExp(
  r'\s*(?:\(|\[)?(?:feat\.?|ft\.?|featuring)\s+[^\)\]]+(?:\)|\])?',
  caseSensitive: false,
);

List<LyricLine> parseLrc(String raw) {
  final out = <LyricLine>[];
  for (final rawLine in raw.split('\n')) {
    final matches = _lrcLineRe.allMatches(rawLine).toList();
    if (matches.isEmpty) continue;
    final text = rawLine.replaceAll(_lrcLineRe, '').trim();
    if (text.isEmpty) continue;
    for (final m in matches) {
      final min = int.tryParse(m.group(1) ?? '') ?? 0;
      final sec = int.tryParse(m.group(2) ?? '') ?? 0;
      final fracStr = m.group(3) ?? '';
      double frac = 0;
      if (fracStr.isNotEmpty) {
        final v = int.tryParse(fracStr) ?? 0;
        frac = fracStr.length == 3
            ? v / 1000.0
            : fracStr.length == 2
            ? v / 100.0
            : v / 10.0;
      }
      out.add(LyricLine(seconds: min * 60.0 + sec + frac, text: text));
    }
  }
  out.sort((a, b) => a.seconds.compareTo(b.seconds));
  return out;
}

/// Zero-dependency LRCLIB synced lyrics client with a bounded 40-entry RAM cache.
class LyricsService {
  LyricsService._();
  static final LyricsService instance = LyricsService._();

  final Map<String, LyricsResult> _cache = {};
  final Map<String, Future<LyricsResult>> _inflight = {};
  static const int _maxCache = 40;

  void clearKey(String key) => _cache.remove(key);

  Future<LyricsResult> fetch({
    required String cacheKey,
    required String rawTitle,
    required String rawArtist,
    double durationSeconds = 0,
    bool force = false,
  }) {
    if (!force && _cache.containsKey(cacheKey)) {
      return Future.value(_cache[cacheKey]!);
    }
    if (!force && _inflight.containsKey(cacheKey)) {
      return _inflight[cacheKey]!;
    }
    final future = _fetchUncached(
      cacheKey: cacheKey,
      rawTitle: rawTitle,
      rawArtist: rawArtist,
      durationSeconds: durationSeconds,
    );
    _inflight[cacheKey] = future;
    future.whenComplete(() => _inflight.remove(cacheKey));
    return future;
  }

  Future<LyricsResult> _fetchUncached({
    required String cacheKey,
    required String rawTitle,
    required String rawArtist,
    required double durationSeconds,
  }) async {
    var title = cleanDisplayTitle(rawTitle).replaceAll(_featRe, '').trim();
    var artist = cleanDisplayArtist(rawArtist).replaceAll(_featRe, '').trim();

    // Many YouTube/SoundCloud uploads use "Artist - Song Title" inside the title field.
    final dashIdx = title.indexOf(' - ');
    if (dashIdx > 1 && dashIdx < title.length - 3) {
      final left = title.substring(0, dashIdx).trim();
      final right = title.substring(dashIdx + 3).trim();
      if (artist.isEmpty ||
          artist.toLowerCase().contains('music') ||
          artist.toLowerCase().contains('vevo') ||
          !title.toLowerCase().contains(artist.toLowerCase())) {
        artist = left;
        title = right;
      }
    }

    if (title.isEmpty) return const LyricsResult();

    final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      // 1. Exact lookup via /api/get
      final getParams = <String, String>{
        'track_name': title,
        if (artist.isNotEmpty) 'artist_name': artist,
        if (durationSeconds >= 10 && durationSeconds <= 1800)
          'duration': durationSeconds.round().toString(),
      };
      final direct = await _getJson(
        client,
        Uri.https('lrclib.net', '/api/get', getParams),
      );
      if (direct is Map<String, dynamic>) {
        final parsed = _parseEntry(direct);
        if (!parsed.isEmpty) {
          _remember(cacheKey, parsed);
          return parsed;
        }
      }

      // 2. Fallback fuzzy search via /api/search
      final query = artist.isEmpty ? title : '$artist $title';
      final list = await _getJson(
        client,
        Uri.https('lrclib.net', '/api/search', {'q': query}),
      );
      if (list is List && list.isNotEmpty) {
        Map<String, dynamic>? best;
        for (final item in list) {
          if (item is! Map<String, dynamic>) continue;
          final hasSynced =
              (item['syncedLyrics']?.toString().trim().isNotEmpty ?? false);
          if (hasSynced) {
            best = item;
            break;
          }
          best ??= item;
        }
        if (best != null) {
          final parsed = _parseEntry(best);
          _remember(cacheKey, parsed);
          return parsed;
        }
      }
      const empty = LyricsResult();
      _remember(cacheKey, empty);
      return empty;
    } catch (_) {
      return const LyricsResult();
    } finally {
      client.close(force: false);
    }
  }

  Future<dynamic> _getJson(HttpClient client, Uri uri) async {
    final req = await client.getUrl(uri).timeout(const Duration(seconds: 7));
    req.headers.set(HttpHeaders.userAgentHeader, 'SoundFlow/2.1 (Windows)');
    req.headers.set(HttpHeaders.acceptHeader, 'application/json');
    final resp = await req.close().timeout(const Duration(seconds: 7));
    if (resp.statusCode != 200) {
      await resp.drain<void>();
      return null;
    }
    final body = await resp.transform(utf8.decoder).join();
    return jsonDecode(body);
  }

  LyricsResult _parseEntry(Map<String, dynamic> m) {
    if (m['instrumental'] == true) {
      return const LyricsResult(instrumental: true, source: 'LRCLIB');
    }
    final syncedRaw = m['syncedLyrics']?.toString() ?? '';
    final plainRaw = m['plainLyrics']?.toString() ?? '';
    final synced = syncedRaw.isNotEmpty ? parseLrc(syncedRaw) : <LyricLine>[];
    final plain = plainRaw.isNotEmpty
        ? plainRaw
              .split('\n')
              .map((l) => l.trim())
              .where((l) => l.isNotEmpty)
              .toList()
        : <String>[];
    return LyricsResult(synced: synced, plain: plain, source: 'LRCLIB');
  }

  void _remember(String key, LyricsResult result) {
    if (_cache.length >= _maxCache && !_cache.containsKey(key)) {
      _cache.remove(_cache.keys.first);
    }
    _cache[key] = result;
  }
}

/// Interactive karaoke-style synced lyrics list for the Immersive Stage.
class SyncedLyricsView extends StatefulWidget {
  const SyncedLyricsView({
    super.key,
    required this.trackKey,
    required this.title,
    required this.artist,
    required this.position,
    required this.duration,
    required this.fg,
    required this.onSeek,
    this.offline = false,
  });

  final String trackKey;
  final String title;
  final String artist;
  final double position;
  final double duration;
  final Color fg;
  final ValueChanged<double>? onSeek;
  final bool offline;

  @override
  State<SyncedLyricsView> createState() => _SyncedLyricsViewState();
}

class _SyncedLyricsViewState extends State<SyncedLyricsView> {
  final ScrollController _scroll = ScrollController();
  LyricsResult? _result;
  bool _loading = false;
  int _lastActive = -1;
  DateTime _userScrollUntil = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant SyncedLyricsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.trackKey != widget.trackKey) {
      _lastActive = -1;
      _load();
    } else if (_result != null && _result!.hasSynced) {
      _syncScroll();
    }
  }

  Future<void> _load({bool force = false}) async {
    if (widget.trackKey.isEmpty || widget.offline) {
      if (mounted) {
        setState(() {
          _result = const LyricsResult();
          _loading = false;
        });
      }
      return;
    }
    setState(() => _loading = true);
    final key = widget.trackKey;
    final res = await LyricsService.instance.fetch(
      cacheKey: key,
      rawTitle: widget.title,
      rawArtist: widget.artist,
      durationSeconds: widget.duration,
      force: force,
    );
    if (!mounted || widget.trackKey != key) return;
    setState(() {
      _result = res;
      _loading = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _syncScroll(jump: true);
    });
  }

  int _activeIndex(List<LyricLine> lines) {
    var idx = -1;
    final pos = widget.position + 0.25;
    for (var i = 0; i < lines.length; i++) {
      if (lines[i].seconds <= pos) {
        idx = i;
      } else {
        break;
      }
    }
    return idx;
  }

  void _syncScroll({bool jump = false}) {
    final res = _result;
    if (res == null || !res.hasSynced || !_scroll.hasClients) return;
    final idx = _activeIndex(res.synced);
    if (idx == _lastActive && !jump) return;
    _lastActive = idx;
    if (idx < 0 || DateTime.now().isBefore(_userScrollUntil)) return;
    final target = (idx * 58.0 - 110.0).clamp(
      0.0,
      _scroll.position.maxScrollExtent,
    );
    if (jump || MediaQuery.maybeDisableAnimationsOf(context) == true) {
      _scroll.jumpTo(target);
    } else {
      _scroll.animateTo(
        target,
        duration: const Duration(milliseconds: 360),
        curve: Curves.easeOutCubic,
      );
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return Center(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: widget.fg.withValues(alpha: .7),
              ),
            ),
            const SizedBox(width: 12),
            Text(
              'Шукаємо текст пісні…'.tr(context),
              style: TextStyle(
                fontSize: 14,
                color: widget.fg.withValues(alpha: .72),
              ),
            ),
          ],
        ),
      );
    }

    final res = _result;
    if (res == null || res.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.lyrics_outlined,
              size: 36,
              color: widget.fg.withValues(alpha: .35),
            ),
            const SizedBox(height: 12),
            Text(
              'Текст для цього треку не знайдено'.tr(context),
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: widget.fg.withValues(alpha: .72),
              ),
            ),
            const SizedBox(height: 10),
            TextButton.icon(
              onPressed: () => _load(force: true),
              icon: Icon(
                Icons.refresh_rounded,
                size: 16,
                color: widget.fg.withValues(alpha: .8),
              ),
              label: Text(
                'Повторити пошук'.tr(context),
                style: TextStyle(color: widget.fg.withValues(alpha: .85)),
              ),
            ),
          ],
        ),
      );
    }

    if (res.instrumental) {
      return Center(
        child: Text(
          'Інструментальна композиція'.tr(context),
          style: TextStyle(
            fontFamily: SoundFlowType.heading,
            fontSize: 22,
            fontWeight: FontWeight.w700,
            color: widget.fg.withValues(alpha: .65),
          ),
        ),
      );
    }

    if (res.hasSynced) {
      final active = _activeIndex(res.synced);
      return NotificationListener<UserScrollNotification>(
        onNotification: (_) {
          _userScrollUntil = DateTime.now().add(const Duration(seconds: 4));
          return false;
        },
        child: ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (bounds) => const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Colors.transparent,
              Colors.white,
              Colors.white,
              Colors.transparent,
            ],
            stops: [0.0, 0.08, 0.88, 1.0],
          ).createShader(bounds),
          child: ListView.builder(
            controller: _scroll,
            padding: const EdgeInsets.symmetric(vertical: 48),
            itemCount: res.synced.length,
            itemBuilder: (context, i) {
              final line = res.synced[i];
              final isCurrent = i == active;
              final isPast = i < active;
              return InkWell(
                onTap: widget.onSeek == null
                    ? null
                    : () => widget.onSeek!(line.seconds),
                borderRadius: BorderRadius.circular(10),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 10,
                  ),
                  child: AnimatedDefaultTextStyle(
                    duration: const Duration(milliseconds: 220),
                    curve: Curves.easeOutCubic,
                    style: TextStyle(
                      fontFamily: SoundFlowType.heading,
                      fontSize: isCurrent ? 27 : 21,
                      height: 1.24,
                      letterSpacing: -0.4,
                      fontWeight: isCurrent ? FontWeight.w700 : FontWeight.w600,
                      color: widget.fg.withValues(
                        alpha: isCurrent
                            ? 1.0
                            : isPast
                            ? 0.34
                            : 0.52,
                      ),
                    ),
                    child: Text(line.text),
                  ),
                ),
              );
            },
          ),
        ),
      );
    }

    return ShaderMask(
      blendMode: BlendMode.dstIn,
      shaderCallback: (bounds) => const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          Colors.transparent,
          Colors.white,
          Colors.white,
          Colors.transparent,
        ],
        stops: [0.0, 0.08, 0.90, 1.0],
      ).createShader(bounds),
      child: ListView.builder(
        padding: const EdgeInsets.symmetric(vertical: 36),
        itemCount: res.plain.length,
        itemBuilder: (context, i) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 7),
          child: Text(
            res.plain[i],
            style: TextStyle(
              fontFamily: SoundFlowType.heading,
              fontSize: 20,
              height: 1.32,
              fontWeight: FontWeight.w600,
              color: widget.fg.withValues(alpha: .82),
            ),
          ),
        ),
      ),
    );
  }
}
