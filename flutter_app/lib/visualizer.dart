import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'core.dart';
import 'design.dart';

/// Shared ~20 FPS pulse for all active audio visualizers, mesh backdrops, and
/// reactive glows so multiple widgets never spin separate 60-144 FPS vsync
/// tickers. Automatically stops at 0 FPS when paused, hidden, or minimized.
class _VisualizerClock extends ValueNotifier<int> {
  _VisualizerClock() : super(0);
  Timer? _timer;
  int _activeCount = 0;

  void attach() {
    _activeCount++;
    _ensureRunning();
  }

  void detach() {
    if (_activeCount > 0) _activeCount--;
    if (_activeCount == 0) {
      _timer?.cancel();
      _timer = null;
    }
  }

  void _ensureRunning() {
    if (_timer != null || _activeCount <= 0) return;
    _timer = Timer.periodic(const Duration(milliseconds: 50), (_) {
      if (_activeCount <= 0) {
        _timer?.cancel();
        _timer = null;
        return;
      }
      value = (value + 1) & 0x3fffffff;
    });
  }
}

final _vizClock = _VisualizerClock();
ValueListenable<int> get vizClockListenable => _vizClock;
void vizClockAttach() => _vizClock.attach();
void vizClockDetach() => _vizClock.detach();

/// Live UI preferences for the Cider / Apple Music inspired SoundFlow Preview.
class RedesignPrefs extends ChangeNotifier {
  String vizMode = 'bars'; // 'bars' | 'wave' | 'mirror' | 'radial' | 'off'
  bool showLibrarySidebar = true;
  bool showQueuePanel = true;
  bool immersiveOpen = false;
  int immersiveTab = 0; // 0 = Focus View, 1 = Synced Lyrics, 2 = Live Visualizer
  bool vinylMode = false;
  bool miniPlayerOpen = false;
  bool soundFxOpen = false;
  bool commandPaletteOpen = false;
  bool pinnedExpanded = true;
  bool recentsExpanded = true;
  bool playlistsExpanded = true;

  bool get immersiveVisualizerTab => immersiveTab == 2;

  void cycleVizMode() {
    const order = ['bars', 'wave', 'mirror', 'radial', 'off'];
    vizMode = order[(order.indexOf(vizMode) + 1) % order.length];
    notifyListeners();
  }

  void setVizMode(String mode) {
    if (vizMode == mode) return;
    vizMode = mode;
    notifyListeners();
  }

  void toggleLibrarySidebar() {
    showLibrarySidebar = !showLibrarySidebar;
    notifyListeners();
  }

  void toggleQueuePanel() {
    showQueuePanel = !showQueuePanel;
    notifyListeners();
  }

  void setImmersive(bool value) {
    if (immersiveOpen == value) return;
    immersiveOpen = value;
    if (value) soundFxOpen = false;
    notifyListeners();
  }

  void toggleImmersive() => setImmersive(!immersiveOpen);

  void setImmersiveTab(int tab) {
    final next = tab.clamp(0, 2);
    if (immersiveTab == next && immersiveOpen) return;
    immersiveTab = next;
    immersiveOpen = true;
    notifyListeners();
  }

  void setImmersiveVisualizerTab(bool value) {
    final next = value ? 2 : 0;
    if (immersiveTab == next) return;
    immersiveTab = next;
    notifyListeners();
  }

  void toggleVinylMode() {
    vinylMode = !vinylMode;
    notifyListeners();
  }

  void toggleMiniPlayer() {
    miniPlayerOpen = !miniPlayerOpen;
    notifyListeners();
  }

  void setSoundFx(bool value) {
    if (soundFxOpen == value) return;
    soundFxOpen = value;
    notifyListeners();
  }

  void toggleSoundFx() => setSoundFx(!soundFxOpen);

  void setCommandPalette(bool value) {
    if (commandPaletteOpen == value) return;
    commandPaletteOpen = value;
    notifyListeners();
  }

  void toggleCommandPalette() => setCommandPalette(!commandPaletteOpen);

  void togglePinned() {
    pinnedExpanded = !pinnedExpanded;
    notifyListeners();
  }

  void toggleRecents() {
    recentsExpanded = !recentsExpanded;
    notifyListeners();
  }

  void togglePlaylists() {
    playlistsExpanded = !playlistsExpanded;
    notifyListeners();
  }
}

final redesignPrefs = RedesignPrefs();

/// Harmonious 3-color ambient studio palette per track (0 extra RAM, 0 network).
(Color, Color, Color) ambientPaletteFor(String seedKey) {
  const palettes = [
    (Color(0xff94315a), Color(0xff3e2a6d), Color(0xfff15c7a)), // velvet magenta-plum
    (Color(0xff265b8c), Color(0xff1e3758), Color(0xff7ec8ff)), // deep ocean sapphire
    (Color(0xff8e5328), Color(0xff522a38), Color(0xfff3a867)), // warm amber copper
    (Color(0xff2e6b50), Color(0xff1d3d4a), Color(0xff6de0a8)), // deep emerald pine
    (Color(0xff683c8c), Color(0xff2c3673), Color(0xffc6a8ff)), // twilight violet
    (Color(0xff8a303b), Color(0xff4c2444), Color(0xffff8a98)), // velvet crimson
  ];
  if (seedKey.isEmpty) return palettes.first;
  var hash = 0;
  for (var i = 0; i < seedKey.length; i++) {
    hash = (hash * 31 + seedKey.codeUnitAt(i)) & 0x7fffffff;
  }
  return palettes[hash % palettes.length];
}

/// Deterministic rich muted ambient glow color per track (0 extra RAM, 0 blur).
Color ambientToneFor(String seedKey) => ambientPaletteFor(seedKey).$1;

/// Lightweight vector audio visualizer with gravity peak-hold caps, hover dock
/// magnification, floating timestamp tooltip, A-B loop region markers, and radial halo.
class SoundFlowVisualizer extends StatefulWidget {
  const SoundFlowVisualizer({
    super.key,
    required this.playing,
    required this.progress,
    required this.volume,
    required this.mode,
    required this.accent,
    required this.muted,
    this.height = 30,
    this.onSeekFraction,
    this.seed = 1,
    this.readSpectrum,
    this.durationSeconds = 0,
    this.loopAFrac,
    this.loopBFrac,
    this.showPeaks = true,
    this.secondaryAccent,
  });

  final bool playing;
  final double progress;
  final double volume;
  final String mode;
  final Color accent;
  final Color muted;
  final double height;
  final ValueChanged<double>? onSeekFraction;
  final int seed;
  final bool Function(Float32List out)? readSpectrum;
  final double durationSeconds;
  final double? loopAFrac;
  final double? loopBFrac;
  final bool showPeaks;
  final Color? secondaryAccent;

  @override
  State<SoundFlowVisualizer> createState() => _SoundFlowVisualizerState();
}

class _SoundFlowVisualizerState extends State<SoundFlowVisualizer> {
  final Float32List _liveBands = Float32List(32);
  final Float32List _peaks = Float32List(64);
  final Float32List _peakHold = Float32List(64);
  double? _dragFraction;
  double? _hoverFraction;
  bool _attached = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncTicker();
  }

  @override
  void didUpdateWidget(covariant SoundFlowVisualizer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.playing != widget.playing || oldWidget.mode != widget.mode) {
      _syncTicker();
      if (!widget.playing) {
        _peaks.fillRange(0, _peaks.length, 0);
        _peakHold.fillRange(0, _peakHold.length, 0);
      }
    }
    if (oldWidget.seed != widget.seed) {
      _peaks.fillRange(0, _peaks.length, 0);
      _peakHold.fillRange(0, _peakHold.length, 0);
    }
  }

  void _syncTicker() {
    final disabled =
        mounted &&
        (MediaQuery.maybeDisableAnimationsOf(context) == true ||
            !TickerMode.valuesOf(context).enabled);
    final shouldRun = widget.playing && widget.mode != 'off' && !disabled;
    if (shouldRun && !_attached) {
      _attached = true;
      _vizClock.attach();
    } else if (!shouldRun && _attached) {
      _attached = false;
      _vizClock.detach();
    }
  }

  @override
  void dispose() {
    if (_attached) {
      _attached = false;
      _vizClock.detach();
    }
    super.dispose();
  }

  double _fractionFor(double dx, double width) =>
      width <= 0 ? 0 : (dx / width).clamp(0.0, 1.0);

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final width = box.maxWidth;
      final effectiveProgress = (_dragFraction ?? widget.progress).clamp(
        0.0,
        1.0,
      );
      final pointerFrac = _dragFraction ?? _hoverFraction;
      final showTimePill =
          pointerFrac != null &&
          widget.onSeekFraction != null &&
          widget.durationSeconds > 0 &&
          widget.mode != 'radial';

      return MouseRegion(
        cursor: widget.onSeekFraction != null
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        onHover: widget.onSeekFraction == null
            ? null
            : (e) {
                final f = _fractionFor(e.localPosition.dx, width);
                if (_hoverFraction == null || (f - _hoverFraction!).abs() > 0.004) {
                  setState(() => _hoverFraction = f);
                }
              },
        onExit: (_) {
          if (_hoverFraction != null) {
            setState(() => _hoverFraction = null);
          }
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: widget.onSeekFraction == null
              ? null
              : (d) => widget.onSeekFraction!(
                  _fractionFor(d.localPosition.dx, width),
                ),
          onHorizontalDragStart: widget.onSeekFraction == null
              ? null
              : (d) => setState(
                  () => _dragFraction = _fractionFor(d.localPosition.dx, width),
                ),
          onHorizontalDragUpdate: widget.onSeekFraction == null
              ? null
              : (d) => setState(
                  () => _dragFraction = _fractionFor(d.localPosition.dx, width),
                ),
          onHorizontalDragEnd: widget.onSeekFraction == null
              ? null
              : (_) {
                  final target = _dragFraction;
                  setState(() => _dragFraction = null);
                  if (target != null) widget.onSeekFraction!(target);
                },
          onHorizontalDragCancel: () => setState(() => _dragFraction = null),
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              RepaintBoundary(
                child: SizedBox(
                  height: widget.height,
                  width: double.infinity,
                  child: ValueListenableBuilder<int>(
                    valueListenable: _vizClock,
                    builder: (context, tick, _) {
                      final hasLive =
                          _attached &&
                          widget.playing &&
                          widget.readSpectrum != null &&
                          widget.readSpectrum!(_liveBands);
                      return CustomPaint(
                        isComplex: false,
                        willChange: _attached,
                        painter: _VisualizerPainter(
                          phase: (tick % 240) * (math.pi * 2 / 240) * 12,
                          playing: widget.playing,
                          progress: effectiveProgress,
                          volume: widget.volume.clamp(0.0, 1.0),
                          mode: widget.mode,
                          accent: widget.accent,
                          secondaryAccent:
                              widget.secondaryAccent ??
                              Color.lerp(widget.accent, Colors.white, 0.35)!,
                          muted: widget.muted,
                          seed: widget.seed,
                          liveBands: hasLive ? _liveBands : null,
                          peaks: _peaks,
                          peakHold: _peakHold,
                          showPeaks: widget.showPeaks && widget.height >= 26,
                          hoverFraction:
                              widget.mode == 'radial' ? null : pointerFrac,
                          loopAFrac: widget.loopAFrac,
                          loopBFrac: widget.loopBFrac,
                        ),
                      );
                    },
                  ),
                ),
              ),
              if (showTimePill)
                Positioned(
                  left: (pointerFrac * width - 24).clamp(
                    0.0,
                    math.max(0.0, width - 48),
                  ),
                  top: -24,
                  child: IgnorePointer(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xe8141418),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: .16),
                        ),
                      ),
                      child: Text(
                        clock(pointerFrac * widget.durationSeconds),
                        style: const TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          color: Colors.white,
                          fontFeatures: [ui.FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
    },
  );
}

class _VisualizerPainter extends CustomPainter {
  _VisualizerPainter({
    required this.phase,
    required this.playing,
    required this.progress,
    required this.volume,
    required this.mode,
    required this.accent,
    required this.secondaryAccent,
    required this.muted,
    required this.seed,
    required this.peaks,
    required this.peakHold,
    required this.showPeaks,
    this.liveBands,
    this.hoverFraction,
    this.loopAFrac,
    this.loopBFrac,
  });

  final double phase;
  final bool playing;
  final double progress;
  final double volume;
  final String mode;
  final Color accent;
  final Color secondaryAccent;
  final Color muted;
  final int seed;
  final Float32List? liveBands;
  final Float32List peaks;
  final Float32List peakHold;
  final bool showPeaks;
  final double? hoverFraction;
  final double? loopAFrac;
  final double? loopBFrac;

  double _sampleLive(double norm) {
    final bands = liveBands!;
    final pos = norm.clamp(0.0, 1.0) * (bands.length - 1);
    final lo = pos.floor();
    final hi = (lo + 1).clamp(0, bands.length - 1);
    final frac = pos - lo;
    return bands[lo] + (bands[hi] - bands[lo]) * frac;
  }

  /// Deterministic musical silhouette when paused so the scrubber still looks
  /// like a real waveform instead of flat identical blocks.
  double _waveformSilhouette(int i, int count) {
    final n = count <= 1 ? 0.0 : i / (count - 1);
    final s = (seed % 31) * 0.43;
    final env = 0.35 + 0.65 * math.sin(n * math.pi);
    final v =
        0.34 +
        0.26 * math.sin(i * 0.58 + s).abs() +
        0.22 * math.cos(i * 1.29 + s * 1.7).abs() +
        0.14 * math.sin(i * 2.41 - s).abs();
    return (v * env).clamp(0.16, 0.88);
  }

  double _band(int i, int count) {
    final n = count <= 1 ? 0.0 : i / (count - 1);
    if (liveBands != null && playing) {
      return (0.08 + _sampleLive(n) * 0.92).clamp(0.08, 1.0);
    }
    if (!playing) {
      return _waveformSilhouette(i, count);
    }
    final seedShift = (seed % 17) * 0.37;
    final volScale = 0.30 + 0.70 * volume;
    final kick = math.pow(0.5 + 0.5 * math.sin(phase * 1.15), 3).toDouble();
    final low = math.exp(-n * 2.8) * (0.42 + 0.58 * kick);
    final mid =
        (0.35 + 0.35 * math.sin(phase * 1.85 + i * 0.45 + seedShift)) *
        math.exp(-math.pow((n - 0.38) * 3.0, 2));
    final hi =
        (0.22 +
            0.28 *
                math.sin(phase * 3.4 + i * 1.05 + seedShift) *
                math.cos(phase * 1.4 - i * 0.52)) *
        n;
    return ((low + mid + hi * 0.65) * volScale).clamp(0.08, 1.0);
  }

  double _updatePeak(int idx, double level) {
    if (idx >= peaks.length) return level;
    if (level >= peaks[idx]) {
      peaks[idx] = level;
      peakHold[idx] = 3.0; // ~150ms hold at 20 FPS
    } else if (peakHold[idx] > 0) {
      peakHold[idx] -= 1.0;
    } else {
      peaks[idx] = math.max(level, peaks[idx] - 0.042);
    }
    return peaks[idx];
  }

  void _paintLoopOverlay(Canvas canvas, double w, double h) {
    final a = loopAFrac;
    final b = loopBFrac;
    if (a == null) return;
    final ax = (a.clamp(0.0, 1.0)) * w;
    final pinPaint = Paint()
      ..color = secondaryAccent
      ..strokeWidth = 2.0
      ..strokeCap = StrokeCap.round;
    if (b != null && b > a) {
      final bx = (b.clamp(0.0, 1.0)) * w;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTRB(ax, 0, bx, h),
          const Radius.circular(3),
        ),
        Paint()..color = accent.withValues(alpha: 0.16),
      );
      canvas.drawLine(Offset(bx, 1), Offset(bx, h - 1), pinPaint);
    }
    canvas.drawLine(Offset(ax, 1), Offset(ax, h - 1), pinPaint);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    if (w <= 4 || h <= 4) return;
    final progX = w * progress;

    if (mode != 'radial') {
      _paintLoopOverlay(canvas, w, h);
    }

    if (mode == 'off') {
      final trackY = h / 2;
      canvas.drawLine(
        Offset(0, trackY),
        Offset(w, trackY),
        Paint()
          ..color = muted.withValues(alpha: 0.28)
          ..strokeWidth = 3
          ..strokeCap = StrokeCap.round,
      );
      canvas.drawLine(
        Offset(0, trackY),
        Offset(progX, trackY),
        Paint()
          ..color = accent
          ..strokeWidth = 3
          ..strokeCap = StrokeCap.round,
      );
      canvas.drawCircle(
        Offset(progX, trackY),
        hoverFraction != null ? 5.2 : 4.2,
        Paint()..color = accent,
      );
      return;
    }

    if (mode == 'radial') {
      final center = Offset(w / 2, h / 2);
      final maxR = math.min(w, h) * 0.48;
      final baseR = maxR * 0.46;
      const count = 40;
      var bassSum = 0.0;
      for (var i = 0; i < 4; i++) {
        bassSum += _band(i, count);
      }
      final bass = (bassSum / 4.0).clamp(0.0, 1.0);
      final ringR = baseR * (0.94 + bass * 0.12);

      // Soft inner reactive core ring
      canvas.drawCircle(
        center,
        ringR,
        Paint()
          ..color = accent.withValues(alpha: 0.14 + bass * 0.18)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.0,
      );
      // Progress arc around inner ring
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: ringR),
        -math.pi / 2,
        progress * math.pi * 2,
        false,
        Paint()
          ..color = secondaryAccent.withValues(alpha: 0.92)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.6
          ..strokeCap = StrokeCap.round,
      );

      final barPaint = Paint()
        ..strokeWidth = math.max(2.4, (maxR * 0.048))
        ..strokeCap = StrokeCap.round;
      final capPaint = Paint()..color = secondaryAccent;

      for (var i = 0; i < count; i++) {
        final angle = -math.pi / 2 + (i / count) * math.pi * 2;
        final lvl = _band(i, count);
        final peak = showPeaks ? _updatePeak(i, lvl) : lvl;
        final len = lvl * (maxR - ringR - 4);
        final cosA = math.cos(angle);
        final sinA = math.sin(angle);
        final p0 = Offset(center.dx + cosA * (ringR + 4), center.dy + sinA * (ringR + 4));
        final p1 = Offset(
          center.dx + cosA * (ringR + 4 + len),
          center.dy + sinA * (ringR + 4 + len),
        );
        final isPlayed = (i / count) <= progress;
        barPaint.color = isPlayed
            ? Color.lerp(accent, secondaryAccent, lvl)!
            : muted.withValues(alpha: 0.34 + lvl * 0.36);
        canvas.drawLine(p0, p1, barPaint);
        if (showPeaks && playing) {
          final peakR = ringR + 6 + peak * (maxR - ringR - 4);
          canvas.drawCircle(
            Offset(center.dx + cosA * peakR, center.dy + sinA * peakR),
            1.8,
            capPaint,
          );
        }
      }
      return;
    }

    if (mode == 'wave') {
      final mid = h / 2;
      final amp = (h * 0.42) * (playing ? (0.30 + 0.70 * volume) : 0.14);
      final playedPath = Path();
      final unplayedPath = Path();
      const step = 3.0;
      var sp = false, su = false;
      final seedShift = (seed % 17) * 0.41;

      for (double x = 0; x <= w; x += step) {
        final p = x / w;
        final env = math.sin(p * math.pi);
        final liveBoost = liveBands != null && playing
            ? (0.28 + _sampleLive(p) * 1.15)
            : 1.0;
        final y =
            mid +
            (math.sin(p * 16 - phase * 2.1 + seedShift) * 0.65 +
                    math.cos(p * 8 + phase * 1.3 - seedShift) * 0.35) *
                amp *
                env *
                liveBoost;
        if (x <= progX) {
          if (!sp) {
            playedPath.moveTo(x, y);
            sp = true;
          } else {
            playedPath.lineTo(x, y);
          }
        } else {
          if (!su) {
            unplayedPath.moveTo(x, y);
            su = true;
          } else {
            unplayedPath.lineTo(x, y);
          }
        }
      }
      canvas.drawPath(
        unplayedPath,
        Paint()
          ..color = muted.withValues(alpha: 0.34)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.8
          ..strokeCap = StrokeCap.round,
      );
      canvas.drawPath(
        playedPath,
        Paint()
          ..shader = ui.Gradient.linear(
            Offset(0, mid),
            Offset(math.max(1, progX), mid),
            [accent, secondaryAccent],
          )
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.4
          ..strokeCap = StrokeCap.round,
      );
      return;
    }

    final count = (w / 5.5).floor().clamp(16, 48);
    const gap = 2.0;
    final barW = (w - gap * (count - 1)) / count;
    final playedPaint = Paint()
      ..shader = ui.Gradient.linear(
        Offset(0, h),
        const Offset(0, 0),
        [accent.withValues(alpha: 0.86), secondaryAccent],
      );
    final restPaint = Paint()..color = muted.withValues(alpha: 0.30);
    final hoverRestPaint = Paint()..color = accent.withValues(alpha: 0.58);
    final capPlayedPaint = Paint()..color = secondaryAccent;
    final capRestPaint = Paint()..color = muted.withValues(alpha: 0.62);

    if (mode == 'mirror') {
      final mid = h / 2;
      for (var i = 0; i < count; i++) {
        final x = i * (barW + gap);
        final normX = (x + barW * 0.5) / w;
        var mag = 1.0;
        if (hoverFraction != null) {
          final dist = (normX - hoverFraction!).abs();
          if (dist < 0.11) {
            mag = 1.0 + 0.35 * math.exp(-(dist * dist) / 0.0028);
          }
        }
        final lvl = _band(i, count);
        final halfH = (lvl * mag * (mid - 2.5)).clamp(1.6, mid - 1.5);
        final isPlayed = x <= progX;
        final isHovered = hoverFraction != null && normX <= hoverFraction! && !isPlayed;
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTRB(x, mid - halfH, x + barW, mid + halfH),
            const Radius.circular(1.6),
          ),
          isPlayed
              ? playedPaint
              : isHovered
              ? hoverRestPaint
              : restPaint,
        );
        if (showPeaks && playing) {
          final peak = _updatePeak(i, lvl);
          final pOff = (peak * (mid - 2.5)).clamp(2.5, mid - 1.0);
          final cp = isPlayed ? capPlayedPaint : capRestPaint;
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(x, mid - pOff - 2.0, barW, 2.0),
              const Radius.circular(1),
            ),
            cp,
          );
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(x, mid + pOff, barW, 2.0),
              const Radius.circular(1),
            ),
            cp,
          );
        }
      }
      return;
    }

    // Default 'bars' mode with dock hover magnification & gravity peak caps
    for (var i = 0; i < count; i++) {
      final x = i * (barW + gap);
      final normX = (x + barW * 0.5) / w;
      var mag = 1.0;
      if (hoverFraction != null) {
        final dist = (normX - hoverFraction!).abs();
        if (dist < 0.11) {
          mag = 1.0 + 0.42 * math.exp(-(dist * dist) / 0.0028);
        }
      }
      final lvl = _band(i, count);
      final bh = (lvl * mag * (h - 4)).clamp(2.6, h - 2.0);
      final isPlayed = x <= progX;
      final isHovered = hoverFraction != null && normX <= hoverFraction! && !isPlayed;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x, h - bh, barW, bh),
          const Radius.circular(1.8),
        ),
        isPlayed
            ? playedPaint
            : isHovered
            ? hoverRestPaint
            : restPaint,
      );
      if (showPeaks && playing) {
        final peak = _updatePeak(i, lvl);
        final peakY = (h - peak * (h - 4) - 3.0).clamp(0.0, h - 2.5);
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(x, peakY, barW, 2.2),
            const Radius.circular(1.1),
          ),
          isPlayed ? capPlayedPaint : capRestPaint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _VisualizerPainter old) =>
      old.phase != phase ||
      old.playing != playing ||
      old.progress != progress ||
      old.volume != volume ||
      old.mode != mode ||
      old.accent != accent ||
      old.secondaryAccent != secondaryAccent ||
      old.hoverFraction != hoverFraction ||
      old.loopAFrac != loopAFrac ||
      old.loopBFrac != loopBFrac;
}

/// Subtle 2px bass-reactive ambient hairline across the top of the bottom playback bar.
/// Reuses the shared 20 FPS clock and cached FFT bands (0 extra FFI work, 0 FPS when paused).
class BassEdgeGlow extends StatefulWidget {
  const BassEdgeGlow({
    super.key,
    required this.playing,
    required this.color,
    required this.readSpectrum,
  });

  final bool playing;
  final Color color;
  final bool Function(Float32List out)? readSpectrum;

  @override
  State<BassEdgeGlow> createState() => _BassEdgeGlowState();
}

class _BassEdgeGlowState extends State<BassEdgeGlow> {
  final Float32List _bands = Float32List(32);
  double _smooth = 0.0;
  bool _attached = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(covariant BassEdgeGlow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.playing != widget.playing) _sync();
  }

  void _sync() {
    final disabled =
        mounted &&
        (MediaQuery.maybeDisableAnimationsOf(context) == true ||
            !TickerMode.valuesOf(context).enabled);
    final shouldRun = widget.playing && !disabled;
    if (shouldRun && !_attached) {
      _attached = true;
      _vizClock.attach();
    } else if (!shouldRun && _attached) {
      _attached = false;
      _vizClock.detach();
    }
  }

  @override
  void dispose() {
    if (_attached) {
      _attached = false;
      _vizClock.detach();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: SizedBox(
      height: 2,
      width: double.infinity,
      child: ValueListenableBuilder<int>(
        valueListenable: _vizClock,
        builder: (context, _, _) {
          var bass = 0.0;
          if (_attached &&
              widget.playing &&
              widget.readSpectrum != null &&
              widget.readSpectrum!(_bands)) {
            bass = (_bands[0] + _bands[1] + _bands[2] + _bands[3]) * 0.25;
          }
          _smooth = _smooth * 0.65 + bass * 0.35;
          return CustomPaint(
            painter: _BassEdgePainter(
              energy: widget.playing ? _smooth : 0.0,
              color: widget.color,
            ),
          );
        },
      ),
    ),
  );
}

class _BassEdgePainter extends CustomPainter {
  _BassEdgePainter({required this.energy, required this.color});
  final double energy;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (energy <= 0.02 || size.width <= 1) return;
    final alpha = (0.14 + energy * 0.62).clamp(0.0, 0.78);
    final spread = (0.28 + energy * 0.44).clamp(0.2, 0.75);
    final paint = Paint()
      ..shader = ui.Gradient.linear(
        Offset.zero,
        Offset(size.width, 0),
        [
          Colors.transparent,
          color.withValues(alpha: alpha),
          Colors.transparent,
        ],
        [0.5 - spread * 0.5, 0.5, 0.5 + spread * 0.5],
      );
    canvas.drawRect(Offset.zero & size, paint);
  }

  @override
  bool shouldRepaint(covariant _BassEdgePainter old) =>
      (old.energy - energy).abs() > 0.015 || old.color != color;
}

/// Beat-reactive cover art for Immersive Stage with optional realistic Vinyl Spin mode.
class BeatReactiveArtwork extends StatefulWidget {
  const BeatReactiveArtwork({
    super.key,
    required this.cover,
    required this.size,
    required this.playing,
    required this.vinylMode,
    required this.glowColor,
    required this.light,
    this.readSpectrum,
  });

  final String cover;
  final double size;
  final bool playing;
  final bool vinylMode;
  final Color glowColor;
  final bool light;
  final bool Function(Float32List out)? readSpectrum;

  @override
  State<BeatReactiveArtwork> createState() => _BeatReactiveArtworkState();
}

class _BeatReactiveArtworkState extends State<BeatReactiveArtwork> {
  final Float32List _bands = Float32List(32);
  double _smoothBass = 0.0;
  double _vinylAngle = 0.0;
  double _vinylVelocity = 0.0;
  bool _attached = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(covariant BeatReactiveArtwork oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.playing != widget.playing ||
        oldWidget.vinylMode != widget.vinylMode) {
      _sync();
    }
  }

  void _sync() {
    final disabled =
        mounted &&
        (MediaQuery.maybeDisableAnimationsOf(context) == true ||
            !TickerMode.valuesOf(context).enabled);
    final shouldRun = widget.playing && !disabled;
    if (shouldRun && !_attached) {
      _attached = true;
      _vizClock.attach();
    } else if (!shouldRun && _attached) {
      _attached = false;
      _vizClock.detach();
    }
  }

  @override
  void dispose() {
    if (_attached) {
      _attached = false;
      _vizClock.detach();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: ValueListenableBuilder<int>(
        valueListenable: _vizClock,
        builder: (context, _, _) {
          var bass = 0.0;
          if (_attached &&
              widget.playing &&
              widget.readSpectrum != null &&
              widget.readSpectrum!(_bands)) {
            bass = (_bands[0] + _bands[1] + _bands[2]) / 3.0;
          }
          _smoothBass = _smoothBass * 0.68 + bass * 0.32;
          if (widget.vinylMode) {
            final targetVel = (_attached && widget.playing) ? 0.036 : 0.0;
            _vinylVelocity += (targetVel - _vinylVelocity) * 0.15;
            _vinylAngle = (_vinylAngle + _vinylVelocity) % (math.pi * 2);
          }

          final scale = 1.0 + (widget.playing ? _smoothBass * 0.026 : 0.0);
          final glowAlpha =
              (widget.light ? 0.18 : 0.38) +
              (widget.playing ? _smoothBass * 0.28 : 0.0);

          final artChild = widget.vinylMode
              ? Transform.rotate(
                  angle: _vinylAngle,
                  child: Container(
                    width: widget.size,
                    height: widget.size,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: const RadialGradient(
                        colors: [
                          Color(0xff232329),
                          Color(0xff101014),
                          Color(0xff1d1d23),
                          Color(0xff0d0d11),
                        ],
                        stops: [0.0, 0.45, 0.72, 1.0],
                      ),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: .14),
                        width: 1.5,
                      ),
                    ),
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        // Subtle concentric vinyl grooves
                        for (final factor in const [0.88, 0.78, 0.68])
                          Container(
                            width: widget.size * factor,
                            height: widget.size * factor,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: Colors.white.withValues(alpha: .045),
                                width: 1,
                              ),
                            ),
                          ),
                        // Center album art label
                        ClipOval(
                          child: Artwork(
                            widget.cover,
                            size: widget.size * 0.56,
                            radius: widget.size,
                          ),
                        ),
                        // Spindle hole
                        Container(
                          width: 14,
                          height: 14,
                          decoration: BoxDecoration(
                            color: widget.light
                                ? const Color(0xfff4f4f7)
                                : const Color(0xff121216),
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: Colors.white.withValues(alpha: .35),
                              width: 1.5,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              : Artwork(widget.cover, size: widget.size, radius: 14);

          return Transform.scale(
            scale: scale,
            child: Container(
              decoration: BoxDecoration(
                shape: widget.vinylMode ? BoxShape.circle : BoxShape.rectangle,
                borderRadius: widget.vinylMode ? null : BorderRadius.circular(14),
                boxShadow: [
                  BoxShadow(
                    color: widget.glowColor.withValues(
                      alpha: glowAlpha.clamp(0.0, 0.75),
                    ),
                    blurRadius: 34 + _smoothBass * 18,
                    spreadRadius: _smoothBass * 4,
                    offset: const Offset(0, 14),
                  ),
                ],
              ),
              child: artChild,
            ),
          );
        },
      ),
    );
  }
}

/// Tiny 4-bar animated equalizer matching the reference top-right mini-card.
class MiniEqBars extends StatefulWidget {
  const MiniEqBars({
    super.key,
    required this.playing,
    required this.color,
    this.width = 16,
    this.height = 13,
    this.readSpectrum,
  });

  final bool playing;
  final Color color;
  final double width;
  final double height;
  final bool Function(Float32List out)? readSpectrum;

  @override
  State<MiniEqBars> createState() => _MiniEqBarsState();
}

class _MiniEqBarsState extends State<MiniEqBars> {
  final Float32List _liveBands = Float32List(32);
  bool _attached = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(covariant MiniEqBars oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.playing != widget.playing) _sync();
  }

  void _sync() {
    final disabled =
        mounted &&
        (MediaQuery.maybeDisableAnimationsOf(context) == true ||
            !TickerMode.valuesOf(context).enabled);
    final shouldRun = widget.playing && !disabled;
    if (shouldRun && !_attached) {
      _attached = true;
      _vizClock.attach();
    } else if (!shouldRun && _attached) {
      _attached = false;
      _vizClock.detach();
    }
  }

  @override
  void dispose() {
    if (_attached) {
      _attached = false;
      _vizClock.detach();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: SizedBox(
      width: widget.width,
      height: widget.height,
      child: ValueListenableBuilder<int>(
        valueListenable: _vizClock,
        builder: (context, tick, _) {
          final hasLive =
              _attached &&
              widget.playing &&
              widget.readSpectrum != null &&
              widget.readSpectrum!(_liveBands);
          return CustomPaint(
            isComplex: false,
            willChange: _attached,
            painter: _MiniEqPainter(
              phase: (tick % 28) * (math.pi * 2 / 28),
              playing: widget.playing,
              color: widget.color,
              liveBands: hasLive ? _liveBands : null,
            ),
          );
        },
      ),
    ),
  );
}

class _MiniEqPainter extends CustomPainter {
  _MiniEqPainter({
    required this.phase,
    required this.playing,
    required this.color,
    this.liveBands,
  });
  final double phase;
  final bool playing;
  final Color color;
  final Float32List? liveBands;

  @override
  void paint(Canvas canvas, Size size) {
    const count = 4;
    const gap = 2.0;
    final barW = (size.width - gap * (count - 1)) / count;
    final paint = Paint()..color = color;
    for (var i = 0; i < count; i++) {
      final double frac;
      if (liveBands != null && playing) {
        final start = i * 7;
        var sum = 0.0;
        for (var j = 0; j < 7; j++) {
          sum += liveBands![(start + j).clamp(0, 31)];
        }
        frac = (0.18 + (sum / 7.0) * 1.15).clamp(0.18, 1.0);
      } else {
        frac = playing
            ? (0.28 + 0.72 * (0.5 + 0.5 * math.sin(phase * 2 + i * 1.45)))
            : 0.25 + (i.isEven ? 0.15 : 0.0);
      }
      final bh = (frac * size.height).clamp(2.2, size.height);
      final x = i * (barW + gap);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x, size.height - bh, barW, bh),
          const Radius.circular(1.2),
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _MiniEqPainter old) =>
      old.phase != phase ||
      old.playing != playing ||
      old.color != color ||
      old.liveBands != liveBands;
}
