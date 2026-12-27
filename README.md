<p align="center">
  <img src="resources/icon.png" width="80" height="80" alt="SoundFlow">
</p>

<h1 align="center">SoundFlow</h1>

<p align="center">A music player for Windows by Despito Studio.</p>

Telegram: https://t.me/soundflowceo

<p align="center">
  <a href="https://github.com/despito-studio/SoundFlow/releases">Download</a> ·
  <a href="CHANGELOG.md">What's new</a> ·
  <a href="SUPPORT.md">Support</a>
</p>

SoundFlow brings music search, your library, and playback controls together in one calm interface. Find new tracks, build playlists, and keep the music close while you work.

## Features

- **Search and discover music.** Search YouTube and SoundCloud, Spotify track link support, curated picks, and artist pages.
- **Your own library.** Playlists, favorite tracks, and listening history.
- **Floating Dock.** A transparent playback control bar. Drag it up to open the current track and queue; drag it down or press Escape to collapse it.
- **Dynamic Island.** Compact controls on your desktop, with a quick overlay on top of other apps.
- **Personalization.** Themes, icon variants, sound settings, and reduced animations.
- **In-app updates.** New version notifications and one-click install with automatic restart.

## Download

Official builds are available in [GitHub Releases](https://github.com/despito-studio/SoundFlow/releases). Platform: **Windows x64**.

| File | How to use |
| --- | --- |
| `SoundFlow-<version>-Setup.exe` | Run the installer and follow the prompts. SoundFlow opens automatically after installation. |
| `SoundFlow-<version>-windows-x64.zip` | Extract the archive fully and run `SoundFlow.exe` from the root folder. |

Both the installed and portable versions support in-app updates. Current version: **2.1.0**.

In versions 1.0.0 and 1.1.0, the update check could hang. To move from those versions, run the latest installer once, or download and extract a new portable ZIP. Your library and settings are preserved.

## Keyboard shortcuts

| Shortcut | Action |
| --- | --- |
| `Ctrl+K` | Open Command Palette / search |
| `F` | Open Immersive Stage (Focus / Lyrics / Visualizer) |
| `D` | Open Sound FX / Rust DSP and A–B Loop |
| `V` | Switch visualizer mode (`Bars` / `Wave` / `Mirror` / `Radial` / `Off`) |
| `Shift+←` / `Shift+→` | Seek ±5 seconds |
| `[` / `]` / `\\` | Set point A / point B / reset A–B Loop |
| `Ctrl+L` | Add or remove the current track from favorites |
| `Ctrl+Alt+M` or `Ctrl+Shift+Space` | Show the compact Island on top of the current app |
| `Ctrl+Alt+Shift+M` | Open the Island with keyboard control |
| `Escape` | Collapse the expanded player or Island |

## Feedback

Use [Issues](https://github.com/despito-studio/SoundFlow/issues) for bugs and suggestions. Before posting, check the [support rules](SUPPORT.md). Report vulnerabilities via the [security policy](SECURITY.md).

Project spaces follow the [code of conduct](CODE_OF_CONDUCT.md).

## For developers

The interface is built with Flutter; the audio engine and library are written in Rust. Build and release instructions are in [Windows build](docs/WINDOWS.md), the component overview is in the [architecture](docs/ARCHITECTURE.md), and interface principles are in the [design system](docs/design/SOUNDFLOW-REDESIGN.md).

Cloud features and SoundFlow Plus require a separately configured service; building the client yourself does not grant paid access.

## License

The source code is licensed under the [Apache License 2.0](LICENSE).

Third-party libraries, icons, and fonts have their own licenses and attributions in [resources/licenses](resources/licenses). Music artwork rights are described in [ARTWORK.md](resources/ARTWORK.md).
