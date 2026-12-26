<p align="center">
  <img src="IthaMedia/ithamedia%20logo.jpeg" alt="IthaMedia" width="480">
</p>

# IthaMedia

MediaBox clone for Apple TV (tvOS): Israeli live TV, on-demand shows, radio and podcasts, plus your own IPTV playlists. Written in SwiftUI with no third-party libraries. The interface is in Hebrew.

![Home screen](docs/home.jpg)

## Features

- **Live TV:** 14 channels, including Kan 11, Keshet 12, Reshet 13, Now 14 and i24NEWS.
- **VOD:** shows from Kan 11, Keshet 12 and Reshet 13, with a search for each channel.
- **Next episode:** suggested 20 seconds before the end, and played automatically unless you decline.
- **Radio and podcasts:** 62 stations and 3 podcasts.
- **IPTV:** add your own M3U address or Xtream account. No playlists are included.
  - Channel list by category, with what is on now, and a guide grid (XMLTV) by day
  - Catch-up, start over and going back in time, on channels whose provider keeps an archive
  - Sorting, hiding and reordering categories, favourites, search in channels and programmes, reminders while the app is open
  - Films and series from Xtream accounts
- **Favourites and recently watched:** live channels and on-demand programmes are listed separately, and playback resumes where you stopped.
- **Top Shelf:** recently watched live channels and on-demand programmes appear on the Apple TV home screen, with the programme that is on now for channels covered by the guide.
- **Reset:** erase everything the app has saved from the settings tab.

## Requirements

- Apple TV with tvOS 17 or later
- To build: a Mac with a version of Xcode that supports synchronized folders (Xcode 16 or later)

## Build

1. Open `IthaMedia/IthaMedia.xcodeproj` in Xcode.
2. Under **Signing & Capabilities**, choose your team for both targets, `ithamedia` and `TopShelf`.
3. If the bundle IDs are not available to your team, change both. The extension's ID must start with the app's ID.
4. Choose your Apple TV and run.

To build an unsigned IPA from the `IthaMedia` folder:

```bash
xcodebuild -project IthaMedia.xcodeproj -target ithamedia -sdk appletvos -configuration Release CODE_SIGNING_ALLOWED=NO SYMROOT=build build
mkdir -p build/ipa/Payload
cp -R build/Release-appletvos/ithamedia.app build/ipa/Payload/
(cd build/ipa && zip -qry ../ithamedia-unsigned.ipa Payload)
```

## Signing and the Top Shelf

An unsigned IPA has to be signed with your own certificate and a tvOS provisioning profile before it can be installed. Sign both parts:

| Part | Bundle ID |
|---|---|
| `ithamedia.app` | `com.ithamarkap.ithamedia` |
| `PlugIns/TopShelf.appex` | `com.ithamarkap.ithamedia.topshelf` |

The Top Shelf row needs storage that the app and its extension share. The app tries the App Group `group.com.ithamarkap.ithamedia`, then any App Group in the signing profile, then a shared keychain.

If the row is missing after an update, restart the Apple TV. The settings tab shows when the row last loaded.

## Project layout

| Path | Contents |
|---|---|
| `IthaMedia/IthaMedia` | The app: `Core` (data and loading), `Views`, `IPTV` (playlists, guide, archive and player), and `catalog.json` (channels, stations and podcasts) |
| `IthaMedia/TopShelf` | The home screen extension and programme guide |
| `IthaMedia/Shared` | Code used by both |
| `IthaMedia/Tools` | Command-line checks for the parsers, streams and VOD. Each file starts with how to run it. `fake-provider.py` is a pretend IPTV provider for testing |
| `dex.py`, `dex.py tutorial.md` | A small reader for Android code, and how to use it |
| `APK official addresses.md` | Official broadcaster addresses found in the Android app, with test results |

## Privacy

There are no accounts, analytics or ads. Favourites, history and playlists stay in the Apple TV's keychain. The app connects only to the broadcasters and stations you open, any playlist you add, and the public programme guide.

## Content and credits

IthaMedia hosts no content. It plays streams that the broadcasters and stations offer themselves, and they may change or stop at any time. Some may work only in Israel.

- Programme guide: [fishenzon-epg/EPG](https://github.com/fishenzon-epg/EPG)
- Most TV channel logos: [tv-logo/tv-logos](https://github.com/tv-logo/tv-logos)

Channel, station and podcast names, logos and artwork belong to their owners. This project is not affiliated with or endorsed by them.
