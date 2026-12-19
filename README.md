# PlayL2Download

Download play list of music.

Tools for rebuilding a music collection from an iTunes library export
(`iTunes Music Library.xml` / `Library.xml`): find out which tracks are no
longer on disk, list them by priority, and get them back.

## Files

| File | What it does |
|---|---|
| `find_missing.py` | Compares the library XML with the audio files still on disk and lists what is missing, most-loved first |
| `get_links.py` | Searches YouTube for each missing track and saves the best-matching link |
| `download.py` | Downloads those links as MP3 into `Artist\Year - Album\NN - Song.mp3`, tagged from the library |
| `manual_list.py` | Lists the tracks that could not be restored automatically, with the problem, a search link and the path to save each one to |
| `split_xml.py` | Splits a large library XML into ~30 MB chunks |
| `extract_links.py` | Turns one chunk into a plain `Artist - Title  [Album]` list |

The library XML and everything in `output/` and `chunks/` are personal data
and are ignored by git. Do not commit them.

## Setup

Copy your iTunes XML file into this folder:

```
C:\Users\Paul\Documents\code\RestoreMusic\
```

Python 3 is required. No extra packages are needed.

## Option A — List what is missing (recommended)

```
cd C:\Users\Paul\Documents\code\RestoreMusic
python find_missing.py
```

By default it reads `Library.xml` and scans `C:\Users\<you>\Music`. To use
other locations:

```
python find_missing.py --library "iTunes Music Library.xml" --music-dir "D:\Music"
```

It creates an `output` folder with:

- `missing_tracks.csv` — one row per missing track, sorted by rating, then play count
- `missing_albums.csv` — the same tracks grouped by album, sorted by priority
- `summary.txt` — the totals

A track counts as "on disk" only when a file with the same name and the same
size exists. Tracks with a similarly named file of a different size stay in
the missing list, with the file shown in the `Note` column.

### Then: find links

`get_links.py` and `download.py` need `yt-dlp`, installed in a local
virtual environment, and `ffmpeg` on the PATH:

```
python -m venv .venv
.venv\Scripts\python.exe -m pip install yt-dlp
```

```
.venv\Scripts\python.exe get_links.py                 # missing tracks rated 4-5 stars
.venv\Scripts\python.exe get_links.py --min-rating 3  # include 3-star tracks
```

It searches YouTube for `Artist - Title`. Among the results whose length and
title match the original track it prefers official uploads (`Artist - Topic`
and the artist's own channel), since YouTube serves every video at the same
bit rates and the uploader's source is what decides the quality. Use
`--refresh` to search again and replace earlier links. Nothing is downloaded.
It writes to `output`:

- `links.csv` — every track with its link, video title, channel and match label
- `links.txt` — the confident URLs only, one per line
- `links_to_check.txt` — tracks not found or with a doubtful match

Re-running skips tracks that already have a link.

### Then: download into the library layout

```
.venv\Scripts\python.exe download.py --dry-run   # show where each file would go
.venv\Scripts\python.exe download.py --limit 3   # small test
.venv\Scripts\python.exe download.py             # everything with a confident match
```

Files go to `C:\Users\<you>\Music` (change with `--dest`) as:

```
Artist Name\1980 - Album Name\01 - Song Name.mp3
```

Artist, album, year, track number and genre come from the iTunes library and
are also written into the MP3 tags.

| Case | Result |
|---|---|
| No year | `Album Name` without the year prefix |
| No track number | `Song Name.mp3` without the number prefix |
| No album | folder named `Unknown Album` |
| `/` `\` `:` in a name | replaced with `-` |
| `?` `*` `"` `<` `>` `\|` in a name | removed |
| Compilations | filed under the album artist |

Files that already exist are skipped, so it is safe to re-run. Results are
logged to `output\download_log.csv`.

### Then: list what is left for a manual download

```
.venv\Scripts\python.exe manual_list.py
```

It writes to `output`:

- `manual_download.csv` / `manual_download.txt` — each track that was not restored, with the problem, the link tried, a search link and the path to save it to
- `manual_links.txt` — the links only, one per line, ready to paste into MediaHuman

Most of those links are doubtful matches (length or title differs from the
original), so check each one before keeping the file.

## Option B — Step by step by chunks (original workflow)

### Step 1 — Copy your iTunes XML here

Put your `iTunes Music Library.xml` file in this folder. If your file has a
different name (for example `Library.xml`), edit `INPUT_FILE` at the top of
`split_xml.py`.

### Step 2 — Split the XML

Open Command Prompt, go to this folder and run:

```
cd C:\Users\Paul\Documents\code\RestoreMusic
python split_xml.py
```

This creates a `chunks` folder with files like:

```
chunk_001.xml  (~30 MB)
chunk_002.xml  (~30 MB)
...
```

### Step 3 — Extract song names from a chunk

Edit `extract_links.py` and change `CHUNK_FILE` to the chunk you want:

```python
CHUNK_FILE = "chunks/chunk_001.xml"
```

Then run:

```
python extract_links.py
```

This creates `songs_list.txt` with lines like:

```
Pink Floyd - Comfortably Numb  [The Wall]
Radiohead - Karma Police  [OK Computer]
```

### Step 4 — Get links from Claude

Open a chat with Claude, paste the contents of `songs_list.txt` and say:

> For each song, give me the best YouTube or SoundCloud link to download it

Claude will return a list of URLs.

### Step 5 — Download with MediaHuman

Copy the URLs into MediaHuman YouTube to MP3 Converter and download.

Repeat steps 3–5 for each chunk until all songs are recovered.

## Phone app

`app/` holds an Android app (Flutter) that does the same for a pasted playlist link.
See [app/README.md](app/README.md).
