import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'core.dart';
import 'design.dart';
import 'visualizer.dart';

class _PaletteAction {
  const _PaletteAction({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.keywords,
    required this.run,
    this.badge,
  });

  final String title;
  final String subtitle;
  final IconData icon;
  final String keywords;
  final VoidCallback run;
  final String? badge;
}

/// Raycast-style Command Palette (Ctrl+K) for zero-latency local track search,
/// quick URL playback, DSP presets, themes, visualizer modes, sleep timer & A-B loop.
class CommandPaletteOverlay extends StatefulWidget {
  const CommandPaletteOverlay({
    super.key,
    required this.core,
    required this.onSearchOnline,
    required this.onClose,
  });

  final Core core;
  final ValueChanged<String> onSearchOnline;
  final VoidCallback onClose;

  @override
  State<CommandPaletteOverlay> createState() => _CommandPaletteOverlayState();
}

class _CommandPaletteOverlayState extends State<CommandPaletteOverlay> {
  final TextEditingController _input = TextEditingController();
  final FocusNode _focus = FocusNode();
  int _selected = 0;

  Core get c => widget.core;

  @override
  void initState() {
    super.initState();
    _input.addListener(() {
      if (mounted) setState(() => _selected = 0);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    _input.dispose();
    _focus.dispose();
    super.dispose();
  }

  bool _looksLikeUrl(String q) {
    final s = q.trim().toLowerCase();
    return s.startsWith('http://') ||
        s.startsWith('https://') ||
        s.startsWith('spotify:');
  }

  List<_PaletteAction> _buildActions() {
    final raw = _input.text.trim();
    final isCmd = raw.startsWith('>') || raw.startsWith('/');
    final q = (isCmd ? raw.substring(1) : raw).trim().toLowerCase();

    final commands = <_PaletteAction>[
      _PaletteAction(
        title: 'Sound Mode: Pure Studio',
        subtitle: 'Flat neutral audio (0 extra DSP)',
        icon: Icons.graphic_eq_rounded,
        keywords: 'dsp pure flat eq studio reset',
        badge: c.dspMode == 'pure' ? 'ACTIVE' : null,
        run: () => c.applyDspPreset('pure'),
      ),
      _PaletteAction(
        title: 'Sound Mode: Bass Boost',
        subtitle: '+5.5 dB deep low-shelf + soft limiter',
        icon: Icons.speaker_rounded,
        keywords: 'dsp bass boost sub low eq',
        badge: c.dspMode == 'bass' ? 'ACTIVE' : null,
        run: () => c.applyDspPreset('bass'),
      ),
      _PaletteAction(
        title: 'Sound Mode: Slowed + Reverb',
        subtitle: '0.85x speed + warm stereo hall reverb',
        icon: Icons.nightlight_round,
        keywords: 'dsp slowed reverb chill 0.85',
        badge: c.dspMode == 'slowed' ? 'ACTIVE' : null,
        run: () => c.applyDspPreset('slowed'),
      ),
      _PaletteAction(
        title: 'Sound Mode: Nightcore',
        subtitle: '1.22x speed + crisp treble lift',
        icon: Icons.bolt_rounded,
        keywords: 'dsp nightcore fast speed up 1.22',
        badge: c.dspMode == 'nightcore' ? 'ACTIVE' : null,
        run: () => c.applyDspPreset('nightcore'),
      ),
      _PaletteAction(
        title: 'Sound Mode: Spatial 8D',
        subtitle: 'Wide stereo M/S stage + subtle room',
        icon: Icons.surround_sound_rounded,
        keywords: 'dsp spatial 8d wide stereo surround',
        badge: c.dspMode == 'spatial' ? 'ACTIVE' : null,
        run: () => c.applyDspPreset('spatial'),
      ),
      _PaletteAction(
        title: 'Open Sound FX & Equalizer',
        subtitle: 'Fine-tune speed, bass, treble, reverb, A-B loop',
        icon: Icons.tune_rounded,
        keywords: 'fx dsp eq sliders equalizer audio',
        run: () => redesignPrefs.setSoundFx(true),
      ),
      _PaletteAction(
        title: 'Synced Lyrics',
        subtitle: 'Open Immersive Stage on Live Lyrics tab',
        icon: Icons.lyrics_outlined,
        keywords: 'lyrics text karaoke stage immersive',
        run: () => redesignPrefs.setImmersiveTab(1),
      ),
      _PaletteAction(
        title: 'Toggle Vinyl Spin Mode',
        subtitle: 'Switch between square cover and spinning vinyl',
        icon: Icons.album_rounded,
        keywords: 'vinyl spin disc cover immersive',
        badge: redesignPrefs.vinylMode ? 'ON' : null,
        run: () {
          redesignPrefs.toggleVinylMode();
          redesignPrefs.setImmersive(true);
        },
      ),
      for (final m in const [
        ('bars', 'Bars'),
        ('wave', 'Wave'),
        ('mirror', 'Mirror'),
        ('radial', 'Radial Halo'),
        ('off', 'Minimal Line'),
      ])
        _PaletteAction(
          title: 'Visualizer: ${m.$2}',
          subtitle: 'Switch live 32-band FFT spectrum style',
          icon: Icons.equalizer_rounded,
          keywords: 'vis viz visualizer spectrum ${m.$1} ${m.$2.toLowerCase()}',
          badge: redesignPrefs.vizMode == m.$1 ? 'ACTIVE' : null,
          run: () => redesignPrefs.setVizMode(m.$1),
        ),
      for (final t in const [
        ('dark', 'Dark'),
        ('light', 'Full White Light'),
        ('rose', 'Velvet Rose'),
        ('violet', 'Violet'),
        ('ocean', 'Ocean'),
      ])
        _PaletteAction(
          title: 'Theme: ${t.$2}',
          subtitle: 'Switch interface palette instantly',
          icon: Icons.palette_outlined,
          keywords: 'theme color ${t.$1} ${t.$2.toLowerCase()}',
          badge: c.scheme == t.$1 ? 'ACTIVE' : null,
          run: () => c.setting('theme', t.$1),
        ),
      _PaletteAction(
        title: 'A-B Loop: Mark Point A',
        subtitle: 'Start loop at current playback time',
        icon: Icons.repeat_on_rounded,
        keywords: 'loop a mark start ab',
        run: c.markLoopA,
      ),
      _PaletteAction(
        title: 'A-B Loop: Mark Point B',
        subtitle: 'End loop at current playback time',
        icon: Icons.repeat_on_rounded,
        keywords: 'loop b mark end ab',
        run: c.markLoopB,
      ),
      if (c.loopA != null || c.loopB != null)
        _PaletteAction(
          title: 'A-B Loop: Clear Loop',
          subtitle: 'Resume normal track playback',
          icon: Icons.close_rounded,
          keywords: 'loop clear off reset ab',
          run: c.clearLoop,
        ),
      for (final mins in const [15, 30, 45, 60])
        _PaletteAction(
          title: 'Sleep Timer: $mins minutes',
          subtitle: 'Fade out and pause after $mins min',
          icon: Icons.bedtime_outlined,
          keywords: 'sleep timer $mins min',
          run: () => c.setSleepMinutes(mins),
        ),
      _PaletteAction(
        title: 'Sleep Timer: End of track',
        subtitle: 'Pause automatically when current song ends',
        icon: Icons.bedtime_rounded,
        keywords: 'sleep timer end track',
        run: c.setSleepEndOfTrack,
      ),
      if (c.sleepActive)
        _PaletteAction(
          title: 'Sleep Timer: Turn Off',
          subtitle: 'Cancel active sleep timer',
          icon: Icons.bedtime_off_outlined,
          keywords: 'sleep timer off cancel',
          run: c.cancelSleepTimer,
        ),
      _PaletteAction(
        title: 'Open Listening Stats',
        subtitle: 'View top tracks, plays, and history',
        icon: Icons.bar_chart_rounded,
        keywords: 'stats wrapped insights analytics history',
        run: () => c.nav('stats'),
      ),
      _PaletteAction(
        title: 'Open Settings',
        subtitle: 'Appearance, playback DSP, hotkeys, updates',
        icon: Icons.settings_outlined,
        keywords: 'settings preferences config',
        run: () => c.nav('settings'),
      ),
    ];

    final out = <_PaletteAction>[];

    if (raw.isNotEmpty && !isCmd) {
      if (_looksLikeUrl(raw)) {
        out.add(
          _PaletteAction(
            title: 'Open & Play URL',
            subtitle: raw,
            icon: Icons.play_circle_fill_rounded,
            keywords: raw,
            badge: 'ENTER',
            run: () => widget.onSearchOnline(raw),
          ),
        );
      } else {
        out.add(
          _PaletteAction(
            title: 'Search YouTube & SoundCloud for "$raw"',
            subtitle: 'Press Enter for online search',
            icon: Icons.search_rounded,
            keywords: raw,
            badge: 'ENTER',
            run: () => widget.onSearchOnline(raw),
          ),
        );
      }

      // Instant local track matches (0 ms, no network)
      final tracks = c.allTracks
          .where((t) {
            final hay = '${trackTitle(t)} ${trackArtist(t)}'.toLowerCase();
            return hay.contains(q);
          })
          .take(5)
          .toList();
      for (final t in tracks) {
        out.add(
          _PaletteAction(
            title: c.displayTitle(t),
            subtitle: '${trackArtist(t)} · ${sourceName(t)}',
            icon: Icons.music_note_rounded,
            keywords: '',
            badge: 'PLAY',
            run: () => c.play(t, tracks),
          ),
        );
      }

      // Instant playlist matches
      for (final pl in c.playlists) {
        final name = pl['name']?.toString() ?? '';
        if (name.toLowerCase().contains(q)) {
          out.add(
            _PaletteAction(
              title: name,
              subtitle: 'Playlist · ${objects(pl['tracks']).length} tracks',
              icon: Icons.playlist_play_rounded,
              keywords: '',
              badge: 'OPEN',
              run: () => c.selectPlaylist(pl),
            ),
          );
        }
      }
    }

    // Matching quick commands
    final matchingCmds = q.isEmpty
        ? commands.take(8)
        : commands.where(
            (a) =>
                a.title.toLowerCase().contains(q) ||
                a.subtitle.toLowerCase().contains(q) ||
                a.keywords.contains(q),
          );
    out.addAll(matchingCmds.take(12));
    return out;
  }

  void _execute(_PaletteAction action) {
    widget.onClose();
    action.run();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.paints;
    final items = _buildActions();
    final safeIdx = items.isEmpty ? 0 : _selected.clamp(0, items.length - 1);

    return Positioned.fill(
      child: GestureDetector(
        onTap: widget.onClose,
        child: Container(
          color: Colors.black.withValues(alpha: p.isLight ? 0.28 : 0.56),
          alignment: Alignment.topCenter,
          padding: const EdgeInsets.only(top: 76, left: 20, right: 20),
          child: GestureDetector(
            onTap: () {},
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 600, maxHeight: 480),
              child: Material(
                color: p.elevated,
                borderRadius: BorderRadius.circular(18),
                elevation: 24,
                clipBehavior: Clip.antiAlias,
                child: Container(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(
                      color: p.ink.withValues(alpha: p.isLight ? .12 : .14),
                    ),
                  ),
                  child: CallbackShortcuts(
                    bindings: {
                      const SingleActivator(LogicalKeyboardKey.escape):
                          widget.onClose,
                      const SingleActivator(LogicalKeyboardKey.arrowDown): () {
                        if (items.isNotEmpty) {
                          setState(
                            () => _selected = (safeIdx + 1) % items.length,
                          );
                        }
                      },
                      const SingleActivator(LogicalKeyboardKey.arrowUp): () {
                        if (items.isNotEmpty) {
                          setState(
                            () => _selected =
                                (safeIdx - 1 + items.length) % items.length,
                          );
                        }
                      },
                    },
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 12, 12, 10),
                          child: Row(
                            children: [
                              Icon(
                                Icons.search_rounded,
                                size: 20,
                                color: p.accent,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: TextField(
                                  controller: _input,
                                  focusNode: _focus,
                                  style: TextStyle(fontSize: 15, color: p.ink),
                                  decoration: InputDecoration(
                                    hintText:
                                        'Search tracks, paste URL, or type > command…',
                                    hintStyle: TextStyle(
                                      fontSize: 14,
                                      color: p.muted,
                                    ),
                                    filled: false,
                                    border: InputBorder.none,
                                    enabledBorder: InputBorder.none,
                                    focusedBorder: InputBorder.none,
                                    contentPadding: EdgeInsets.zero,
                                  ),
                                  onSubmitted: (_) {
                                    if (items.isNotEmpty) {
                                      _execute(items[safeIdx]);
                                    }
                                  },
                                ),
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: p.ink.withValues(alpha: .08),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  'ESC',
                                  style: TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.w700,
                                    color: p.muted,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        Divider(height: 1, color: p.hairline),
                        Flexible(
                          child: items.isEmpty
                              ? Padding(
                                  padding: const EdgeInsets.all(24),
                                  child: Text(
                                    'No matching commands',
                                    style: TextStyle(
                                      fontSize: 13,
                                      color: p.muted,
                                    ),
                                  ),
                                )
                              : ListView.builder(
                                  shrinkWrap: true,
                                  padding: const EdgeInsets.all(8),
                                  itemCount: items.length,
                                  itemBuilder: (context, i) {
                                    final item = items[i];
                                    final active = i == safeIdx;
                                    return Material(
                                      color: active
                                          ? p.ink.withValues(
                                              alpha: p.isLight ? .08 : .11,
                                            )
                                          : Colors.transparent,
                                      borderRadius: BorderRadius.circular(10),
                                      child: InkWell(
                                        onTap: () => _execute(item),
                                        onHover: (h) {
                                          if (h && _selected != i) {
                                            setState(() => _selected = i);
                                          }
                                        },
                                        borderRadius: BorderRadius.circular(10),
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 10,
                                            vertical: 9,
                                          ),
                                          child: Row(
                                            children: [
                                              Container(
                                                width: 30,
                                                height: 30,
                                                decoration: BoxDecoration(
                                                  color: active
                                                      ? p.accent.withValues(
                                                          alpha: .18,
                                                        )
                                                      : p.ink.withValues(
                                                          alpha: .06,
                                                        ),
                                                  borderRadius:
                                                      BorderRadius.circular(8),
                                                ),
                                                child: Icon(
                                                  item.icon,
                                                  size: 16,
                                                  color: active
                                                      ? p.accent
                                                      : p.muted,
                                                ),
                                              ),
                                              const SizedBox(width: 11),
                                              Expanded(
                                                child: Column(
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment.start,
                                                  children: [
                                                    Text(
                                                      item.title,
                                                      maxLines: 1,
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                      style: TextStyle(
                                                        fontSize: 13,
                                                        fontWeight:
                                                            FontWeight.w600,
                                                        color: p.ink,
                                                      ),
                                                    ),
                                                    Text(
                                                      item.subtitle,
                                                      maxLines: 1,
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                      style: TextStyle(
                                                        fontSize: 11,
                                                        color: p.muted,
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                              if (item.badge != null) ...[
                                                const SizedBox(width: 8),
                                                Container(
                                                  padding:
                                                      const EdgeInsets.symmetric(
                                                        horizontal: 7,
                                                        vertical: 2.5,
                                                      ),
                                                  decoration: BoxDecoration(
                                                    color: p.accent.withValues(
                                                      alpha: .16,
                                                    ),
                                                    borderRadius:
                                                        BorderRadius.circular(6),
                                                  ),
                                                  child: Text(
                                                    item.badge!,
                                                    style: TextStyle(
                                                      fontSize: 9.5,
                                                      fontWeight:
                                                          FontWeight.w700,
                                                      color: p.accent,
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ],
                                          ),
                                        ),
                                      ),
                                    );
                                  },
                                ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
