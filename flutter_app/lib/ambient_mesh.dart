import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'visualizer.dart';

/// GPU-accelerated liquid ambient mesh backdrop using a single GLSL fragment pass.
/// Falls back cleanly to a smooth RadialGradient if shaders aren't ready (e.g. tests).
/// Shares the single 20 FPS visualizer clock and freezes at 0 FPS when paused/reduced.
class AmbientMeshBackdrop extends StatefulWidget {
  const AmbientMeshBackdrop({
    super.key,
    required this.seedKey,
    required this.light,
    required this.playing,
    this.readSpectrum,
    this.borderRadius = BorderRadius.zero,
    this.child,
  });

  final String seedKey;
  final bool light;
  final bool playing;
  final bool Function(Float32List out)? readSpectrum;
  final BorderRadius borderRadius;
  final Widget? child;

  @override
  State<AmbientMeshBackdrop> createState() => _AmbientMeshBackdropState();
}

class _AmbientMeshBackdropState extends State<AmbientMeshBackdrop> {
  static ui.FragmentProgram? _cachedProgram;
  static bool _loading = false;
  static final List<VoidCallback> _waiters = [];

  final Float32List _bands = Float32List(32);
  double _smoothBass = 0.0;
  double _phaseTime = 0.0;
  bool _attached = false;

  @override
  void initState() {
    super.initState();
    _ensureProgram();
  }

  void _ensureProgram() {
    if (_cachedProgram != null) return;
    _waiters.add(_onProgramReady);
    if (_loading) return;
    _loading = true;
    ui.FragmentProgram.fromAsset('shaders/ambient_mesh.frag')
        .then((program) {
          _cachedProgram = program;
          _loading = false;
          final callbacks = List<VoidCallback>.from(_waiters);
          _waiters.clear();
          for (final cb in callbacks) {
            cb();
          }
        })
        .catchError((_) {
          _loading = false;
          _waiters.clear();
        });
  }

  void _onProgramReady() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncClock();
  }

  @override
  void didUpdateWidget(covariant AmbientMeshBackdrop oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.playing != widget.playing) {
      _syncClock();
    }
  }

  void _syncClock() {
    final disabled =
        mounted &&
        (MediaQuery.maybeDisableAnimationsOf(context) == true ||
            !TickerMode.valuesOf(context).enabled);
    final shouldRun = widget.playing && !disabled;
    if (shouldRun && !_attached) {
      _attached = true;
      vizClockAttach();
    } else if (!shouldRun && _attached) {
      _attached = false;
      vizClockDetach();
    }
  }

  @override
  void dispose() {
    _waiters.remove(_onProgramReady);
    if (_attached) {
      _attached = false;
      vizClockDetach();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = ambientPaletteFor(widget.seedKey);
    final baseColor = widget.light
        ? const Color(0xfff7f8fc)
        : const Color(0xff101016);
    final program = _cachedProgram;

    Widget backdrop;
    if (program == null) {
      backdrop = DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: widget.borderRadius,
          gradient: RadialGradient(
            center: const Alignment(-0.25, -0.15),
            radius: 1.35,
            colors: widget.light
                ? [
                    Color.lerp(palette.$1, Colors.white, .78)!,
                    Color.lerp(palette.$2, Colors.white, .90)!,
                    Colors.white,
                  ]
                : [
                    Color.lerp(palette.$1, baseColor, .30)!,
                    Color.lerp(palette.$2, baseColor, .72)!,
                    baseColor,
                  ],
            stops: const [0.0, 0.55, 1.0],
          ),
        ),
      );
    } else {
      backdrop = ClipRRect(
        borderRadius: widget.borderRadius,
        child: RepaintBoundary(
          child: ValueListenableBuilder<int>(
            valueListenable: vizClockListenable,
            builder: (context, _, _) {
              var bass = 0.0;
              if (_attached &&
                  widget.playing &&
                  widget.readSpectrum != null &&
                  widget.readSpectrum!(_bands)) {
                bass = (_bands[0] + _bands[1] + _bands[2] + _bands[3]) * 0.25;
              }
              _smoothBass = _smoothBass * 0.72 + bass * 0.28;
              if (_attached) {
                _phaseTime += 0.05;
              }
              return CustomPaint(
                isComplex: true,
                willChange: _attached,
                painter: _AmbientMeshPainter(
                  program: program,
                  time: _phaseTime,
                  bass: _smoothBass,
                  base: baseColor,
                  colorA: palette.$1,
                  colorB: palette.$2,
                  colorC: palette.$3,
                  light: widget.light,
                ),
              );
            },
          ),
        ),
      );
    }

    if (widget.child == null) return backdrop;
    return Stack(
      fit: StackFit.passthrough,
      children: [
        Positioned.fill(child: backdrop),
        widget.child!,
      ],
    );
  }
}

class _AmbientMeshPainter extends CustomPainter {
  _AmbientMeshPainter({
    required this.program,
    required this.time,
    required this.bass,
    required this.base,
    required this.colorA,
    required this.colorB,
    required this.colorC,
    required this.light,
  });

  final ui.FragmentProgram program;
  final double time;
  final double bass;
  final Color base;
  final Color colorA;
  final Color colorB;
  final Color colorC;
  final bool light;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 1 || size.height <= 1) return;
    final shader = program.fragmentShader();
    shader.setFloat(0, size.width);
    shader.setFloat(1, size.height);
    shader.setFloat(2, time);
    shader.setFloat(3, bass);
    // uBase
    shader.setFloat(4, base.r);
    shader.setFloat(5, base.g);
    shader.setFloat(6, base.b);
    // uColorA
    shader.setFloat(7, colorA.r);
    shader.setFloat(8, colorA.g);
    shader.setFloat(9, colorA.b);
    // uColorB
    shader.setFloat(10, colorB.r);
    shader.setFloat(11, colorB.g);
    shader.setFloat(12, colorB.b);
    // uColorC
    shader.setFloat(13, colorC.r);
    shader.setFloat(14, colorC.g);
    shader.setFloat(15, colorC.b);
    // uLight
    shader.setFloat(16, light ? 1.0 : 0.0);

    canvas.drawRect(Offset.zero & size, Paint()..shader = shader);
    shader.dispose();
  }

  @override
  bool shouldRepaint(covariant _AmbientMeshPainter old) =>
      old.time != time ||
      old.bass != bass ||
      old.colorA != colorA ||
      old.colorB != colorB ||
      old.light != light;
}
