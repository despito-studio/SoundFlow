import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:soundflow/anicry_motion.dart';
import 'package:soundflow/core.dart';
import 'package:soundflow/main.dart';

class _TestCore extends Core {
  _TestCore() : super([]) {
    ready = true;
    settings = {
      'theme': 'dark',
      'shuffle': false,
      'repeat': 'off',
      'desktop_icon': 'default',
    };
    const track = {
      'id': 'yt_1',
      'source': 'youtube',
      'title': 'Night Drive',
      'artist': 'Kori',
      'thumbnail': '',
      'duration': 180,
      'duration_formatted': '3:00',
    };
    state = {
      'revision': 1,
      'view': 'home',
      'search_query': '',
      'search_source': 'all',
      'search_loading': false,
      'search_error': '',
      'search': <Json>[],
      'queue': [track],
      'queue_index': 0,
      'library': {
        'history': [track],
        'liked_tracks': [track],
        'search_history': <String>[],
        'profile': {'name': 'Listener'},
        'playlists': <String, dynamic>{},
      },
    };
    route = 'home';
    playback.value = {
      'track': track,
      'playing': true,
      'duration': 180,
      'position': 42,
      'volume': .8,
    };
  }

  final List<Json> commands = [];

  @override
  void command(Json value) {
    commands.add(value);
    if (value['type'] == 'navigate') {
      route = value['view']?.toString() ?? route;
      state = {...state, 'view': route};
      notifyListeners();
    } else if (value['type'] == 'player' && value['action'] == 'toggle') {
      final playing = playback.value['playing'] != true;
      playback.value = {...playback.value, 'playing': playing};
      notifyListeners();
    }
  }

  @override
  void call(String method, [List<dynamic> args = const []]) {}
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await Anicry.load();
  });

  testWidgets(
    'Spacebar toggles playback outside inputs, and types spaces in Search without stopping playing song',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      final core = _TestCore();
      await tester.pumpWidget(SoundFlow(core));
      await tester.pump(const Duration(milliseconds: 250));

      expect(core.playing, isTrue);

      // 1. On Home (not in any text input), pressing Space toggles playback (pauses).
      final handledOutside = await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(handledOutside, isTrue);
      expect(core.playing, isFalse);

      // Press Space again on Home -> resumes playback!
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(core.playing, isTrue);

      // 2. Navigate to Search while the song is playing.
      core.nav('search');
      await tester.pump(const Duration(milliseconds: 250));

      final searchField = find.byType(TextField);
      expect(searchField, findsOneWidget);
      await tester.tap(searchField);
      await tester.pump();

      final togglesBefore = core.commands
          .where((c) => c['type'] == 'player' && c['action'] == 'toggle')
          .length;

      // Press Space while focused in Search TextField while music is playing:
      // Key event MUST NOT be swallowed (`handled == false`) and MUST NOT stop the song!
      final handledInSearch = await tester.sendKeyDownEvent(
        LogicalKeyboardKey.space,
      );
      await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
      await tester.pump();

      final togglesAfter = core.commands
          .where((c) => c['type'] == 'player' && c['action'] == 'toggle')
          .length;
      expect(handledInSearch, isFalse);
      expect(togglesAfter, equals(togglesBefore));
      expect(core.playing, isTrue);

      // Entering text with spaces works cleanly while song continues playing.
      await tester.enterText(searchField, 'один в каное');
      await tester.pump();
      expect(
        tester.widget<TextField>(searchField).controller?.text,
        'один в каное',
      );
      expect(core.playing, isTrue);

      // 3. Pressing Escape unfocuses Search so Space toggles playback again.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(core.playing, isFalse);
    },
  );
}
