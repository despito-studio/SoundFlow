import 'dart:async';

import 'package:flutter/material.dart';

final RegExp _noiseBracketPattern = RegExp(
  r'\s*[\(\[\{]\s*(?:official(?:\s+(?:music|lyric|lyrics|audio|visualizer|visualiser|hd|4k|mv|full))?(?:\s+video|\s+audio)?|music\s+video|lyric(?:s)?\s+video|visualizer|visualiser|audio(?:\s+only)?|full\s+(?:song|audio|hd)|hd|hq|4k|mv|explicit|clean|prod\.?\s+by[^\)\]\}]*)\s*[\)\]\}]',
  caseSensitive: false,
);

final RegExp _noisePipePattern = RegExp(
  r'\s*[\|•]\s*(?:official(?:\s+(?:music|lyric|audio|video|visualizer))?|lyrics?|audio|hd|hq|4k|mv)\s*$',
  caseSensitive: false,
);

final RegExp _multiSpacePattern = RegExp(r'\s{2,}');

/// Removes noisy YouTube/SoundCloud suffixes like "(Official Video)" or "[HQ]"
/// for presentation only, without altering stored track metadata.
String cleanDisplayTitle(String raw, {bool enabled = true}) {
  if (!enabled || raw.isEmpty) return raw;
  var cleaned = raw.replaceAll(_noiseBracketPattern, '');
  cleaned = cleaned.replaceAll(_noisePipePattern, '');
  cleaned = cleaned.replaceAll(_multiSpacePattern, ' ').trim();
  // Trim trailing dangling separators left after stripping.
  while (cleaned.endsWith('-') ||
      cleaned.endsWith('|') ||
      cleaned.endsWith('–') ||
      cleaned.endsWith('—')) {
    cleaned = cleaned.substring(0, cleaned.length - 1).trim();
  }
  return cleaned.length >= 2 ? cleaned : raw;
}

/// Cleans YouTube "- Topic" suffixes from artist names for display & lyrics lookup.
String cleanDisplayArtist(String raw) {
  final trimmed = raw.trim();
  if (trimmed.toLowerCase().endsWith(' - topic') && trimmed.length > 8) {
    return trimmed.substring(0, trimmed.length - 8).trim();
  }
  return trimmed;
}

/// Single-line text that renders a zero-cost `Text` when it fits, and smoothly
/// glides with a soft edge-fade `ShaderMask` when overflowing and active/hovered.
class MarqueeText extends StatefulWidget {
  const MarqueeText(
    this.text, {
    super.key,
    required this.style,
    this.animate = true,
    this.hoverOnly = false,
    this.textAlign = TextAlign.start,
  });

  final String text;
  final TextStyle style;
  final bool animate;
  final bool hoverOnly;
  final TextAlign textAlign;

  @override
  State<MarqueeText> createState() => _MarqueeTextState();
}

class _MarqueeTextState extends State<MarqueeText> {
  final ScrollController _scroll = ScrollController();
  Timer? _loopTimer;
  bool _hovered = false;
  bool _overflowing = false;
  bool _atStart = true;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    final start = _scroll.offset <= 1.0;
    if (start != _atStart && mounted) {
      setState(() => _atStart = start);
    }
  }

  @override
  void didUpdateWidget(covariant MarqueeText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text) {
      _stopMarquee(reset: true);
    }
    _syncMarquee();
  }

  void _syncMarquee() {
    final disabled =
        !mounted ||
        MediaQuery.maybeDisableAnimationsOf(context) == true ||
        !TickerMode.valuesOf(context).enabled;
    final want =
        _overflowing &&
        widget.animate &&
        !disabled &&
        (!widget.hoverOnly || _hovered);
    if (want) {
      _startMarquee();
    } else {
      _stopMarquee(reset: !want && !_hovered);
    }
  }

  void _startMarquee() {
    if (_loopTimer != null) return;
    _loopTimer = Timer(const Duration(milliseconds: 1400), _stepForward);
  }

  Future<void> _stepForward() async {
    _loopTimer = null;
    if (!mounted || !_scroll.hasClients) return;
    final maxExtent = _scroll.position.maxScrollExtent;
    if (maxExtent <= 4) return;
    final ms = (maxExtent * 28).round().clamp(1800, 9000);
    try {
      await _scroll.animateTo(
        maxExtent,
        duration: Duration(milliseconds: ms),
        curve: Curves.linear,
      );
      if (!mounted) return;
      _loopTimer = Timer(const Duration(milliseconds: 1500), _stepBack);
    } catch (_) {}
  }

  Future<void> _stepBack() async {
    _loopTimer = null;
    if (!mounted || !_scroll.hasClients) return;
    try {
      await _scroll.animateTo(
        0,
        duration: const Duration(milliseconds: 520),
        curve: Curves.easeOutCubic,
      );
      if (!mounted) return;
      _syncMarquee();
    } catch (_) {}
  }

  void _stopMarquee({bool reset = false}) {
    _loopTimer?.cancel();
    _loopTimer = null;
    if (reset && _scroll.hasClients && _scroll.offset > 0) {
      _scroll.jumpTo(0);
    }
  }

  @override
  void dispose() {
    _loopTimer?.cancel();
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxW = constraints.maxWidth;
        if (!maxW.isFinite || maxW <= 0) {
          return Text(
            widget.text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: widget.textAlign,
            style: widget.style,
          );
        }
        final tp = TextPainter(
          text: TextSpan(text: widget.text, style: widget.style),
          maxLines: 1,
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout();
        final fits = tp.width <= maxW + 1.0;
        if (_overflowing != !fits) {
          _overflowing = !fits;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _syncMarquee();
          });
        }
        if (fits) {
          return SizedBox(
            width: maxW,
            child: Text(
              widget.text,
              maxLines: 1,
              textAlign: widget.textAlign,
              style: widget.style,
            ),
          );
        }
        return MouseRegion(
          onEnter: (_) {
            if (!_hovered) {
              _hovered = true;
              _syncMarquee();
            }
          },
          onExit: (_) {
            if (_hovered) {
              _hovered = false;
              _syncMarquee();
            }
          },
          child: ShaderMask(
            blendMode: BlendMode.dstIn,
            shaderCallback: (bounds) => LinearGradient(
              colors: [
                _atStart ? Colors.white : Colors.transparent,
                Colors.white,
                Colors.white,
                Colors.transparent,
              ],
              stops: const [0.0, 0.05, 0.90, 1.0],
            ).createShader(bounds),
            child: SingleChildScrollView(
              controller: _scroll,
              scrollDirection: Axis.horizontal,
              physics: const NeverScrollableScrollPhysics(),
              child: Padding(
                padding: const EdgeInsets.only(right: 22),
                child: Text(widget.text, maxLines: 1, style: widget.style),
              ),
            ),
          ),
        );
      },
    );
  }
}
