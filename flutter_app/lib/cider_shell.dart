import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'ambient_mesh.dart';
import 'core.dart';
import 'design.dart';
import 'lyrics.dart';
import 'media_slider.dart';
import 'text_polish.dart';
import 'visualizer.dart';

String _remainingClock(double position, double duration) {
  if (duration <= 0) return '-0:00';
  final rem = (duration - position).clamp(0.0, duration);
  return '-${clock(rem)}';
}

String _queueSummary(List<Json> upcoming, double currentRemaining) {
  double total = currentRemaining;
  for (final t in upcoming) {
    final d = (t['duration'] as num?)?.toDouble() ?? 0;
    if (d > 0) total += d;
  }
  final mins = (total / 60).round();
  final end = DateTime.now().add(Duration(seconds: total.round()));
  final hh = end.hour.toString().padLeft(2, '0');
  final mm = end.minute.toString().padLeft(2, '0');
  if (mins <= 0) return '${upcoming.length} tracks · $hh:$mm';
  return '$mins min · $hh:$mm';
}

/// 1. Far-left 46px vertical icon rail matching the reference screenshot.
class CiderIconRail extends StatelessWidget {
  const CiderIconRail({
    super.key,
    required this.core,
    required this.onOpenConnections,
  });

  final Core core;
  final VoidCallback onOpenConnections;

  @override
  Widget build(BuildContext context) {
    final p = context.paints;
    Widget item(
      IconData icon,
      String tip, {
      required bool active,
      required VoidCallback onTap,
    }) => Tooltip(
      message: tip,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Material(
          color: active ? p.ink.withValues(alpha: .10) : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(8),
            child: SizedBox(
              width: 34,
              height: 34,
              child: Icon(
                icon,
                size: 18,
                color: active ? p.ink : p.muted.withValues(alpha: .82),
              ),
            ),
          ),
        ),
      ),
    );

    return Container(
      width: 48,
      decoration: BoxDecoration(
        color: p.rail,
        border: Border(right: BorderSide(color: p.hairline)),
      ),
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Column(
        children: [
          item(
            Icons.search_rounded,
            'Search (Ctrl+K)',
            active: core.route == 'search',
            onTap: () => core.nav('search'),
          ),
          const SizedBox(height: 6),
          item(
            Icons.home_rounded,
            'Home',
            active: core.route == 'home',
            onTap: () => core.nav('home'),
          ),
          item(
            Icons.grid_view_rounded,
            'Library',
            active: core.route == 'library',
            onTap: () => core.nav('library'),
          ),
          item(
            Icons.sensors_rounded,
            'Connections',
            active: core.route == 'connections',
            onTap: onOpenConnections,
          ),
          item(
            Icons.library_music_rounded,
            'Playlists',
            active: core.route == 'playlist',
            onTap: () => core.nav('library'),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Divider(height: 1, color: p.ink.withValues(alpha: .08)),
          ),
          item(
            Icons.schedule_rounded,
            'History',
            active: core.route == 'history',
            onTap: () => core.nav('history'),
          ),
          item(
            Icons.music_note_rounded,
            'Favorites',
            active: core.route == 'liked',
            onTap: () => core.nav('liked'),
          ),
          item(
            Icons.download_rounded,
            'Downloads',
            active: core.route == 'downloads',
            onTap: () => core.nav('downloads'),
          ),
          item(
            Icons.people_outline_rounded,
            'Profile',
            active: core.route == 'profile',
            onTap: () => core.nav('profile'),
          ),
          const Spacer(),
          item(
            Icons.settings_outlined,
            'Settings',
            active: core.route == 'settings',
            onTap: () => core.nav('settings'),
          ),
        ],
      ),
    );
  }
}

/// 2. Adjacent 228px Library panel (Pinned / Recents / Playlists with cover thumbnails).
class CiderLibraryPanel extends StatelessWidget {
  const CiderLibraryPanel({
    super.key,
    required this.core,
    required this.onCreatePlaylist,
  });

  final Core core;
  final VoidCallback onCreatePlaylist;

  @override
  Widget build(BuildContext context) {
    final p = context.paints;
    final pinnedPlaylists = core.playlists.take(2).toList();
    final recents = core.homeTracks.take(4).toList();
    final allPlaylists = core.playlists;

    Widget sectionHeader(
      String title,
      bool expanded,
      VoidCallback onToggle,
    ) => InkWell(
      onTap: onToggle,
      borderRadius: BorderRadius.circular(6),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 10, 6, 5),
        child: Row(
          children: [
            Expanded(
              child: Text(
                title,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: p.muted.withValues(alpha: .82),
                ),
              ),
            ),
            Icon(
              expanded
                  ? Icons.keyboard_arrow_down_rounded
                  : Icons.keyboard_arrow_right_rounded,
              size: 16,
              color: p.muted.withValues(alpha: .72),
            ),
          ],
        ),
      ),
    );

    Widget mediaRow({
      required Widget leading,
      required String title,
      required String subtitle,
      bool selected = false,
      Color? titleColor,
      Widget? trailing,
      required VoidCallback onTap,
    }) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 1.5),
      child: Material(
        color: selected ? p.ink.withValues(alpha: .08) : Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(8),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Row(
              children: [
                leading,
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: titleColor ?? p.ink,
                        ),
                      ),
                      const SizedBox(height: 1.5),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 10.5,
                          color: p.muted.withValues(alpha: .85),
                        ),
                      ),
                    ],
                  ),
                ),
                if (trailing != null) ...[
                  const SizedBox(width: 6),
                  trailing,
                ],
              ],
            ),
          ),
        ),
      ),
    );

    return Container(
      width: 234,
      decoration: BoxDecoration(
        color: p.panel,
        border: Border(right: BorderSide(color: p.hairline)),
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 10, 6),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Library',
                    style: TextStyle(
                      fontFamily: SoundFlowType.heading,
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: p.ink,
                    ),
                  ),
                ),
                Tooltip(
                  message: 'New Playlist',
                  child: InkWell(
                    onTap: onCreatePlaylist,
                    borderRadius: BorderRadius.circular(7),
                    child: SizedBox(
                      width: 26,
                      height: 26,
                      child: Icon(Icons.add_rounded, size: 18, color: p.muted),
                    ),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(6, 0, 6, 14),
              children: [
                sectionHeader(
                  'Pinned',
                  redesignPrefs.pinnedExpanded,
                  redesignPrefs.togglePinned,
                ),
                if (redesignPrefs.pinnedExpanded) ...[
                  mediaRow(
                    leading: Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: p.isLight
                              ? const [Color(0xffeeeff4), Color(0xffe1e3ec)]
                              : const [Color(0xff2c2c34), Color(0xff1c1c22)],
                        ),
                        borderRadius: BorderRadius.circular(7),
                        border: Border.all(color: p.hairline),
                      ),
                      child: Icon(
                        Icons.star_rounded,
                        size: 18,
                        color: p.ink,
                      ),
                    ),
                    title: 'Favorite Songs',
                    subtitle: 'Playlist · ${core.liked.length} tracks',
                    selected: core.route == 'liked',
                    onTap: () => core.nav('liked'),
                  ),
                  for (final pl in pinnedPlaylists)
                    Builder(
                      builder: (context) {
                        final ts = objects(pl['tracks']);
                        return mediaRow(
                          leading: Artwork(
                            ts.isEmpty ? '' : trackCover(ts.first),
                            size: 34,
                            radius: 7,
                          ),
                          title: pl['name']?.toString() ?? 'Playlist',
                          subtitle: 'Playlist · ${ts.length} tracks',
                          selected: core.selectedPlaylist == pl['id'],
                          onTap: () => core.selectPlaylist(pl),
                        );
                      },
                    ),
                ],
                sectionHeader(
                  'Recents',
                  redesignPrefs.recentsExpanded,
                  redesignPrefs.toggleRecents,
                ),
                if (redesignPrefs.recentsExpanded) ...[
                  mediaRow(
                    leading: Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [Color(0xff9c35d6), Color(0xff2d59c9)],
                        ),
                        borderRadius: BorderRadius.circular(7),
                      ),
                      child: const Icon(
                        Icons.auto_awesome_rounded,
                        size: 16,
                        color: Colors.white,
                      ),
                    ),
                    title: 'Discovery Station',
                    subtitle: 'Station · YouTube & SoundCloud',
                    selected: core.route == 'home',
                    titleColor: core.route == 'home'
                        ? const Color(0xfff15c7a)
                        : p.ink,
                    trailing: Icon(
                      Icons.more_horiz_rounded,
                      size: 15,
                      color: core.route == 'home'
                          ? const Color(0xfff15c7a)
                          : p.muted,
                    ),
                    onTap: () => core.nav('home'),
                  ),
                  for (final t in recents)
                    mediaRow(
                      leading: Artwork(trackCover(t), size: 34, radius: 7),
                      title: core.displayTitle(t, context),
                      subtitle:
                          '${core.displayArtist(t, context)} · ${sourceName(t, context)}',
                      selected: trackKey(core.current) == trackKey(t),
                      onTap: () => core.play(t, recents),
                    ),
                ],
                sectionHeader(
                  'Playlists',
                  redesignPrefs.playlistsExpanded,
                  redesignPrefs.togglePlaylists,
                ),
                if (redesignPrefs.playlistsExpanded) ...[
                  if (allPlaylists.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      child: Text(
                        'Click + to create your first playlist',
                        style: TextStyle(fontSize: 11, color: p.muted),
                      ),
                    )
                  else
                    for (final pl in allPlaylists)
                      Builder(
                        builder: (context) {
                          final ts = objects(pl['tracks']);
                          return mediaRow(
                            leading: Container(
                              width: 34,
                              height: 34,
                              decoration: BoxDecoration(
                                color: p.ink.withValues(alpha: .07),
                                borderRadius: BorderRadius.circular(7),
                              ),
                              child: ts.isNotEmpty
                                  ? Artwork(
                                      trackCover(ts.first),
                                      size: 34,
                                      radius: 7,
                                    )
                                  : Icon(
                                      Icons.folder_outlined,
                                      size: 17,
                                      color: p.muted,
                                    ),
                            ),
                            title: pl['name']?.toString() ?? 'Playlist',
                            subtitle: '${ts.length} tracks',
                            selected: core.selectedPlaylist == pl['id'],
                            trailing: Icon(
                              Icons.chevron_right_rounded,
                              size: 16,
                              color: p.muted.withValues(alpha: .6),
                            ),
                            onTap: () => core.selectPlaylist(pl),
                          );
                        },
                      ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 3. Floating Top Toolbar matching the reference circular capsules (< > [|] ... right pills).
class CiderTopBar extends StatelessWidget {
  const CiderTopBar({
    super.key,
    required this.core,
    required this.onCreatePlaylist,
    required this.onOpenConnections,
  });

  final Core core;
  final VoidCallback onCreatePlaylist;
  final VoidCallback onOpenConnections;

  @override
  Widget build(BuildContext context) {
    final p = context.paints;
    final pillBg = p.ink.withValues(alpha: p.isLight ? .06 : .08);
    final pillActiveBg = p.ink.withValues(alpha: p.isLight ? .13 : .18);
    Widget circleBtn(
      IconData icon,
      String tip, {
      bool active = false,
      VoidCallback? onTap,
    }) => Tooltip(
      message: tip,
      child: Material(
        color: active ? pillActiveBg : pillBg,
        shape: const CircleBorder(),
        child: InkWell(
          onTap: onTap,
          customBorder: const CircleBorder(),
          child: SizedBox(
            width: 30,
            height: 30,
            child: Icon(
              icon,
              size: 16,
              color: onTap == null
                  ? p.muted.withValues(alpha: .35)
                  : active
                  ? p.ink
                  : p.ink.withValues(alpha: .82),
            ),
          ),
        ),
      ),
    );

    return SizedBox(
      height: 52,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18),
        child: Row(
          children: [
            circleBtn(
              Icons.more_horiz_rounded,
              'Settings',
              active: core.route == 'settings',
              onTap: () => core.nav('settings'),
            ),
            const SizedBox(width: 8),
            Container(
              height: 30,
              decoration: BoxDecoration(
                color: pillBg,
                borderRadius: BorderRadius.circular(15),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  InkWell(
                    onTap: core.canBack ? core.back : null,
                    borderRadius: const BorderRadius.horizontal(
                      left: Radius.circular(15),
                    ),
                    child: SizedBox(
                      width: 28,
                      height: 30,
                      child: Icon(
                        Icons.chevron_left_rounded,
                        size: 18,
                        color: core.canBack
                            ? p.ink
                            : p.muted.withValues(alpha: .35),
                      ),
                    ),
                  ),
                  Container(
                    width: 1,
                    height: 14,
                    color: p.hairline,
                  ),
                  InkWell(
                    onTap: () => core.nav('home'),
                    borderRadius: const BorderRadius.horizontal(
                      right: Radius.circular(15),
                    ),
                    child: SizedBox(
                      width: 28,
                      height: 30,
                      child: Icon(
                        Icons.chevron_right_rounded,
                        size: 18,
                        color: p.muted.withValues(alpha: .72),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            circleBtn(
              Icons.view_sidebar_outlined,
              redesignPrefs.showLibrarySidebar
                  ? 'Hide Library sidebar'
                  : 'Show Library sidebar',
              active: redesignPrefs.showLibrarySidebar,
              onTap: redesignPrefs.toggleLibrarySidebar,
            ),
            const Spacer(),
            if (MediaQuery.sizeOf(context).width > 980 &&
                core.route != 'search') ...[
              Material(
                color: pillBg,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(15),
                  side: BorderSide(
                    color: p.isLight ? p.hairline : Colors.transparent,
                  ),
                ),
                child: InkWell(
                  onTap: () => redesignPrefs.setCommandPalette(true),
                  borderRadius: BorderRadius.circular(15),
                  child: SizedBox(
                    height: 30,
                    width: 206,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 11),
                      child: Row(
                        children: [
                          Icon(Icons.search_rounded, size: 15, color: p.muted),
                          const SizedBox(width: 7),
                          Expanded(
                            child: Text(
                              'Search or paste URL',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 11.5, color: p.muted),
                            ),
                          ),
                          Text(
                            'Ctrl+K',
                            style: TextStyle(
                              fontSize: 9.5,
                              color: p.muted.withValues(alpha: .7),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
            ],
            circleBtn(
              Icons.add_rounded,
              'New Playlist',
              onTap: onCreatePlaylist,
            ),
            const SizedBox(width: 6),
            circleBtn(
              Icons.picture_in_picture_alt_rounded,
              'Toggle Floating Mini-Player Card',
              active: redesignPrefs.miniPlayerOpen,
              onTap: redesignPrefs.toggleMiniPlayer,
            ),
            const SizedBox(width: 6),
            circleBtn(
              Icons.format_quote_rounded,
              'Synced Lyrics & Immersive Stage (F)',
              active: redesignPrefs.immersiveOpen,
              onTap: () {
                if (redesignPrefs.immersiveOpen) {
                  redesignPrefs.setImmersive(false);
                } else {
                  redesignPrefs.setImmersiveTab(1);
                }
              },
            ),
            const SizedBox(width: 6),
            circleBtn(
              Icons.queue_music_rounded,
              redesignPrefs.showQueuePanel
                  ? 'Hide Up Next Queue'
                  : 'Show Up Next Queue',
              active: redesignPrefs.showQueuePanel,
              onTap: redesignPrefs.toggleQueuePanel,
            ),
            const SizedBox(width: 6),
            circleBtn(
              Icons.graphic_eq_rounded,
              'Visualizer: ${redesignPrefs.vizMode.toUpperCase()}',
              active: redesignPrefs.vizMode != 'off',
              onTap: redesignPrefs.cycleVizMode,
            ),
            const SizedBox(width: 6),
            circleBtn(
              Icons.sensors_rounded,
              'Connections & Discord',
              onTap: onOpenConnections,
            ),
            const SizedBox(width: 6),
            circleBtn(
              Icons.person_outline_rounded,
              'Profile',
              active: core.route == 'profile',
              onTap: () => core.nav('profile'),
            ),
          ],
        ),
      ),
    );
  }
}

/// 4. Iconic Center Hero Banner (big square cover, huge uppercase display title,
/// artist avatar, metadata micro-pills, solid white Play pill + smoked Shuffle pill).
class CiderHeroHeader extends StatelessWidget {
  const CiderHeroHeader({
    super.key,
    required this.core,
    required this.cover,
    required this.title,
    required this.subtitle,
    required this.pills,
    required this.onPlay,
    required this.onShuffle,
    this.onAdd,
    this.onMore,
    this.ambientKey = '',
  });

  final Core core;
  final String cover;
  final String title;
  final String subtitle;
  final List<String> pills;
  final VoidCallback? onPlay;
  final VoidCallback? onShuffle;
  final VoidCallback? onAdd;
  final VoidCallback? onMore;
  final String ambientKey;

  @override
  Widget build(BuildContext context) {
    final p = context.paints;
    final light = p.isLight;
    final fg = light ? p.ink : Colors.white;
    final fgSub = light
        ? p.ink.withValues(alpha: .76)
        : const Color(0xe6ffffff);
    final fgPill = light
        ? p.ink.withValues(alpha: .82)
        : const Color(0xd9ffffff);
    final secondaryFill = light
        ? p.ink.withValues(alpha: .08)
        : Colors.white.withValues(alpha: .13);
    final palette = ambientPaletteFor(ambientKey.isEmpty ? title : ambientKey);
    final tone = palette.$1;
    final cleanTitle = cleanDisplayTitle(
      title,
      enabled: core.cleanTitlesEnabled,
    );
    return LayoutBuilder(
      builder: (context, box) {
        final compact = box.maxWidth < 640;
        final artSize = compact ? 156.0 : 212.0;
        return Container(
          padding: const EdgeInsets.fromLTRB(22, 18, 22, 24),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            gradient: RadialGradient(
              center: const Alignment(-0.32, -0.35),
              radius: 1.32,
              colors: light
                  ? [
                      Color.lerp(tone, Colors.white, .74)!,
                      Color.lerp(palette.$2, Colors.white, .88)!,
                      p.surface,
                    ]
                  : [
                      tone.withValues(alpha: .50),
                      palette.$2.withValues(alpha: .24),
                      p.stage.withValues(alpha: .48),
                    ],
              stops: const [0.0, 0.50, 1.0],
            ),
            border: Border.all(color: p.hairline),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(14),
                  boxShadow: [
                    BoxShadow(
                      color: (light ? Colors.black : tone).withValues(
                        alpha: light ? .14 : .44,
                      ),
                      blurRadius: light ? 22 : 30,
                      offset: const Offset(0, 12),
                    ),
                  ],
                  border: Border.all(
                    color: light
                        ? p.hairline
                        : Colors.white.withValues(alpha: .12),
                  ),
                ),
                child: Artwork(cover, size: artSize, radius: 13),
              ),
              SizedBox(width: compact ? 18 : 26),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    Text(
                      cleanTitle.toUpperCase(),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: SoundFlowType.heading,
                        fontSize: compact ? 26 : 38,
                        height: 1.05,
                        letterSpacing: -1.1,
                        fontWeight: FontWeight.w700,
                        color: fg,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Container(
                          width: 20,
                          height: 20,
                          decoration: BoxDecoration(
                            color: tone.withValues(alpha: .82),
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: light
                                  ? Colors.black.withValues(alpha: .10)
                                  : Colors.white.withValues(alpha: .28),
                            ),
                          ),
                          child: const Icon(
                            Icons.music_note_rounded,
                            size: 11,
                            color: Colors.white,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w500,
                              color: fgSub,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final pill in pills)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 3.5,
                            ),
                            decoration: BoxDecoration(
                              color: light
                                  ? Colors.white.withValues(alpha: .72)
                                  : Colors.black.withValues(alpha: .28),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: light
                                    ? p.hairline
                                    : Colors.white.withValues(alpha: .10),
                              ),
                            ),
                            child: Text(
                              pill,
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w600,
                                color: fgPill,
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 18),
                    Row(
                      children: [
                        Material(
                          color: light ? p.ink : Colors.white,
                          borderRadius: BorderRadius.circular(18),
                          child: InkWell(
                            onTap: onPlay,
                            borderRadius: BorderRadius.circular(18),
                            child: SizedBox(
                              height: 36,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 20,
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.play_arrow_rounded,
                                      size: 20,
                                      color: light
                                          ? Colors.white
                                          : const Color(0xff111113),
                                    ),
                                    const SizedBox(width: 5),
                                    Text(
                                      'Play',
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w700,
                                        color: light
                                            ? Colors.white
                                            : const Color(0xff111113),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Material(
                          color: secondaryFill,
                          borderRadius: BorderRadius.circular(18),
                          child: InkWell(
                            onTap: onShuffle,
                            borderRadius: BorderRadius.circular(18),
                            child: SizedBox(
                              height: 36,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 18,
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.shuffle_rounded,
                                      size: 16,
                                      color: fg,
                                    ),
                                    const SizedBox(width: 6),
                                    Text(
                                      'Shuffle',
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w600,
                                        color: fg,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                        const Spacer(),
                        if (onAdd != null)
                          Material(
                            color: secondaryFill,
                            borderRadius: BorderRadius.circular(18),
                            child: InkWell(
                              onTap: onAdd,
                              borderRadius: BorderRadius.circular(18),
                              child: SizedBox(
                                height: 34,
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.add_rounded,
                                        size: 16,
                                        color: fg,
                                      ),
                                      const SizedBox(width: 4),
                                      Text(
                                        'Add',
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w600,
                                          color: fg,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        if (onMore != null) ...[
                          const SizedBox(width: 8),
                          Material(
                            color: secondaryFill,
                            shape: const CircleBorder(),
                            child: InkWell(
                              onTap: onMore,
                              customBorder: const CircleBorder(),
                              child: SizedBox(
                                width: 34,
                                height: 34,
                                child: Icon(
                                  Icons.more_horiz_rounded,
                                  size: 18,
                                  color: fg,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// 5. Right 276px Persistent "Up Next" Queue Panel + Compact Playing Card at Top!
class CiderQueuePanel extends StatelessWidget {
  const CiderQueuePanel({super.key, required this.core});

  final Core core;

  @override
  Widget build(BuildContext context) {
    final p = context.paints;
    return ValueListenableBuilder<Json>(
      valueListenable: core.playback,
      builder: (context, pb, _) {
        final track = object(pb['track']);
        final hasTrack = track.isNotEmpty;
        final playing = pb['playing'] == true;
        final pos = (pb['position'] as num?)?.toDouble() ?? 0;
        final dur = (pb['duration'] as num?)?.toDouble() ?? 0;
        final frac = dur > 0 ? (pos / dur).clamp(0.0, 1.0) : 0.0;
        final queue = core.queue;
        final curIdx = queue.isEmpty
            ? 0
            : core.queueIndex.clamp(0, queue.length - 1);
        final upcoming = <(int, Json)>[
          for (var i = curIdx + 1; i < queue.length; i++) (i, queue[i]),
        ];

        return Container(
          width: 278,
          decoration: BoxDecoration(
            color: p.panel,
            border: Border(left: BorderSide(color: p.hairline)),
          ),
          child: Column(
            children: [
              // Compact Now Playing Card at top of right column (mirrors screenshot top-right!)
              if (hasTrack)
                GestureDetector(
                  onTap: redesignPrefs.toggleImmersive,
                  child: Container(
                    margin: const EdgeInsets.fromLTRB(10, 10, 10, 8),
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: p.elevated,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: p.hairline),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Artwork(trackCover(track), size: 46, radius: 8),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  MarqueeText(
                                    core.displayTitle(track, context).toUpperCase(),
                                    animate: playing,
                                    hoverOnly: true,
                                    style: TextStyle(
                                      fontFamily: SoundFlowType.heading,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                      color: p.ink,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    core.displayArtist(track, context),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: p.muted,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 6),
                            MiniEqBars(
                              playing: playing,
                              color: p.ink.withValues(alpha: .9),
                              readSpectrum: core.readSpectrum,
                            ),
                          ],
                        ),
                        const SizedBox(height: 9),
                        GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTapDown: dur > 0
                              ? (d) {
                                  final w = 236.0;
                                  final f = (d.localPosition.dx / w).clamp(
                                    0.0,
                                    1.0,
                                  );
                                  core.command({
                                    'type': 'seek',
                                    'value': f * dur,
                                  });
                                }
                              : null,
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(2),
                            child: LinearProgressIndicator(
                              value: frac,
                              minHeight: 3,
                              backgroundColor: p.ink.withValues(alpha: .12),
                              valueColor: AlwaysStoppedAnimation<Color>(p.ink),
                            ),
                          ),
                        ),
                        const SizedBox(height: 5),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              clock(pos),
                              style: TextStyle(
                                fontSize: 10,
                                color: p.muted,
                                fontFeatures: const [
                                  ui.FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                            Text(
                              _remainingClock(pos, dur),
                              style: TextStyle(
                                fontSize: 10,
                                color: p.muted,
                                fontFeatures: const [
                                  ui.FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),

              // Queue Header
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 6, 10, 6),
                child: Row(
                  children: [
                    Text(
                      'Up Next',
                      style: TextStyle(
                        fontFamily: SoundFlowType.heading,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: p.ink,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      '${upcoming.length}',
                      style: TextStyle(fontSize: 11, color: p.muted),
                    ),
                    const Spacer(),
                    Tooltip(
                      message: 'Shuffle',
                      child: InkWell(
                        onTap: () => core.player('shuffle'),
                        borderRadius: BorderRadius.circular(6),
                        child: Padding(
                          padding: const EdgeInsets.all(4),
                          child: Icon(
                            Icons.shuffle_rounded,
                            size: 15,
                            color: core.settings['shuffle'] == true
                                ? p.accent
                                : p.muted,
                          ),
                        ),
                      ),
                    ),
                    Tooltip(
                      message: 'Repeat',
                      child: InkWell(
                        onTap: () => core.player('repeat'),
                        borderRadius: BorderRadius.circular(6),
                        child: Padding(
                          padding: const EdgeInsets.all(4),
                          child: Icon(
                            core.settings['repeat'] == 'one'
                                ? Icons.repeat_one_rounded
                                : Icons.repeat_rounded,
                            size: 15,
                            color:
                                (core.settings['repeat'] ?? 'off') != 'off'
                                ? p.accent
                                : p.muted,
                          ),
                        ),
                      ),
                    ),
                    Tooltip(
                      message: 'Clear Queue',
                      child: InkWell(
                        onTap: upcoming.isEmpty
                            ? null
                            : () => core.action('queue_clear'),
                        borderRadius: BorderRadius.circular(6),
                        child: Padding(
                          padding: const EdgeInsets.all(4),
                          child: Icon(
                            Icons.delete_outline_rounded,
                            size: 15,
                            color: upcoming.isEmpty
                                ? p.muted.withValues(alpha: .3)
                                : p.muted,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),

              // Upcoming Queue Items
              Expanded(
                child: upcoming.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(20),
                          child: Text(
                            'Play any song or playlist to populate Up Next.',
                            textAlign: TextAlign.center,
                            style: TextStyle(fontSize: 12, color: p.muted),
                          ),
                        ),
                      )
                    : ReorderableListView.builder(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        buildDefaultDragHandles: false,
                        itemCount: upcoming.length,
                        itemExtent: 52,
                        proxyDecorator: (child, index, animation) => Material(
                          color: p.elevated,
                          elevation: 6,
                          borderRadius: BorderRadius.circular(8),
                          child: child,
                        ),
                        onReorderItem: (oldIndex, newIndex) {
                          if (oldIndex == newIndex ||
                              oldIndex < 0 ||
                              oldIndex >= upcoming.length ||
                              newIndex < 0 ||
                              newIndex >= upcoming.length) {
                            return;
                          }
                          core.action('queue_move', {
                            'from': upcoming[oldIndex].$1,
                            'to': upcoming[newIndex].$1,
                          });
                        },
                        itemBuilder: (context, idx) {
                          final (absIndex, item) = upcoming[idx];
                          return ReorderableDragStartListener(
                            key: ValueKey('q-$absIndex-${trackKey(item)}'),
                            index: idx,
                            child: Material(
                              color: Colors.transparent,
                              borderRadius: BorderRadius.circular(8),
                              child: InkWell(
                                onTap: () => core.action('queue_play', {
                                  'index': absIndex,
                                }),
                                borderRadius: BorderRadius.circular(8),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 5,
                                  ),
                                  child: Row(
                                    children: [
                                      Icon(
                                        Icons.drag_indicator_rounded,
                                        size: 13,
                                        color: p.muted.withValues(alpha: .42),
                                      ),
                                      const SizedBox(width: 4),
                                      Artwork(
                                        trackCover(item),
                                        size: 38,
                                        radius: 6,
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Column(
                                          mainAxisAlignment:
                                              MainAxisAlignment.center,
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              core.displayTitle(item, context),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 12,
                                                fontWeight: FontWeight.w600,
                                                color: p.ink,
                                              ),
                                            ),
                                            const SizedBox(height: 1.5),
                                            Text(
                                            core.displayArtist(item, context),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 10.5,
                                              color: p.muted,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    InkWell(
                                      onTap: () => core.action('queue_remove', {
                                        'index': absIndex,
                                      }),
                                      borderRadius: BorderRadius.circular(6),
                                      child: Padding(
                                        padding: const EdgeInsets.all(4),
                                        child: Icon(
                                          Icons.close_rounded,
                                          size: 13,
                                          color: p.muted.withValues(alpha: .55),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        );
                        },
                      ),
              ),

              // Bottom Queue Summary Footer (matches "33 min · 3:07 PM" in screenshot!)
              Container(
                height: 36,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                decoration: BoxDecoration(
                  border: Border(
                    top: BorderSide(color: p.ink.withValues(alpha: .06)),
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.schedule_rounded,
                      size: 13,
                      color: p.muted.withValues(alpha: .75),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        _queueSummary(
                          upcoming.map((e) => e.$2).toList(),
                          (dur - pos).clamp(0.0, dur),
                        ),
                        style: TextStyle(
                          fontSize: 11,
                          color: p.muted.withValues(alpha: .85),
                          fontFeatures: const [ui.FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                    Tooltip(
                      message: 'Dynamic Island (Ctrl+Alt+M)',
                      child: InkWell(
                        onTap: core.island,
                        borderRadius: BorderRadius.circular(6),
                        child: Padding(
                          padding: const EdgeInsets.all(4),
                          child: Icon(
                            Icons.picture_in_picture_rounded,
                            size: 15,
                            color: p.muted,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// 6. Sleek Persistent Bottom Playback Bar with Clickable Live Visualizer Scrubber.
class CiderBottomBar extends StatelessWidget {
  const CiderBottomBar({
    super.key,
    required this.core,
    required this.onAddPlaylist,
  });

  final Core core;
  final ValueChanged<Json> onAddPlaylist;

  @override
  Widget build(BuildContext context) {
    final p = context.paints;
    return ValueListenableBuilder<Json>(
      valueListenable: core.playback,
      builder: (context, pb, _) {
        final track = object(pb['track']);
        final hasTrack = track.isNotEmpty;
        final playing = pb['playing'] == true;
        final pos = (pb['position'] as num?)?.toDouble() ?? 0;
        final dur = (pb['duration'] as num?)?.toDouble() ?? 0;
        final vol = (pb['volume'] as num?)?.toDouble() ?? .8;
        final frac = dur > 0 ? (pos / dur).clamp(0.0, 1.0) : 0.0;
        final liked = hasTrack && core.isLiked(track);
        final palette = ambientPaletteFor(trackKey(track));
        final tone = palette.$1;
        final highlight = palette.$3;
        final adaptive = core.adaptiveAccentEnabled;
        final barAccent = adaptive
            ? (p.isLight
                  ? Color.lerp(p.ink, tone, .46)!
                  : Color.lerp(Colors.white, highlight, .48)!)
            : (p.isLight ? p.ink : Colors.white);
        final barSecondary = adaptive
            ? (p.isLight ? tone : highlight)
            : p.accent;
        final loopAFrac = (dur > 0 && core.loopA != null)
            ? (core.loopA! / dur).clamp(0.0, 1.0)
            : null;
        final loopBFrac = (dur > 0 && core.loopB != null)
            ? (core.loopB! / dur).clamp(0.0, 1.0)
            : null;
        final fxBadge = switch (core.dspMode) {
          'bass' => 'BASS',
          'slowed' => 'SLOW',
          'nightcore' => 'NC',
          'spatial' => '8D',
          'custom' => 'FX',
          _ => core.dspActive ? 'FX' : null,
        };
        final loopActive = core.loopA != null && core.loopB != null;

        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            BassEdgeGlow(
              playing: playing,
              color: adaptive ? highlight : p.accent,
              readSpectrum: core.readSpectrum,
            ),
            Container(
              height: 68,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              decoration: BoxDecoration(
                color: p.bar,
                border: Border(top: BorderSide(color: p.hairline)),
              ),
              child: Row(
                children: [
                  // Left Track Block (click to open Immersive Stage!)
                  SizedBox(
                    width: 240,
                    child: hasTrack
                        ? InkWell(
                            onTap: redesignPrefs.toggleImmersive,
                            borderRadius: BorderRadius.circular(10),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4,
                                vertical: 4,
                              ),
                              child: Row(
                                children: [
                                  Artwork(trackCover(track), size: 44, radius: 8),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Column(
                                      mainAxisAlignment: MainAxisAlignment.center,
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        MarqueeText(
                                          core.displayTitle(track, context),
                                          animate: playing,
                                          style: TextStyle(
                                            fontSize: 12.5,
                                            fontWeight: FontWeight.w600,
                                            color: p.ink,
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          core.displayArtist(track, context),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 11,
                                            color: p.muted,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                              IconButton(
                                tooltip: liked
                                    ? 'Remove from Favorites'
                                    : 'Add to Favorites',
                                icon: Icon(
                                  liked
                                      ? Icons.star_rounded
                                      : Icons.star_border_rounded,
                                  size: 18,
                                  color: liked ? p.ink : p.muted,
                                ),
                                onPressed: () => core.action('like', track),
                              ),
                            ],
                          ),
                        ),
                      )
                    : Row(
                        children: [
                          Container(
                            width: 42,
                            height: 42,
                            decoration: BoxDecoration(
                              color: p.ink.withValues(alpha: .06),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Icon(
                              Icons.music_note_rounded,
                              size: 18,
                              color: p.muted,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Text(
                            'Nothing playing',
                            style: TextStyle(fontSize: 12, color: p.muted),
                          ),
                        ],
                      ),
              ),

              // Center Transport + Live Clickable Visualizer Scrubber
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        IconButton(
                          tooltip: 'Shuffle',
                          visualDensity: VisualDensity.compact,
                          iconSize: 16,
                          color: core.settings['shuffle'] == true
                              ? p.ink
                              : p.muted,
                          icon: const Icon(Icons.shuffle_rounded),
                          onPressed: () => core.player('shuffle'),
                        ),
                        IconButton(
                          tooltip: 'Previous',
                          visualDensity: VisualDensity.compact,
                          iconSize: 20,
                          color: p.ink,
                          icon: const Icon(Icons.skip_previous_rounded),
                          onPressed: hasTrack
                              ? () => core.player('previous')
                              : null,
                        ),
                        const SizedBox(width: 4),
                        Material(
                          color: p.ink,
                          shape: const CircleBorder(),
                          child: InkWell(
                            onTap: hasTrack
                                ? () => core.player('toggle')
                                : null,
                            customBorder: const CircleBorder(),
                            child: SizedBox(
                              width: 32,
                              height: 32,
                              child: Icon(
                                playing
                                    ? Icons.pause_rounded
                                    : Icons.play_arrow_rounded,
                                size: 20,
                                color: p.canvas,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                        IconButton(
                          tooltip: 'Next',
                          visualDensity: VisualDensity.compact,
                          iconSize: 20,
                          color: p.ink,
                          icon: const Icon(Icons.skip_next_rounded),
                          onPressed: hasTrack
                              ? () => core.player('next')
                              : null,
                        ),
                        IconButton(
                          tooltip: 'Repeat',
                          visualDensity: VisualDensity.compact,
                          iconSize: 16,
                          color: (core.settings['repeat'] ?? 'off') != 'off'
                              ? p.ink
                              : p.muted,
                          icon: Icon(
                            core.settings['repeat'] == 'one'
                                ? Icons.repeat_one_rounded
                                : Icons.repeat_rounded,
                          ),
                          onPressed: () => core.player('repeat'),
                        ),
                      ],
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      child: Row(
                        children: [
                          Text(
                            clock(pos),
                            style: TextStyle(
                              fontSize: 10,
                              color: p.muted,
                              fontFeatures: const [
                                ui.FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: SoundFlowVisualizer(
                              playing: playing,
                              progress: frac,
                              volume: vol,
                              mode: redesignPrefs.vizMode == 'radial'
                                  ? 'bars'
                                  : redesignPrefs.vizMode,
                              accent: barAccent,
                              secondaryAccent: barSecondary,
                              muted: p.muted,
                              height: 18,
                              showPeaks: false,
                              durationSeconds: dur,
                              loopAFrac: loopAFrac,
                              loopBFrac: loopBFrac,
                              seed: trackKey(track).hashCode,
                              readSpectrum: core.readSpectrum,
                              onSeekFraction: dur > 0
                                  ? (f) => core.command({
                                      'type': 'seek',
                                      'value': f * dur,
                                    })
                                  : null,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            _remainingClock(pos, dur),
                            style: TextStyle(
                              fontSize: 10,
                              color: p.muted,
                              fontFeatures: const [
                                ui.FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),

              // Right Volume + Sound FX + Sleep Timer + Stage / Island Controls
              SizedBox(
                width: 318,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    Tooltip(
                      message: 'Sound FX & A-B Loop (D)',
                      child: Material(
                        color:
                            redesignPrefs.soundFxOpen ||
                                fxBadge != null ||
                                loopActive
                            ? (adaptive ? highlight : p.accent).withValues(
                                alpha: p.isLight ? .14 : .20,
                              )
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(10),
                        child: InkWell(
                          onTap: redesignPrefs.toggleSoundFx,
                          borderRadius: BorderRadius.circular(10),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 5,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.tune_rounded,
                                  size: 16,
                                  color:
                                      redesignPrefs.soundFxOpen ||
                                          fxBadge != null ||
                                          loopActive
                                      ? (p.isLight ? tone : highlight)
                                      : p.muted,
                                ),
                                if (fxBadge != null || loopActive) ...[
                                  const SizedBox(width: 4),
                                  Text(
                                    fxBadge ?? 'A-B',
                                    style: TextStyle(
                                      fontSize: 9.5,
                                      fontWeight: FontWeight.w700,
                                      color: p.isLight ? tone : highlight,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    PopupMenuButton<String>(
                      tooltip: core.sleepActive
                          ? 'Sleep Timer (${core.sleepLabel})'
                          : 'Sleep Timer',
                      color: p.elevated,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                        side: BorderSide(color: p.hairline),
                      ),
                      onSelected: (choice) {
                        if (choice == 'off') {
                          core.cancelSleepTimer();
                        } else if (choice == 'end') {
                          core.setSleepEndOfTrack();
                        } else {
                          final mins = int.tryParse(choice) ?? 0;
                          core.setSleepMinutes(mins);
                        }
                      },
                      itemBuilder: (_) => [
                        PopupMenuItem(
                          value: '15',
                          child: Text('15 minutes', style: TextStyle(color: p.ink)),
                        ),
                        PopupMenuItem(
                          value: '30',
                          child: Text('30 minutes', style: TextStyle(color: p.ink)),
                        ),
                        PopupMenuItem(
                          value: '45',
                          child: Text('45 minutes', style: TextStyle(color: p.ink)),
                        ),
                        PopupMenuItem(
                          value: '60',
                          child: Text('60 minutes', style: TextStyle(color: p.ink)),
                        ),
                        PopupMenuItem(
                          value: 'end',
                          child: Text(
                            'End of current track',
                            style: TextStyle(color: p.ink),
                          ),
                        ),
                        if (core.sleepActive) ...[
                          const PopupMenuDivider(),
                          const PopupMenuItem(
                            value: 'off',
                            child: Text(
                              'Turn off timer',
                              style: TextStyle(color: Color(0xfffa2d48)),
                            ),
                          ),
                        ],
                      ],
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 4,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              core.sleepActive
                                  ? Icons.bedtime_rounded
                                  : Icons.bedtime_outlined,
                              size: 16,
                              color: core.sleepActive
                                  ? const Color(0xfffa2d48)
                                  : p.muted,
                            ),
                            if (core.sleepActive) ...[
                              const SizedBox(width: 4),
                              Text(
                                core.sleepLabel,
                                style: const TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w700,
                                  color: Color(0xfffa2d48),
                                  fontFeatures: [
                                    ui.FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Add to Playlist',
                      visualDensity: VisualDensity.compact,
                      iconSize: 17,
                      color: p.muted,
                      icon: const Icon(Icons.playlist_add_rounded),
                      onPressed: hasTrack ? () => onAddPlaylist(track) : null,
                    ),
                    IconButton(
                      tooltip: 'Synced Lyrics & Immersive Stage (F)',
                      visualDensity: VisualDensity.compact,
                      iconSize: 17,
                      color: redesignPrefs.immersiveOpen ? p.ink : p.muted,
                      icon: const Icon(Icons.format_quote_rounded),
                      onPressed: () {
                        if (redesignPrefs.immersiveOpen) {
                          redesignPrefs.setImmersive(false);
                        } else {
                          redesignPrefs.setImmersiveTab(1);
                        }
                      },
                    ),
                    IconButton(
                      tooltip: 'Mute',
                      visualDensity: VisualDensity.compact,
                      iconSize: 17,
                      color: p.muted,
                      icon: Icon(
                        vol <= 0.001
                            ? Icons.volume_off_rounded
                            : Icons.volume_up_rounded,
                      ),
                      onPressed: () => core.player('mute'),
                    ),
                    SizedBox(
                      width: 82,
                      child: MediaSlider(
                        value: vol,
                        continuous: true,
                        onChanged: core.setVolume,
                      ),
                    ),
                    const SizedBox(width: 4),
                    IconButton(
                      tooltip: 'Dynamic Island',
                      visualDensity: VisualDensity.compact,
                      iconSize: 17,
                      color: p.muted,
                      icon: const Icon(Icons.picture_in_picture_rounded),
                      onPressed: core.island,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
          ],
        );
      },
    );
  }
}

/// 7. Immersive Full-Stage Lyrics / Focus Queue + Big Visualizer Window
/// Backed by an opaque GPU liquid mesh fragment shader (zero UI bleed-through).
class CiderImmersiveOverlay extends StatelessWidget {
  const CiderImmersiveOverlay({super.key, required this.core});

  final Core core;

  @override
  Widget build(BuildContext context) {
    final p = context.paints;
    return ValueListenableBuilder<Json>(
      valueListenable: core.playback,
      builder: (context, pb, _) {
        final track = object(pb['track']);
        final hasTrack = track.isNotEmpty;
        final playing = pb['playing'] == true;
        final pos = (pb['position'] as num?)?.toDouble() ?? 0;
        final dur = (pb['duration'] as num?)?.toDouble() ?? 0;
        final vol = (pb['volume'] as num?)?.toDouble() ?? .8;
        final frac = dur > 0 ? (pos / dur).clamp(0.0, 1.0) : 0.0;
        final key = trackKey(track);
        final palette = ambientPaletteFor(key);
        final tone = palette.$1;
        final highlight = palette.$3;
        final queue = core.queue;
        final curIdx = queue.isEmpty
            ? 0
            : core.queueIndex.clamp(0, queue.length - 1);
        final focusLines = <String>[
          if (hasTrack) core.displayTitle(track, context),
          if (hasTrack) core.displayArtist(track, context),
          for (var i = curIdx + 1; i < queue.length && i < curIdx + 6; i++)
            core.displayTitle(queue[i], context),
          if (!hasTrack) 'Play any song to enter Immersive Stage',
        ];

        final light = p.isLight;
        final fg = light ? p.ink : Colors.white;
        final fgMuted = light
            ? p.ink.withValues(alpha: .65)
            : const Color(0xb8ffffff);
        final fgSub = light
            ? p.ink.withValues(alpha: .58)
            : const Color(0xa6ffffff);
        final tab = redesignPrefs.immersiveTab;

        return Positioned.fill(
          child: Container(
            margin: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                color: light ? p.hairline : Colors.white.withValues(alpha: .14),
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: light ? .16 : .75),
                  blurRadius: 48,
                  offset: const Offset(0, 20),
                ),
              ],
            ),
            child: AmbientMeshBackdrop(
              seedKey: key,
              light: light,
              playing: playing,
              readSpectrum: core.readSpectrum,
              borderRadius: BorderRadius.circular(18),
              child: Column(
                children: [
                  // Top Strip inside Immersive Stage
                  Padding(
                    padding: const EdgeInsets.fromLTRB(22, 16, 18, 8),
                    child: Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(3),
                          decoration: BoxDecoration(
                            color: light
                                ? p.ink.withValues(alpha: .06)
                                : Colors.black.withValues(alpha: .32),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              _tabBtn(
                                'Focus View',
                                tab == 0,
                                () => redesignPrefs.setImmersiveTab(0),
                                fg: fg,
                                light: light,
                              ),
                              _tabBtn(
                                'Lyrics',
                                tab == 1,
                                () => redesignPrefs.setImmersiveTab(1),
                                fg: fg,
                                light: light,
                              ),
                              _tabBtn(
                                'Live Visualizer',
                                tab == 2,
                                () => redesignPrefs.setImmersiveTab(2),
                                fg: fg,
                                light: light,
                              ),
                            ],
                          ),
                        ),
                        const Spacer(),
                        Tooltip(
                          message: redesignPrefs.vinylMode
                              ? 'Switch to Cover Art'
                              : 'Switch to Spinning Vinyl',
                          child: Material(
                            color: redesignPrefs.vinylMode
                                ? highlight.withValues(alpha: .28)
                                : (light
                                      ? p.ink.withValues(alpha: .07)
                                      : Colors.white.withValues(alpha: .10)),
                            borderRadius: BorderRadius.circular(16),
                            child: InkWell(
                              onTap: redesignPrefs.toggleVinylMode,
                              borderRadius: BorderRadius.circular(16),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 6,
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.album_rounded,
                                      size: 15,
                                      color: redesignPrefs.vinylMode
                                          ? (light ? tone : highlight)
                                          : fg,
                                    ),
                                    const SizedBox(width: 5),
                                    Text(
                                      'Vinyl',
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                        color: fg,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Material(
                          color: light
                              ? p.ink.withValues(alpha: .08)
                              : Colors.white.withValues(alpha: .12),
                          borderRadius: BorderRadius.circular(16),
                          child: InkWell(
                            onTap: () => redesignPrefs.setImmersive(false),
                            borderRadius: BorderRadius.circular(16),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 6,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.close_rounded, size: 15, color: fg),
                                  const SizedBox(width: 5),
                                  Text(
                                    'Close (Esc)',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: fg,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),

                  // Main Split Stage (Left Beat-Reactive Art/Vinyl | Right Focus / Synced Lyrics / Live Visualizer)
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(44, 10, 44, 34),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 316,
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                BeatReactiveArtwork(
                                  cover: trackCover(track),
                                  size: 274,
                                  playing: playing,
                                  vinylMode: redesignPrefs.vinylMode,
                                  glowColor: light ? Colors.black : tone,
                                  light: light,
                                  readSpectrum: core.readSpectrum,
                                ),
                                const SizedBox(height: 24),
                                Row(
                                  mainAxisAlignment:
                                      MainAxisAlignment.spaceBetween,
                                  children: [
                                    Text(
                                      clock(pos),
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: fgMuted,
                                        fontFeatures: const [
                                          ui.FontFeature.tabularFigures(),
                                        ],
                                      ),
                                    ),
                                    if (core.loopA != null)
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 7,
                                          vertical: 1.5,
                                        ),
                                        decoration: BoxDecoration(
                                          color: highlight.withValues(alpha: .22),
                                          borderRadius: BorderRadius.circular(8),
                                        ),
                                        child: Text(
                                          core.loopB != null
                                              ? 'A-B ${clock(core.loopA!)}–${clock(core.loopB!)}'
                                              : 'A ${clock(core.loopA!)}',
                                          style: TextStyle(
                                            fontSize: 10,
                                            fontWeight: FontWeight.w700,
                                            color: light ? tone : highlight,
                                          ),
                                        ),
                                      ),
                                    Text(
                                      _remainingClock(pos, dur),
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: fgMuted,
                                        fontFeatures: const [
                                          ui.FontFeature.tabularFigures(),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 6),
                                MediaSlider(
                                  value: frac,
                                  onChanged: dur > 0
                                      ? (v) => core.command({
                                          'type': 'seek',
                                          'value': v * dur,
                                        })
                                      : null,
                                ),
                                const SizedBox(height: 16),
                                MarqueeText(
                                  hasTrack
                                      ? core.displayTitle(track, context).toUpperCase()
                                      : 'SOUNDFLOW',
                                  animate: playing,
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontFamily: SoundFlowType.heading,
                                    fontSize: 15,
                                    fontWeight: FontWeight.w700,
                                    color: fg,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  hasTrack
                                      ? '${core.displayArtist(track, context)} · ${sourceName(track, context)}'
                                      : 'Select any track',
                                  textAlign: TextAlign.center,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 12, color: fgSub),
                                ),
                                const SizedBox(height: 18),
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    IconButton(
                                      onPressed: () => core.player('previous'),
                                      icon: Icon(
                                        Icons.skip_previous_rounded,
                                        color: fg,
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Material(
                                      color: fg,
                                      shape: const CircleBorder(),
                                      child: InkWell(
                                        onTap: () => core.player('toggle'),
                                        customBorder: const CircleBorder(),
                                        child: SizedBox(
                                          width: 46,
                                          height: 46,
                                          child: Icon(
                                            playing
                                                ? Icons.pause_rounded
                                                : Icons.play_arrow_rounded,
                                            size: 26,
                                            color: light
                                                ? Colors.white
                                                : const Color(0xff111113),
                                          ),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    IconButton(
                                      onPressed: () => core.player('next'),
                                      icon: Icon(
                                        Icons.skip_next_rounded,
                                        color: fg,
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),

                          const SizedBox(width: 56),

                          // Right Column: Focus View / Synced Lyrics / Live Visualizer
                          Expanded(
                            child: switch (tab) {
                              1 => SyncedLyricsView(
                                  trackKey: key,
                                  title: trackTitle(track, context),
                                  artist: trackArtist(track, context),
                                  position: pos,
                                  duration: dur,
                                  fg: fg,
                                  offline: core.arguments.contains('--offline'),
                                  onSeek: dur > 0
                                      ? (sec) => core.command({
                                          'type': 'seek',
                                          'value': sec.clamp(0.0, dur),
                                        })
                                      : null,
                                ),
                              2 => Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'Live Audio Spectrum · 32-Band Real FFT',
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w600,
                                        color: fg.withValues(alpha: .74),
                                      ),
                                    ),
                                    const SizedBox(height: 18),
                                    SoundFlowVisualizer(
                                      playing: playing,
                                      progress: frac,
                                      volume: vol,
                                      mode: redesignPrefs.vizMode == 'off'
                                          ? 'bars'
                                          : redesignPrefs.vizMode,
                                      accent: light ? tone : fg,
                                      secondaryAccent: highlight,
                                      muted: fg.withValues(alpha: .35),
                                      height: redesignPrefs.vizMode == 'radial'
                                          ? 230
                                          : 165,
                                      showPeaks: true,
                                      durationSeconds: dur,
                                      seed: key.hashCode,
                                      readSpectrum: core.readSpectrum,
                                      onSeekFraction: dur > 0
                                          ? (f) => core.command({
                                              'type': 'seek',
                                              'value': f * dur,
                                            })
                                          : null,
                                    ),
                                    const SizedBox(height: 22),
                                    Row(
                                      children: [
                                        for (final m in const [
                                          ('bars', 'Bars'),
                                          ('wave', 'Wave'),
                                          ('mirror', 'Mirror'),
                                          ('radial', 'Radial'),
                                        ])
                                          Padding(
                                            padding: const EdgeInsets.only(
                                              right: 8,
                                            ),
                                            child: _tabBtn(
                                              m.$2,
                                              redesignPrefs.vizMode == m.$1,
                                              () => redesignPrefs.setVizMode(
                                                m.$1,
                                              ),
                                              fg: fg,
                                              light: light,
                                            ),
                                          ),
                                      ],
                                    ),
                                  ],
                                ),
                              _ => Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    for (
                                      var i = 0;
                                      i < focusLines.length;
                                      i++
                                    )
                                      Padding(
                                        padding: const EdgeInsets.symmetric(
                                          vertical: 10,
                                        ),
                                        child: Text(
                                          focusLines[i],
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontFamily: SoundFlowType.heading,
                                            fontSize: i == 0 ? 32 : 26,
                                            height: 1.18,
                                            letterSpacing: -0.6,
                                            fontWeight: FontWeight.w700,
                                            color: fg.withValues(
                                              alpha: switch (i) {
                                                0 => 1.0,
                                                1 => 0.62,
                                                2 => 0.42,
                                                3 => 0.28,
                                                _ => 0.18,
                                              },
                                            ),
                                          ),
                                        ),
                                      ),
                                    const SizedBox(height: 24),
                                    SizedBox(
                                      width: 280,
                                      child: SoundFlowVisualizer(
                                        playing: playing,
                                        progress: frac,
                                        volume: vol,
                                        mode: redesignPrefs.vizMode == 'radial'
                                            ? 'bars'
                                            : redesignPrefs.vizMode,
                                        accent: fg.withValues(alpha: .90),
                                        secondaryAccent: highlight,
                                        muted: fg.withValues(alpha: .35),
                                        height: 30,
                                        showPeaks: true,
                                        seed: key.hashCode,
                                        readSpectrum: core.readSpectrum,
                                      ),
                                    ),
                                  ],
                                ),
                            },
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _tabBtn(
    String label,
    bool active,
    VoidCallback onTap, {
    required Color fg,
    required bool light,
  }) => Material(
    color: active
        ? fg.withValues(alpha: light ? .12 : .20)
        : Colors.transparent,
    borderRadius: BorderRadius.circular(8),
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: active ? fg : fg.withValues(alpha: .65),
          ),
        ),
      ),
    ),
  );
}

/// 7b. Floating Real-Time Rust DSP Sound FX Rack + A-B Loop Controller.
class CiderSoundFxPanel extends StatelessWidget {
  const CiderSoundFxPanel({super.key, required this.core});

  final Core core;

  @override
  Widget build(BuildContext context) {
    final p = context.paints;
    final presets = const [
      ('pure', 'Pure'),
      ('bass', 'Bass Boost'),
      ('slowed', 'Slowed + Rev'),
      ('nightcore', 'Nightcore'),
      ('spatial', 'Spatial 8D'),
    ];

    Widget sliderRow(
      String label,
      String valueText,
      double value,
      double min,
      double max,
      ValueChanged<double> onChanged,
    ) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          SizedBox(
            width: 70,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: p.muted,
              ),
            ),
          ),
          Expanded(
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 3,
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5),
                activeTrackColor: p.accent,
              ),
              child: Slider(
                value: value.clamp(min, max),
                min: min,
                max: max,
                onChanged: onChanged,
              ),
            ),
          ),
          SizedBox(
            width: 48,
            child: Text(
              valueText,
              textAlign: TextAlign.right,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: p.ink,
                fontFeatures: const [ui.FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );

    return Positioned(
      right: 16,
      bottom: 80,
      child: ValueListenableBuilder<Json>(
        valueListenable: core.playback,
        builder: (context, _, _) {
          final loopA = core.loopA;
          final loopB = core.loopB;
          return Material(
            color: p.elevated,
            elevation: 20,
            borderRadius: BorderRadius.circular(16),
            child: Container(
              width: 344,
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: p.ink.withValues(alpha: p.isLight ? .12 : .14),
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.tune_rounded, size: 16, color: p.accent),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Sound FX · Rust DSP',
                          style: TextStyle(
                            fontFamily: SoundFlowType.heading,
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: p.ink,
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: () => core.applyDspPreset('pure'),
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          minimumSize: const Size(0, 26),
                        ),
                        child: Text(
                          'Reset',
                          style: TextStyle(fontSize: 11.5, color: p.muted),
                        ),
                      ),
                      InkWell(
                        onTap: () => redesignPrefs.setSoundFx(false),
                        borderRadius: BorderRadius.circular(8),
                        child: Padding(
                          padding: const EdgeInsets.all(4),
                          child: Icon(Icons.close_rounded, size: 16, color: p.muted),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final item in presets)
                        Material(
                          color: core.dspMode == item.$1
                              ? p.accent.withValues(alpha: p.isLight ? .16 : .24)
                              : p.ink.withValues(alpha: .06),
                          borderRadius: BorderRadius.circular(9),
                          child: InkWell(
                            onTap: () => core.applyDspPreset(item.$1),
                            borderRadius: BorderRadius.circular(9),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 5.5,
                              ),
                              child: Text(
                                item.$2,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: core.dspMode == item.$1
                                      ? (p.isLight ? p.ink : p.accent)
                                      : p.ink.withValues(alpha: .82),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  sliderRow(
                    'Speed',
                    '${core.playbackSpeed.toStringAsFixed(2)}x',
                    core.playbackSpeed,
                    0.65,
                    1.50,
                    (v) => core.updateSettingsPatch({
                      'dsp_mode': 'custom',
                      'playback_speed': (v * 20).round() / 20.0,
                    }),
                  ),
                  sliderRow(
                    'Bass',
                    '+${core.dspBassDb.toStringAsFixed(1)} dB',
                    core.dspBassDb,
                    0.0,
                    9.0,
                    (v) => core.updateSettingsPatch({
                      'dsp_mode': 'custom',
                      'dsp_bass_db': (v * 2).round() / 2.0,
                    }),
                  ),
                  sliderRow(
                    'Reverb',
                    '${(core.dspReverbMix * 100).round()}%',
                    core.dspReverbMix,
                    0.0,
                    0.65,
                    (v) => core.updateSettingsPatch({
                      'dsp_mode': 'custom',
                      'dsp_reverb_mix': (v * 100).round() / 100.0,
                    }),
                  ),
                  sliderRow(
                    'Treble',
                    '${core.dspTrebleDb >= 0 ? '+' : ''}${core.dspTrebleDb.toStringAsFixed(1)} dB',
                    core.dspTrebleDb,
                    -4.0,
                    6.0,
                    (v) => core.updateSettingsPatch({
                      'dsp_mode': 'custom',
                      'dsp_treble_db': (v * 2).round() / 2.0,
                    }),
                  ),
                  sliderRow(
                    'Width',
                    '${(core.dspSpatialWidth * 100).round()}%',
                    core.dspSpatialWidth,
                    0.5,
                    1.8,
                    (v) => core.updateSettingsPatch({
                      'dsp_mode': 'custom',
                      'dsp_spatial_width': (v * 20).round() / 20.0,
                    }),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Divider(height: 1, color: p.hairline),
                  ),
                  Row(
                    children: [
                      Text(
                        'A-B Loop',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: p.ink,
                        ),
                      ),
                      const Spacer(),
                      _loopChip(
                        loopA != null ? 'A · ${clock(loopA)}' : 'Set A [',
                        active: loopA != null,
                        onTap: core.hasTrack ? core.markLoopA : null,
                        p: p,
                      ),
                      const SizedBox(width: 6),
                      _loopChip(
                        loopB != null ? 'B · ${clock(loopB)}' : 'Set B ]',
                        active: loopB != null,
                        onTap: core.hasTrack ? core.markLoopB : null,
                        p: p,
                      ),
                      if (loopA != null || loopB != null) ...[
                        const SizedBox(width: 6),
                        _loopChip(
                          'Clear',
                          active: false,
                          onTap: core.clearLoop,
                          p: p,
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _loopChip(
    String label, {
    required bool active,
    required VoidCallback? onTap,
    required Paints p,
  }) => Material(
    color: active
        ? p.accent.withValues(alpha: p.isLight ? .16 : .24)
        : p.ink.withValues(alpha: .06),
    borderRadius: BorderRadius.circular(8),
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4.5),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            color: onTap == null
                ? p.muted.withValues(alpha: .4)
                : active
                ? (p.isLight ? p.ink : p.accent)
                : p.ink,
            fontFeatures: const [ui.FontFeature.tabularFigures()],
          ),
        ),
      ),
    ),
  );
}

/// 8. Floating Square Mini-Player Card (reproduces the bottom-left card in the screenshot!).
class CiderMiniPlayerCard extends StatelessWidget {
  const CiderMiniPlayerCard({
    super.key,
    required this.core,
    required this.onAddPlaylist,
  });

  final Core core;
  final ValueChanged<Json> onAddPlaylist;

  @override
  Widget build(BuildContext context) {
    final p = context.paints;
    return ValueListenableBuilder<Json>(
      valueListenable: core.playback,
      builder: (context, pb, _) {
        final track = object(pb['track']);
        if (track.isEmpty) return const SizedBox.shrink();
        final playing = pb['playing'] == true;
        final pos = (pb['position'] as num?)?.toDouble() ?? 0;
        final dur = (pb['duration'] as num?)?.toDouble() ?? 0;
        final frac = dur > 0 ? (pos / dur).clamp(0.0, 1.0) : 0.0;
        final liked = core.isLiked(track);

        return Positioned(
          left: 16,
          bottom: 80,
          child: Container(
            width: 244,
            decoration: BoxDecoration(
              color: p.elevated,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: p.hairline),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: p.isLight ? .16 : .65),
                  blurRadius: 30,
                  offset: const Offset(0, 12),
                ),
              ],
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Full-bleed top cover with top-right overlay buttons
                SizedBox(
                  height: 204,
                  width: 244,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      Artwork(trackCover(track), radius: 0),
                      const DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [
                              Color(0x55000000),
                              Colors.transparent,
                              Color(0xe6141418),
                            ],
                            stops: [0.0, 0.4, 1.0],
                          ),
                        ),
                      ),
                      Positioned(
                        top: 8,
                        right: 8,
                        child: Row(
                          children: [
                            _miniPillBtn(
                              Icons.volume_up_rounded,
                              () => core.player('mute'),
                            ),
                            const SizedBox(width: 5),
                            _miniPillBtn(
                              Icons.close_rounded,
                              redesignPrefs.toggleMiniPlayer,
                              tint: const Color(0xffd9415e),
                            ),
                          ],
                        ),
                      ),
                      Positioned(
                        left: 12,
                        right: 12,
                        bottom: 8,
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    trackTitle(track, context).toUpperCase(),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontFamily: SoundFlowType.heading,
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w700,
                                      color: Colors.white,
                                    ),
                                  ),
                                  Text(
                                    trackArtist(track, context),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 10.5,
                                      color: Color(0xc8ffffff),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            InkWell(
                              onTap: () => core.action('like', track),
                              child: Icon(
                                liked
                                    ? Icons.star_rounded
                                    : Icons.star_border_rounded,
                                size: 17,
                                color: Colors.white,
                              ),
                            ),
                            const SizedBox(width: 8),
                            InkWell(
                              onTap: () => onAddPlaylist(track),
                              child: const Icon(
                                Icons.add_rounded,
                                size: 18,
                                color: Colors.white,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),

                // Scrubber + Transport Row
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
                  child: Column(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(2),
                        child: LinearProgressIndicator(
                          value: frac,
                          minHeight: 3,
                          backgroundColor: p.ink.withValues(alpha: .14),
                          valueColor: AlwaysStoppedAnimation<Color>(p.ink),
                        ),
                      ),
                      const SizedBox(height: 5),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            clock(pos),
                            style: TextStyle(
                              fontSize: 10,
                              color: p.muted,
                              fontFeatures: const [
                                ui.FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                          Text(
                            _remainingClock(pos, dur),
                            style: TextStyle(
                              fontSize: 10,
                              color: p.muted,
                              fontFeatures: const [
                                ui.FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                        children: [
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            iconSize: 19,
                            color: p.ink,
                            onPressed: () => core.player('previous'),
                            icon: const Icon(Icons.fast_rewind_rounded),
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            iconSize: 26,
                            color: p.ink,
                            onPressed: () => core.player('toggle'),
                            icon: Icon(
                              playing
                                  ? Icons.pause_rounded
                                  : Icons.play_arrow_rounded,
                            ),
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            iconSize: 19,
                            color: p.ink,
                            onPressed: () => core.player('next'),
                            icon: const Icon(Icons.fast_forward_rounded),
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            iconSize: 16,
                            color: (core.settings['repeat'] ?? 'off') != 'off'
                                ? p.accent
                                : p.muted,
                            onPressed: () => core.player('repeat'),
                            icon: Icon(
                              core.settings['repeat'] == 'one'
                                  ? Icons.repeat_one_rounded
                                  : Icons.repeat_rounded,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _miniPillBtn(IconData icon, VoidCallback onTap, {Color? tint}) =>
      Material(
        color: tint ?? Colors.black.withValues(alpha: .55),
        shape: const CircleBorder(),
        child: InkWell(
          onTap: onTap,
          customBorder: const CircleBorder(),
          child: SizedBox(
            width: 24,
            height: 24,
            child: Icon(icon, size: 13, color: Colors.white),
          ),
        ),
      );
}
