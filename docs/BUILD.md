# Building Rise Player for Mac

Rise Player for Mac is made from three repositories. This one has the app. [rise-player-core](https://github.com/raynedotstudio/rise-player-core) finds and plays your media, and is shared with the Windows version. [rise-player-extensions](https://github.com/raynedotstudio/rise-player-extensions) has the extensions, which you only need if you're working on them.

## What you need

- macOS 15 Sequoia or later, on a Mac with Apple silicon
- Xcode 26 or later
- Rust, which you can install with `brew install rust`

To play YouTube links, you'll also need yt-dlp. You can get it with `brew install yt-dlp`.

## Getting the code

Clone both repositories into the same folder:

```
git clone https://github.com/raynedotstudio/rise-player-swift.git
git clone https://github.com/raynedotstudio/rise-player-core.git
```

If the core is somewhere else, set `RISE_CORE_DIR` to its folder.

## Building

Open `Rise Player.xcodeproj` and run. Two scripts run before the app is put together, and only write to `build/`:

- `scripts/build-core.sh` builds the core.
- `scripts/build-mpv.sh` builds libmpv.

To try something without touching your own library, set `RISE_DATA_DIR` to an empty folder.

Before macOS 26 there's no Liquid Glass, so floating panels are blurred instead. To see those on a newer version, set `RISE_PLAIN_PANELS` in a Debug build.

### libmpv

libmpv isn't in the repository. The script downloads it and what it needs, checks the downloads, and builds them into one file. This takes about three minutes and needs an internet connection, but only the first time and whenever the script is changed. Their licences go into the app too.

### Extensions

Lyrics, visualisers, Get Info and converting are extensions. A build has none of them until you install them in **Settings > Components**.

To have them inside a build instead, such as when you're working on them, clone rise-player-extensions into the same folder and set `RISE_EMBED_EXTENSIONS` to `YES` in the target's build settings, or to the folders of the ones you want, like `lyrics visualiser`. Please don't commit that change. To make your own, see the [extensions document](https://github.com/raynedotstudio/rise-player-extensions/blob/main/docs/EXTENSIONS.md).

### Disk images

To make a disk image to install the app from, run `scripts/make-dmg.sh`. It puts `Rise-Player-<version>.dmg` in `build/dmg/`, with the icon and background that go with the version. For one with extensions in it, run `RISE_EMBED_EXTENSIONS="lyrics visualiser" scripts/make-dmg.sh`.

## If you change the core

The app builds whatever is in your `rise-player-core` folder, so you can try changes before you commit them. When you change both, push the core first, so that nobody gets an app that needs a core they don't have.

There's more on this in the [core's building instructions](https://github.com/raynedotstudio/rise-player-core/blob/main/docs/BUILD.md#if-you-change-the-core).

## Versions

Every part of Rise Player has its own version, made of the year, the month and a build number. It only changes when that part does.

| Version | Shown as |
| --- | --- |
| `27.1.101` to `27.1.199` | 27.1 Experimental 1, 2 and so on |
| `27.1.201` to `27.1.299` | 27.1 Preview 1, 2 and so on |
| `27.1.300` | 27.1, the release |
| `27.1.301` | 27.1.1, the first fix |

The month is the one it comes out in, so if 27.1 isn't ready until February, it becomes 27.2. Please don't go back to a lower number, as nobody would get the update.

You'll find them in:

- **Windows app:** `apps/Rise.Player.App/Package.appxmanifest` in [rise-player-windows](https://github.com/raynedotstudio/rise-player-windows). This one needs a `0` at the end, like `27.1.201.0`
- **Mac app:** **Marketing Version** in the target's build settings, in [rise-player-swift](https://github.com/raynedotstudio/rise-player-swift). The build number follows it
- **Core:** `Cargo.toml` in [rise-player-core](https://github.com/raynedotstudio/rise-player-core)
- **Extensions:** `manifest.json` for each extension, in [rise-player-extensions](https://github.com/raynedotstudio/rise-player-extensions)

Builds from Xcode have the icon in **Primary App Icon Set Name**, which is the experimental one for now, so change it along with the version. `AppIcon.icon`, `AppIconPreview.icon` and `AppIconExperimental.icon` open in Icon Composer.

## Releasing

Whenever you change something that people would notice, add a line about it to `docs/release-notes/next.md`. Group new features under headings like `### Streaming`, and leave anything you don't need empty, as it's taken out. For your own title, put it on the first line, like `# Introducing 27.1 Preview!`, with an introduction under it if you want one.

When you're ready to release:

1. Open [the Release workflow](https://github.com/raynedotstudio/rise-player-swift/actions/workflows/release.yml) and select **Run workflow**.
2. Choose what to release, and tick the extensions you want inside the app. People can install the rest themselves.
3. Open the draft in [releases](https://github.com/raynedotstudio/rise-player-swift/releases) and wait for the `.dmg` to be added, then check everything.
4. Publish it. Nobody can see it until then.

| Choice | What you get, if it's January 2027 |
| --- | --- |
| Experimental | 27.1 Experimental 1, or the next one |
| Preview | 27.1 Preview 1, or the next one |
| Release | 27.1 |
| Fix | 27.1.1, or the next one. This stays on the month of the release it fixes |

Only Experimental versions are marked as a pre-release on GitHub. People with a full release only hear about other full releases in the app, and everyone else hears about every new version.

To test it first, tick **Only try it, without making a release**. It shows you the notes and builds the app as it is now, and you can download that from the workflow run. Nothing is changed or released.

The workflow changes the version in the app, moves the notes to a file named after it, and commits both to the branch you ran it from. Known issues stay in `next.md` for the next release, so remove the ones you've fixed.

The banner comes from `branding/rise` in [github-resources](https://github.com/raynedotstudio/github-resources), named like `27.1_preview_header_release_macos.png`, or `27.1_header_release_macos.png` for a full release.

If you push more code before publishing, run the workflow again with the same choice. It builds the newer code and replaces the downloads in the draft, but leaves the notes alone. If only the build failed, you can select **Re-run failed jobs** instead.

To include extensions, the workflow needs the secret `RISE_EXTENSIONS_KEY`, which is a deploy key that can read rise-player-extensions. You don't need it for a release without any.

## Core updates

You can update the core from **Settings > Components** without installing a new version of the app. Updates come from the [rise-player-core releases](https://github.com/raynedotstudio/rise-player-core/releases) and are saved in `~/Library/Application Support/RiseMediaPlayer/core`. The app checks that they're signed by us and that they work with your version. If Rise Player doesn't start after an update, it goes back to the core it came with.

macOS doesn't allow this in builds with the hardened runtime, so those get a newer core with updates to the app instead.

## Finding your way

These are in `Rise Player`:

| Folder | What's in it |
| --- | --- |
| `App` | How the app starts, its menus, and what they do |
| `Core` | The Swift side of the core's C interface |
| `Model` | What's playing, and covers |
| `Library` | The main window: sidebar, pages, song lists and the media bar |
| `Player` | Now Playing: video, seek bar, queue, equaliser and the pop-out player |
| `Settings` | The Settings window, whose rows are the core's own settings |
| `Streaming` | Apple Music, Spotify, Explore and concerts |
| `Tools` | CDs and DVDs, mpv plugins, and the app's side of extensions |
| `Parts` | Where each area adds its pages, commands and menus as the app starts |
| `Support` | Looks, small views and notices |
