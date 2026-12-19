# Playlist Saver

Android app: paste the link of a public Spotify, YouTube or YouTube Music
playlist, and it finds the songs on YouTube, downloads the audio and files it
in the phone's Music folder:

```
Music/Artist/1980 - Album/01 - Song.m4a
```

Needs Android 10 or newer. For music you have the right to copy; YouTube's
terms do not allow downloads without permission, so it cannot go on Google Play.

## How it works

1. Reads the playlist from its public page. Spotify shows 100 songs at most.
2. Searches YouTube for each song. A result is ticked by itself only when the
   length, title and artist all match and it is not a live take or a cover.
   The others say "Check": tap one to choose the right video.
3. Downloads the AAC audio as YouTube serves it, without converting it.
4. Adds album, year, track number, genre and cover from Apple's public search.

Songs already saved are skipped, so it is safe to run a playlist again. If
YouTube asks for a bot check, the app stops and keeps the rest for later. It
does not work around the check.

## Build

```
flutter build apk --release
flutter test                                    # needs ffmpeg on the PATH
flutter test integration_test                   # needs a phone or emulator
dart run tool/try_playlist.dart <link> 10 1     # try search and download on a PC
```

The release build is signed with the local debug key, which is fine for
installing it on your own phone.
