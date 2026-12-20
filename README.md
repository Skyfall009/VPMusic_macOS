<img src="VPMusicIcon.png" width="112" alt="VPMusic icon">

# VPMusic for macOS

VPMusic plays music straight from a folder on your Mac. Choose a folder, click a song, and adjust the sound with a five band equalizer. VPMusic remembers your last folder and volume between sessions.

## Screenshots

<p align="center">
  <img src="screenshots/Player.jpg" width="48%" alt="VPMusic playing a track with the song list visible">
  <img src="screenshots/Equalizer.jpg" width="48%" alt="VPMusic with the five band equalizer open above the song list">
</p>

## Build and install

You need macOS 12 or later and the Swift compiler included with Xcode or Apple’s Command Line Tools. The build script targets the processor in the Mac you build on.

1. Download and extract the [source archive](https://github.com/Skyfall009/VPMusic_macOS/archive/refs/heads/main.zip) or clone this repository.
2. Keep `VPMusic.swift`, `VPMusicIcon.png`, and `Build VPMusic.command` together in the same folder.
3. Open Terminal in that folder and run the following command.

```bash
bash "Build VPMusic.command"
```

The script compiles the app, creates its icon, and signs it locally. When Finder reveals `VPMusic.app`, drag it into Applications. Quit any running copy before replacing it.

## Play your music

1. Press **⌘O** and choose a music folder. Select **Include subfolders** if your albums are in separate folders.
2. Click a song to play it. VPMusic sorts tracks by filename, so numbered files play in track order.
3. Use the playback controls or your Mac’s media keys. Drag the progress slider to jump to another part of the song.
4. Open **EQ** to adjust the sound. Choose **Flat** to reset all five bands to 0 dB.

If you add songs while VPMusic is open, click the refresh button beside the folder name to scan again.

## Supported audio

VPMusic looks for MP3, WAV, WAVE, M4A, AIF, AIFF, and CAF files. Playback depends on the audio encoding supported by macOS.

## About

VPMusic 2.2 is written in Swift using SwiftUI, AppKit, AVFoundation, and MediaPlayer.

## License

VPMusic is released into the public domain under [the Unlicense](LICENSE). You can use, modify, share, or sell it for any purpose. No attribution is required.
