# Building Rise Player for macOS

The app runs on macOS 15 Sequoia and newer, on Apple silicon. To build it you need Xcode 26 or later and
Rust:

```bash
brew install rust
```

Clone `rise-player-core` beside this repository (or set `RISE_CORE_DIR`), then open
`Rise Player.xcodeproj` and run. Two scripts run before the app is put together, and write only into
`build/`:

- `scripts/build-core.sh` builds the core.
- `scripts/build-mpv.sh` downloads libmpv and what it needs, checks the downloads, and builds them into one
  file for macOS 15. That takes about three minutes and an internet connection, the first time and
  whenever the script is changed. Their licences go into the app too.

Lyrics, visualisers, Get Info, converting and devices are extensions, which are in
[rise-player-extensions](https://github.com/raynedotstudio/rise-player-extensions). A build has none of them until you install
them in **Settings > Components**. To have them inside a build instead, such as when working on them, clone that repository
beside this one and set `RISE_EMBED_EXTENSIONS` to `YES` in the target's build settings. Don't commit that change.

Before macOS 26 there is no Liquid Glass, so floating panels are blurred instead (`GlassView`). Debug
builds show those on newer versions when `RISE_PLAIN_PANELS` is set.

To make a disk image to install it from, run `scripts/make-dmg.sh`. It puts `Rise-Player-<version>.dmg` in
`build/dmg/`, with the background for that kind of version from `scripts/dmg/`.

## Versions

The app and the core each have their own version, made of the year, the month and a build number. It only changes
when that part does, and never goes back to a lower number.

| Version | Shown as |
| --- | --- |
| `27.1.100` | 27.1 Experimental |
| `27.1.101` to `27.1.199` | 27.1 Experimental 1, 2 and so on |
| `27.1.201` to `27.1.299` | 27.1 Preview 1, 2 and so on |
| `27.1.300` | 27.1, the release |
| `27.1.301` | 27.1.1, the first fix |

To change it, set **Marketing Version** in the target's build settings. The build number follows it.

## Finding your way

| Folder | What is in it |
| --- | --- |
| `App` | The app's start, its menus, and what they do |
| `Core` | The Swift side of the core's C interface |
| `Model` | What is playing, and covers |
| `Library` | The main window: sidebar, pages, song lists and the media bar |
| `Player` | Now Playing: video, seek bar, queue, equaliser and the pop-out player |
| `Settings` | The Settings window, whose rows are the core's own settings |
| `Streaming` | Apple Music, Spotify, Explore and concerts |
| `Tools` | CDs and DVDs, mpv plugins, and the side of extensions that is the app's |
| `Parts` | Where each area adds its pages, commands and menus as the app starts |
| `Support` | Looks, small views and notices |

`AppIcon.icon`, `AppIconPreview.icon` and `AppIconExperimental.icon` open in Icon Composer. Disk images get the icon and
background that go with the version. Builds from Xcode have the one in **Primary App Icon Set Name**, which is the
experimental one for now, so change it along with the version.

To try something without touching your own library, set `RISE_DATA_DIR` to an empty folder.

YouTube links need `yt-dlp` (`brew install yt-dlp`).
