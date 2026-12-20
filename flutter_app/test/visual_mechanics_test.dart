import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:soundflow/design.dart';
import 'package:soundflow/lyrics.dart';
import 'package:soundflow/text_polish.dart';
import 'package:soundflow/visualizer.dart';

void main() {
  test('cleanDisplayTitle removes noisy upload suffixes without breaking titles', () {
    expect(
      cleanDisplayTitle('French Montana - Unforgettable (Official Video) [HQ]'),
      'French Montana - Unforgettable',
    );
    expect(
      cleanDisplayTitle('Miyagi - Touch The Sky (Official Audio)'),
      'Miyagi - Touch The Sky',
    );
    expect(
      cleanDisplayTitle('Artist - Track | Official Visualizer'),
      'Artist - Track',
    );
    expect(
      cleanDisplayTitle('Track (Official Video)', enabled: false),
      'Track (Official Video)',
    );
    expect(cleanDisplayArtist('HammAli & Navai - Topic'), 'HammAli & Navai');
  });

  test('parseLrc parses timestamps and multi-timestamp lines in chronological order', () {
    const sample = '''
[00:12.50]First line
[00:05.00][01:02.25]Chorus line
[00:18.0]Second line
''';
    final lines = parseLrc(sample);
    expect(lines.length, 4);
    expect(lines[0].seconds, closeTo(5.0, 0.01));
    expect(lines[0].text, 'Chorus line');
    expect(lines[1].seconds, closeTo(12.5, 0.01));
    expect(lines[2].seconds, closeTo(18.0, 0.01));
    expect(lines[3].seconds, closeTo(62.25, 0.01));
  });

  testWidgets('SoundFlowVisualizer renders all modes including radial and A-B loop', (
    tester,
  ) async {
    for (final mode in const ['bars', 'wave', 'mirror', 'radial', 'off']) {
      await tester.pumpWidget(
        MaterialApp(
          theme: soundflowTheme(true, false, scheme: 'dark'),
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 360,
                child: SoundFlowVisualizer(
                  playing: false,
                  progress: 0.4,
                  volume: 0.8,
                  mode: mode,
                  accent: Colors.white,
                  muted: Colors.grey,
                  height: mode == 'radial' ? 180 : 32,
                  durationSeconds: 210,
                  loopAFrac: 0.2,
                  loopBFrac: 0.65,
                  onSeekFraction: (_) {},
                ),
              ),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
    }
  });
}
