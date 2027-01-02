<div align="center">
    <img src="https://github.com/raynedotstudio/github-resources/raw/main/branding/rise/icons/app/release/macos.png"
        title="Rise Player" alt="Rise Player logo" width="128" />
    <h1>Rise Player for macOS</h1>
    <p>
        <b>Brings all your media to a whole new level. 27.1 Experimental is out now!</b>
    </p>
    <img src="https://github.com/raynedotstudio/github-resources/raw/main/branding/rise/screenshot_banner_27.1_macos.png"
        title="Rise Player" alt="Rise Player showing an album, a music library and Cover Flow" width="864" />
    <br/><br/>
    <p>Part of the Rise Media suite of applications</p>
</div>

**Rise Player** brings all of your media to a whole new level. Whether it's videos, the music stored on your Mac, discs or your favourite streaming services, you'll love our player. One library for everything, with settings that are second to none.

This is the Mac version of [Rise Player for Windows](https://github.com/raynedotstudio/rise-player-windows). It's a brand new app made just for macOS, and it uses the same [core](https://github.com/raynedotstudio/rise-player-core) as the Windows version to find and play your media. 27.1 Experimental is the first version we've released for the Mac, so features and user interface elements may change. But as always, give your feedback and report issues as you find them! Enjoy.

## Appearance & design

Rise Player is built with AppKit to feel at home on the Mac. It uses Liquid Glass on macOS 26 and later, with native toolbars, menus and sidebars, and it works on macOS Sequoia too. The window can take on the colours of the album or artist you're looking at, and you can move the buttons on the player to wherever you want them.

## Features

- Support for a huge range of file types and codecs with libmpv. Play videos, music, audiobooks and streams with ease. It's included in the app, so there's nothing else to install.
- Apple Music and Spotify support! Sign in from settings to browse, search and play from your account.*1
- Fused library. Songs, albums and artists saved in Apple Music or Spotify can show up alongside the files on your Mac, on the same pages and in search.
- An Explore page with new releases, charts, radio and recommendations from your streaming service.
- Songs, albums, artists and videos pages with view and sorting options, including Cover Flow. Pinch to change the size.
- Animated album artwork, as well as animated artist headers and logos.
- Playlists with descriptions and custom covers. Import and export .m3u, .m3u8, .pls and .xspf.*2
- A queue you can search, sort and save as a playlist, and Smart Queue, which adds similar songs when it's about to run out.
- Lyrics that can be highlighted word by word.
- Subtitles with lots of customisation options.
- Built in visualisers, and support for Milkdrop (.milk) and Winamp Classic (.avs) presets.
- Support for 360 videos. Drag to look around.
- A pop-out player that stays on top of your other windows.
- Edit metadata for songs, albums, artists and videos, or convert them to other file types.
- Play and rip audio CDs, and play DVDs and Blu-rays.
- Play links from Apple Music, Spotify and YouTube.*3
- Casting, crossfade, an equaliser, chapters and keyboard shortcuts.

## Downloads

[Download 27.1 Experimental for Mac](https://github.com/raynedotstudio/rise-player-swift/releases)

You'll need macOS 15 Sequoia or later and a Mac with Apple silicon. Open the DMG and drag Rise Player to your Applications folder.

macOS will block it the first time, as it isn't signed with an Apple developer certificate. Try to open it once, then go to **System Settings > Privacy & Security** and select **Open Anyway**.

You can also [build it yourself](/docs/BUILD.md).

> [!NOTE]
> Rise Player for macOS is very experimental, so expect bugs, crashes and things that don't work yet. Features may change too.

## Help and documentation

- [Help for the Mac](https://rayne.studio/rise/help/mac/)
- [Building instructions](/docs/BUILD.md)
- [Contributing](/docs/CONTRIBUTING.md)
- [Privacy policy](/docs/PRIVACY.md)

## Contributing

If you'd like to contribute, feel free to submit a pull request. Our [building instructions](/docs/BUILD.md) will help you get started and show you where everything is. Anything that isn't part of the user interface, like the library, queue and playback, lives in [Rise Player Core](https://github.com/raynedotstudio/rise-player-core).

You can also [submit an issue](https://github.com/raynedotstudio/rise-player-swift/issues/new) if you've found a bug or have an idea.

## Credits

Rise Player is designed and developed by [Joseph Beattie (@josephbeattie)](https://github.com/josephbeattie).

It also uses these projects:

- [mpv and libmpv](https://github.com/mpv-player/mpv) are the base of Rise Player, and the reason we can support so many file types.
- [yt-dlp](https://github.com/yt-dlp/yt-dlp) is used for links and music videos.
- [Unison](https://github.com/better-lyrics/unison), [lrcmux](https://lrcmux.dev) and [LRCLIB](https://github.com/tranxuanthang/lrclib) provide lyrics.
- [MusicBrainz](https://musicbrainz.org) and the [Cover Art Archive](https://coverartarchive.org) provide CD info, artwork and song credits.
- [libimobiledevice](https://libimobiledevice.org) is used for iPhones and iPods.

Our icon was designed by [itsDevBlaze](https://github.com/itsDevBlaze).

## Licensing

This is free software with no warranty of any kind. Sorry :(

We use the [GPL License V3](/docs/LICENSE). libmpv and the libraries it needs have their own licenses, which are included in the app.

## Notes

*1 - Apple Music needs an active subscription and Spotify needs Premium. Rise Player is not affiliated with Apple or Spotify.

*2 - Descriptions for playlists will only be kept on export when using the .xspf format, as the other formats don't support them.

*3 - YouTube links need yt-dlp to be installed. You can get it with `brew install yt-dlp`.
