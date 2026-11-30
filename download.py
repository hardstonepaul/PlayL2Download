"""
download.py
───────────
Downloads the links found by get_links.py as MP3 and files them like the
original library:

  <dest>\\Artist Name\\1980 - Album Name\\01 - Song Name.mp3

Artist, album, year, track number and genre come from the iTunes library
(output/missing_tracks.csv), not from YouTube, and are also written into
the MP3 tags.

Naming rules:
  no year           ->  "Album Name"            (no year prefix)
  no track number   ->  "Song Name.mp3"         (no number prefix)
  no album          ->  "Unknown Album"
  / \\ :             ->  "-"        ? * " < > |  ->  removed
  compilations      ->  filed under the album artist

Usage:
  python download.py --dry-run          # only show where each file would go
  python download.py --limit 3          # download the first 3 as a test
  python download.py                    # download every confident match
  python download.py --include-check    # also the "CHECK" matches
  python download.py --dest "E:\\Music"

Tracks whose file already exists are skipped, so it is safe to re-run.
Requires yt-dlp (pip install yt-dlp) and ffmpeg on the PATH.
"""
import argparse
import csv
import os
import re
import shutil
import subprocess
import sys
import time

AUDIO_QUALITY = "0"   # LAME VBR quality: 0 = highest (~245 kbps), 2 = ~190 kbps


def clean(name, fallback=""):
    """Make a string safe to use as a Windows file or folder name."""
    name = (name or "").strip()
    name = re.sub(r'[/\\:]', "-", name)
    name = re.sub(r'[?*"<>|]', "", name)
    name = re.sub(r"[\x00-\x1f]", "", name)
    name = re.sub(r"\s+", " ", name).strip(" .")
    return name[:120].rstrip(" .") or fallback


def strip_track_prefix(title, track):
    """'08 - Un millon' with track 8 -> 'Un millon' (avoid a doubled number)."""
    if not track:
        return title
    m = re.match(r"^\s*0*(\d{1,3})\s*[-.–_)]+\s*(.+)$", title)
    if m and int(m.group(1)) == track:
        return m.group(2)
    return title


def target_path(dest, meta):
    artist = clean(meta["Album Artist"] or meta["Artist"], "Unknown Artist")
    album = clean(meta["Album"], "Unknown Album")
    year = str(meta["Year"] or "").strip()
    folder = f"{year} - {album}" if year and meta["Album"] else album
    track = int(meta["Track"]) if str(meta["Track"] or "").isdigit() else 0
    title = clean(strip_track_prefix(meta["Title"], track), "Unknown Title")
    fname = f"{track:02d} - {title}.mp3" if track else f"{title}.mp3"
    return os.path.join(dest, artist, folder, fname)


def load_rows(links_csv, missing_csv, include_check):
    with open(missing_csv, newline="", encoding="utf-8-sig") as f:
        meta = {}
        for r in csv.DictReader(f):
            meta.setdefault((r["Artist"], r["Title"], r["Album"]), r)
    rows = []
    with open(links_csv, newline="", encoding="utf-8-sig") as f:
        for r in csv.DictReader(f):
            if not r["URL"]:
                continue
            if r["Match"] not in ("good", "close") and not include_check:
                continue
            m = meta.get((r["Artist"], r["Title"], r["Album"]))
            if m is None:
                m = {"Artist": r["Artist"], "Title": r["Title"], "Album": r["Album"],
                     "Album Artist": r["Artist"], "Year": "", "Track": "", "Genre": ""}
            rows.append((r, m))
    return rows


def fetch_audio(ydl, url, tmp_dir):
    info = ydl.extract_info(url, download=True)
    path = ydl.prepare_filename(info)
    if not os.path.exists(path):  # extension can differ from the template guess
        stem = os.path.splitext(os.path.basename(path))[0]
        hits = [f for f in os.listdir(tmp_dir) if f.startswith(stem + ".")]
        if not hits:
            raise RuntimeError("download finished but no file was produced")
        path = os.path.join(tmp_dir, hits[0])
    return path


def to_mp3(src, dst, meta, url):
    track = str(meta["Track"] or "").strip()
    tags = {
        "title": strip_track_prefix(meta["Title"], int(track) if track.isdigit() else 0),
        "artist": meta["Artist"],
        "album_artist": meta["Album Artist"] or meta["Artist"],
        "album": meta["Album"],
        "date": str(meta["Year"] or ""),
        "track": track,
        "genre": meta["Genre"],
        "comment": f"Restored from {url}",
    }
    cmd = ["ffmpeg", "-y", "-loglevel", "error", "-i", src, "-vn",
           "-c:a", "libmp3lame", "-q:a", AUDIO_QUALITY, "-id3v2_version", "3"]
    for k, v in tags.items():
        if v:
            cmd += ["-metadata", f"{k}={v}"]
    part = dst + ".part.mp3"
    cmd.append(part)
    res = subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8", errors="replace")
    if res.returncode != 0:
        if os.path.exists(part):
            os.remove(part)
        raise RuntimeError("ffmpeg: " + (res.stderr or "").strip()[-200:])
    os.replace(part, dst)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--links", default=os.path.join("output", "links.csv"))
    ap.add_argument("--missing", default=os.path.join("output", "missing_tracks.csv"))
    ap.add_argument("--dest", default=os.path.join(os.path.expanduser("~"), "Music", "Restored"))
    ap.add_argument("--out-dir", default="output")
    ap.add_argument("--dry-run", action="store_true", help="show target paths, download nothing")
    ap.add_argument("--include-check", action="store_true", help="also download doubtful matches")
    ap.add_argument("--limit", type=int, default=0, help="stop after this many downloads")
    ap.add_argument("--delay", type=float, default=2.0, help="seconds to wait between downloads")
    args = ap.parse_args()

    for p in (args.links, args.missing):
        if not os.path.exists(p):
            sys.exit(f"ERROR: {p} not found. Run find_missing.py and get_links.py first.")

    rows = load_rows(args.links, args.missing, args.include_check)

    # Two tracks can map to the same path (duplicates in the library): keep the first.
    plan, seen = [], set()
    for link, meta in rows:
        path = target_path(args.dest, meta)
        if path.lower() in seen:
            continue
        seen.add(path.lower())
        plan.append((link, meta, path))

    todo = [p for p in plan if not os.path.exists(p[2])]
    print(f"{len(plan)} tracks planned, {len(plan) - len(todo)} already downloaded, {len(todo)} to go.")
    print(f"Destination: {args.dest}\n", flush=True)
    if args.limit:
        todo = todo[:args.limit]

    if args.dry_run:
        for _link, _meta, path in todo:
            print(os.path.relpath(path, args.dest))
        print(f"\nDry run: nothing downloaded. {len(todo)} files would be created.")
        return

    if not shutil.which("ffmpeg"):
        sys.exit("ERROR: ffmpeg was not found on the PATH.")
    try:
        import yt_dlp
    except ImportError:
        sys.exit("ERROR: yt-dlp is not installed. Run:  pip install yt-dlp")

    tmp_dir = os.path.join(args.dest, ".tmp")
    os.makedirs(tmp_dir, exist_ok=True)
    os.makedirs(args.out_dir, exist_ok=True)
    log_path = os.path.join(args.out_dir, "download_log.csv")
    new_log = not os.path.exists(log_path)

    opts = {"quiet": True, "no_warnings": True, "noprogress": True, "noplaylist": True,
            "format": "bestaudio/best",
            "outtmpl": os.path.join(tmp_dir, "%(id)s.%(ext)s"), "retries": 3}
    ok = failed = 0
    with yt_dlp.YoutubeDL(opts) as ydl, open(log_path, "a", newline="", encoding="utf-8-sig") as lf:
        log = csv.writer(lf)
        if new_log:
            log.writerow(["Status", "Artist", "Title", "Album", "URL", "File", "Error"])
        for i, (link, meta, path) in enumerate(todo, 1):
            label = f"{meta['Artist']} - {meta['Title']}"
            src = None
            try:
                os.makedirs(os.path.dirname(path), exist_ok=True)
                src = fetch_audio(ydl, link["URL"], tmp_dir)
                to_mp3(src, path, meta, link["URL"])
                ok += 1
                log.writerow(["ok", meta["Artist"], meta["Title"], meta["Album"], link["URL"], path, ""])
                print(f"[{i}/{len(todo)}] ok      {os.path.relpath(path, args.dest)}", flush=True)
            except Exception as exc:
                failed += 1
                log.writerow(["FAILED", meta["Artist"], meta["Title"], meta["Album"], link["URL"], "", str(exc)[:300]])
                print(f"[{i}/{len(todo)}] FAILED  {label}  ({str(exc)[:100]})", flush=True)
            finally:
                if src and os.path.exists(src):
                    os.remove(src)
                lf.flush()
            time.sleep(args.delay)

    try:
        os.rmdir(tmp_dir)
    except OSError:
        pass
    print(f"\nDone: {ok} downloaded, {failed} failed. Log: {log_path}")
    if failed:
        print("Re-run the same command to retry the failed ones.")


if __name__ == "__main__":
    main()
