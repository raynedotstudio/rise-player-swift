# Introducing 27.1 Experimental, now on the Mac!

### Rise Player is finally on the Mac! Well, sort of. This one is very experimental.

> [!WARNING]
> **This is an experimental version, and the first one we've ever released for the Mac.** Expect bugs, crashes and things that don't work yet. Features may change or disappear between versions. If you need something you can rely on every day, please wait for the full release.
>
> Keep a backup of any files you edit or convert with it too, just in case.

It's a brand new app made just for macOS, and it uses the same core as the Windows version to find and play your media. It says Experimental in the version number, so you always know what you're running.

You'll need macOS 15 Sequoia or later and a Mac with Apple silicon. Intel Macs aren't supported, sorry :(

To install it, open the DMG and drag Rise Player to your Applications folder. macOS will block it the first time, as this version isn't signed with an Apple developer certificate. Try to open it once, then go to System Settings > Privacy & Security and select Open Anyway.

## New features
### Made for the Mac
- Built with AppKit, with native toolbars, menus and sidebars. It uses Liquid Glass on macOS 26 and later, and works on Sequoia too.
- Play to AirPlay speakers, TVs and speakers nearby, or your other Spotify devices.
- Pinch on your trackpad to change the size of your covers.
- Set Rise Player as the default app for your music or videos from settings.

### Streaming
- Apple Music and Spotify support! Sign in from settings to browse, search and play from your account.(1)
- Your Apple Music and Spotify library shows up alongside the files on your Mac, on the same pages. Only want to see your own files? Set Source to On This Mac in the filter menu.
- Use both services at the same time, and choose which one plays first when they both have a song.
- An Explore page with new releases, charts, radio and recommendations from your service.
- Concerts near you, with tickets, a map and an option to add them to your calendar. Use your location or choose a city.
- Play links from Apple Music, Spotify and YouTube, as well as other online streams.(2)
- Music videos on album pages.(2)

### Media library
- Pages for your songs, albums, artists, videos and playlists. Sort, group and filter them by things like genre, decade, rating and length.
- Cover Flow! Flick through your library one cover at a time.
- Animated album artwork, and header videos and logos for artists.
- Drag a folder onto the window to add it to your library. If you drag files instead, they'll play.
- Favourites, which get a playlist of their own.
- Playlists can have both songs and videos in them, with descriptions and custom covers. Import and export .m3u, .m3u8, .pls and .xspf files.
- Customise your sidebar! Move, group and hide pages.

### Now playing
- Plays a huge range of music and video files with libmpv. It's included in the app, so there's nothing else to install.
- A queue you can search, sort and save as a playlist. Remove duplicates, undo changes, see what you've already played, or stop after the current song.
- Smart queue adds similar songs when your queue is about to run out. If it picks something you don't like, choose Suggest Less or Never Suggest.
- A pop-out player that can stay on top of your other windows. Choose its size, position and buttons.
- Move the buttons on the player to wherever you want them.
- Crossfade, an equaliser, and an option to even out volume so every song plays at about the same loudness.
- Pick up where you left off.
- Chapters, video adjustments and snapshots.
- Customise your subtitles, and show a second language at the same time.
- Support for 360 videos. Drag to look around.

### Lyrics and visualisers
- Lyrics that can be highlighted word by word, from your files or from Unison, lrcmux and LRCLIB. You can see who performed, wrote and produced a song too.
- Built in visualisers, with thousands more to download. You can also import your own AVS and MILK files.
- Visualisers work with Apple Music and Spotify. macOS will ask for permission to record audio, which is only used to hear the music that's playing. Nothing is recorded.

### Metadata Manager
- Edit the titles, artwork, lyrics, dates and more for your songs, albums and videos.
- Convert music to MP3, AAC, FLAC, Opus, Ogg Vorbis or WAV, and videos to MP4, MKV or WebM.
- Do both straight from Finder, by Control-clicking a file and opening Services.

### CDs, DVDs and Blu-rays
- Play audio CDs, with album info and artwork from MusicBrainz.
- Rip your CDs to AAC, MP3, WMA, FLAC or ALAC.
- Play DVDs, Blu-rays and .iso files, with titles and disc menus. You can skip the menu and go straight to the film if you'd rather.

### Settings
- Change most keyboard shortcuts to whatever you like.
- Lots to personalise, including the accent colour, app font, cover corners, song lists and how much colour the app takes from your artwork.
- A setup for when you first open the app, where you can choose your folders, sign in to a streaming service and pick a theme.
- The core of the app can update from Settings > Components, without waiting for a new version of the player. If Rise Player doesn't start properly after an update, it goes back to the core it came with.

## Known issues
- This is an experimental version, so there are probably more issues than the ones listed here. Please tell us about any you find!
- The equaliser and volume boost don't work with songs from Apple Music or Spotify.
- If Spotify is silent over AirPlay, allow Rise Player under System Audio Recording Only in System Settings > Privacy & Security, then play the song again.
- Copy-protected DVDs won't play, and some Blu-rays may not either.

(1) - Apple Music needs an active subscription and Spotify needs Premium. Rise Player is not affiliated with Apple or Spotify.

(2) - YouTube links and full music videos need yt-dlp to be installed. You can get it with `brew install yt-dlp`.
