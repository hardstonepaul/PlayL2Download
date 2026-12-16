"""
add_covers.py
─────────────
Adds album covers to the restored MP3s, one album folder at a time:

  <dest>\\Artist Name\\1980 - Album Name\\01 - Song Name.mp3

For each album folder that has songs without a cover:
  1. Reuse a cover already there: cover.jpg / folder.jpg, or a cover embedded
     in another song of the same folder.
  2. Otherwise look the album up online (artist + album name only):
     the iTunes Search API first, then Deezer, then (only with --mb-contact)
     MusicBrainz + Cover Art Archive.
     A result is used only when both artist and album name match closely.
  3. Embed the cover in every song of the folder that has none (audio is
     copied, not re-encoded) and save it as cover.jpg in the folder.
  When the online match gives a year or genre and the song has none, those
  tags are filled in too. Existing tags are never overwritten.

"Unknown Album", _Duplicates, Restored, iTunes and Playlists folders are skipped. Songs changed in the last
few minutes are skipped, so it is safe to run while download.py is running.

Usage:
  python add_covers.py --dry-run          # only show what would be done
  python add_covers.py --limit 5          # first 5 album folders, as a test
  python add_covers.py                    # every folder
  python add_covers.py --offline          # only reuse covers already there
  python add_covers.py --artist "Midori"  # only this artist's folders
  python add_covers.py --mb-contact you@example.com   # also ask MusicBrainz
                                          # (it requires a real contact)

Writes output/covers_log.csv (what was done per folder) and
output/covers_missing.csv (folders still without a cover).
Requires ffmpeg and ffprobe on the PATH.
"""
import argparse
import csv
import difflib
import json
import os
import re
import subprocess
import sys
import time
import unicodedata
import urllib.parse
import urllib.request

USER_AGENT = "RestoreMusic-covers/1.0 (personal library restore script)"
SKIP_FOLDERS = {"_Duplicates", "Unknown Album", "Restored", "iTunes", "Playlists"}
RECENT_SECONDS = 300
COVER_NAMES = ("cover.jpg", "folder.jpg", "cover.png", "folder.png", "front.jpg")


# ── small helpers ────────────────────────────────────────────────────────────

def run(cmd):
    return subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8", errors="replace")


def probe(path):
    """(has_cover, tags dict) for an MP3."""
    r = run(["ffprobe", "-v", "error", "-show_entries", "stream=codec_type:format_tags",
             "-of", "json", path])
    try:
        data = json.loads(r.stdout or "{}")
    except json.JSONDecodeError:
        return False, {}
    has = any(s.get("codec_type") == "video" for s in data.get("streams", []))
    tags = {k.lower(): v for k, v in (data.get("format", {}).get("tags") or {}).items()}
    return has, tags


def norm(s):
    s = unicodedata.normalize("NFKD", s or "")
    s = "".join(ch for ch in s if not (unicodedata.combining(ch) and ord(ch) < 0x370))  # drop Latin accents
    s = unicodedata.normalize("NFKC", s).casefold()
    s = re.sub(r"[\(\[][^\)\]]*(remaster|deluxe|edition|version|bonus|expanded|anniversary|"
               r"reissue|explicit|disc|\bcd\b|\bep\b|single)[^\)\]]*[\)\]]", " ", s)
    s = re.sub(r"\s-\s*(ep|single)\s*$", " ", s)
    s = re.sub(r"^the\s+", "", s)
    s = re.sub(r"[^\w]+", " ", s)
    return s.strip()


def similar(a, b):
    a, b = norm(a), norm(b)
    if not a or not b:
        return 0.0
    if a == b:
        return 1.0
    return difflib.SequenceMatcher(None, a, b).ratio()


def artist_ok(want, got):
    a, b = norm(want), norm(got)
    return bool(a and b) and (similar(want, got) >= 0.8 or a in b or b in a)


def search_term(s):
    """Album name without bracketed extras like [Disc 2 of 2], for search queries."""
    return re.sub(r"\s*[\(\[][^\)\]]*[\)\]]", "", s).strip() or s


def has_cjk(s):
    return any("぀" <= ch <= "ヿ" or "一" <= ch <= "鿿" or "가" <= ch <= "힯"
               for ch in s)


class Web:
    """Polite HTTP: one request every `delay` seconds per host, backs off on 403/429."""

    def __init__(self, delay, user_agent=USER_AGENT):
        self.delay = delay
        self.user_agent = user_agent
        self.last = {}
        self.blocked = set()

    def get(self, url, binary=False):
        host = urllib.parse.urlparse(url).netloc
        if host in self.blocked:
            return None
        for attempt in range(2):
            wait = self.delay - (time.time() - self.last.get(host, 0))
            if wait > 0:
                time.sleep(wait)
            self.last[host] = time.time()
            req = urllib.request.Request(url, headers={"User-Agent": self.user_agent})
            try:
                with urllib.request.urlopen(req, timeout=30) as resp:
                    body = resp.read()
                return body if binary else json.loads(body.decode("utf-8", "replace"))
            except urllib.error.HTTPError as e:
                if e.code in (403, 429, 503) and attempt == 0:
                    print(f"    {host} said {e.code}, waiting 60 s")
                    time.sleep(60)
                    continue
                if e.code in (403, 429, 503):
                    print(f"    {host} keeps refusing; no more lookups there this run")
                    self.blocked.add(host)
                return None
            except Exception:
                return None
        return None


# ── online lookups ───────────────────────────────────────────────────────────

def itunes_lookup(web, artist, album, year):
    stores = ["US", "MX"] + (["JP", "TW", "CN"] if has_cjk(artist + album) else [])
    term = f"{artist} {search_term(album)}"
    for country in stores:
        q = urllib.parse.urlencode({"term": term, "entity": "album", "limit": 15, "country": country})
        data = web.get(f"https://itunes.apple.com/search?{q}")
        if not data:
            continue
        best = None
        for r in data.get("results", []):
            s = similar(album, r.get("collectionName", ""))
            if s < 0.9 or not artist_ok(artist, r.get("artistName", "")):
                continue
            if year and str(r.get("releaseDate", ""))[:4] == str(year):
                s += 0.05
            if not best or s > best[0]:
                best = (s, r)
        if best and best[1].get("artworkUrl100"):
            r = best[1]
            return {
                "image": r["artworkUrl100"].replace("100x100bb", "600x600bb"),
                "source": f"itunes-{country}",
                "match": f'{r.get("artistName")} - {r.get("collectionName")}',
                "year": str(r.get("releaseDate", ""))[:4],
                "genre": r.get("primaryGenreName", ""),
            }
    return None


def deezer_lookup(web, artist, album):
    q = urllib.parse.urlencode({"q": f'artist:"{artist}" album:"{search_term(album)}"', "limit": 15})
    data = web.get(f"https://api.deezer.com/search/album?{q}")
    if not data or not isinstance(data.get("data"), list):
        return None
    best = None
    for r in data["data"]:
        s = similar(album, r.get("title", ""))
        if s < 0.9 or not artist_ok(artist, (r.get("artist") or {}).get("name", "")):
            continue
        if r.get("cover_xl") and (not best or s > best[0]):
            best = (s, r)
    if not best:
        return None
    r = best[1]
    return {"image": r["cover_xl"], "source": "deezer",
            "match": f'{r["artist"]["name"]} - {r["title"]}', "year": "", "genre": ""}


def musicbrainz_lookup(web, artist, album):
    def quote(s):
        return '"' + s.replace('"', " ").replace("\\", " ") + '"'
    q = urllib.parse.urlencode({"query": f"release:{quote(album)} AND artist:{quote(artist)}",
                                "fmt": "json", "limit": 10})
    data = web.get(f"https://musicbrainz.org/ws/2/release/?{q}")
    if not data:
        return None
    for r in data.get("releases", []):
        credit = " ".join(c.get("name", "") for c in r.get("artist-credit", []) if isinstance(c, dict))
        if int(r.get("score", 0)) < 90 or similar(album, r.get("title", "")) < 0.9 or not artist_ok(artist, credit):
            continue
        img = web.get(f"https://coverartarchive.org/release/{r['id']}/front-500", binary=True)
        if img:
            return {"bytes": img, "source": "musicbrainz", "match": f'{credit} - {r.get("title")}',
                    "year": str(r.get("date", ""))[:4], "genre": ""}
    return None


# ── per-folder work ──────────────────────────────────────────────────────────

def album_folders(dest, only_artist):
    for artist in sorted(os.listdir(dest)):
        if artist in SKIP_FOLDERS:
            continue
        if only_artist and norm(artist) != norm(only_artist):
            continue
        apath = os.path.join(dest, artist)
        if not os.path.isdir(apath):
            continue
        for album in sorted(os.listdir(apath)):
            folder = os.path.join(apath, album)
            if album not in SKIP_FOLDERS and os.path.isdir(folder):
                yield artist, album, folder


def extract_cover(song, out_jpg):
    r = run(["ffmpeg", "-y", "-loglevel", "error", "-i", song, "-an", "-frames:v", "1", out_jpg])
    return r.returncode == 0 and os.path.exists(out_jpg) and os.path.getsize(out_jpg) > 1000


def embed(song, cover, extra_tags):
    part = song + ".part.mp3"
    cmd = ["ffmpeg", "-y", "-loglevel", "error", "-i", song, "-i", cover,
           "-map", "0:a", "-map", "1:0", "-c", "copy", "-id3v2_version", "3",
           "-metadata:s:v", "title=Album cover", "-metadata:s:v", "comment=Cover (front)",
           "-disposition:v", "attached_pic"]
    for k, v in extra_tags.items():
        cmd += ["-metadata", f"{k}={v}"]
    cmd.append(part)
    r = run(cmd)
    if r.returncode != 0 or not os.path.exists(part) or os.path.getsize(part) < os.path.getsize(song) * 0.9:
        if os.path.exists(part):
            os.remove(part)
        return (r.stderr or "ffmpeg failed").strip()[-150:]
    os.replace(part, song)
    return None


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--dest", default=os.path.join(os.path.expanduser("~"), "Music"))
    ap.add_argument("--out-dir", default="output")
    ap.add_argument("--dry-run", action="store_true", help="show what would be done, change nothing")
    ap.add_argument("--offline", action="store_true", help="only reuse covers already in the folder")
    ap.add_argument("--limit", type=int, default=0, help="stop after this many folders needing work")
    ap.add_argument("--artist", help="only this artist folder")
    ap.add_argument("--delay", type=float, default=3.0, help="seconds between requests to one site")
    ap.add_argument("--mb-contact", help="your e-mail or website; enables MusicBrainz lookups")
    args = ap.parse_args()

    os.makedirs(args.out_dir, exist_ok=True)
    web = Web(args.delay)
    mb_web = Web(max(args.delay, 1.5), f"RestoreMusic-covers/1.0 ( {args.mb_contact} )") if args.mb_contact else None
    log_rows, missing_rows = [], []
    counts = {"folders": 0, "songs": 0, "reused": 0, "online": 0, "none": 0, "errors": 0}
    now = time.time()

    for artist, album, folder in album_folders(args.dest, args.artist):
        songs = sorted(os.path.join(folder, f) for f in os.listdir(folder)
                       if f.lower().endswith(".mp3") and not f.endswith(".part.mp3"))
        songs = [s for s in songs if now - os.path.getmtime(s) > RECENT_SECONDS]
        if not songs:
            continue
        info = {s: probe(s) for s in songs}
        need = [s for s in songs if not info[s][0]]
        if not need:
            continue
        if args.limit and counts["folders"] >= args.limit:
            break
        counts["folders"] += 1
        tags = info[need[0]][1]
        want_artist = tags.get("album_artist") or tags.get("artist") or artist
        want_album = tags.get("album") or re.sub(r"^\d{4} - ", "", album)
        year = (tags.get("date") or "")[:4]
        label = f"{artist}\\{album}"

        cover = os.path.join(folder, "cover.jpg")
        found, source, match, extra = None, "", "", {}
        existing = next((os.path.join(folder, n) for n in COVER_NAMES
                         if os.path.exists(os.path.join(folder, n))), None)
        donor = next((s for s in songs if info[s][0]), None)
        if existing:
            found, source = existing, "folder image"
        elif donor:
            source = "other song"
            if args.dry_run or extract_cover(donor, cover):
                found = cover
        elif not args.offline:
            hit = (itunes_lookup(web, want_artist, want_album, year) or deezer_lookup(web, want_artist, want_album)
                   or (mb_web and musicbrainz_lookup(mb_web, want_artist, want_album)))
            if hit:
                source, match = hit["source"], hit["match"]
                img = hit.get("bytes") or (None if args.dry_run else web.get(hit["image"], binary=True))
                if args.dry_run:
                    found = cover
                elif img and len(img) > 1000:
                    with open(cover, "wb") as fh:
                        fh.write(img)
                    found = cover
                for k in ("year", "genre"):
                    if hit.get(k):
                        extra[k] = hit[k]

        if not found:
            counts["none"] += 1
            print(f"  --  {label}  (no cover found)")
            missing_rows.append({"folder": label, "artist": want_artist, "album": want_album,
                                 "songs without cover": len(need)})
            continue

        kind = "reused" if source in ("folder image", "other song") else "online"
        counts[kind] += 1
        print(f"  ok  {label}  [{source}{': ' + match if match else ''}]  {len(need)} song(s)")
        done, errors = 0, []
        for s in need:
            fill = {}
            if "year" in extra and not info[s][1].get("date"):
                fill["date"] = extra["year"]
            if "genre" in extra and not info[s][1].get("genre"):
                fill["genre"] = extra["genre"]
            if args.dry_run:
                done += 1
                continue
            err = embed(s, found, fill)
            if err:
                errors.append(f"{os.path.basename(s)}: {err}")
            else:
                done += 1
        counts["songs"] += done
        counts["errors"] += len(errors)
        for e in errors:
            print(f"      error  {e}")
        log_rows.append({"folder": label, "source": source, "match": match,
                         "songs updated": done, "errors": " | ".join(errors)})

    def write(name, rows, fields):
        with open(os.path.join(args.out_dir, name), "w", newline="", encoding="utf-8-sig") as fh:
            w = csv.DictWriter(fh, fieldnames=fields)
            w.writeheader()
            w.writerows(rows)

    if not args.dry_run:
        write("covers_log.csv", log_rows, ["folder", "source", "match", "songs updated", "errors"])
        write("covers_missing.csv", missing_rows, ["folder", "artist", "album", "songs without cover"])
    print()
    print(f"{'Dry run: ' if args.dry_run else ''}{counts['folders']} album folders needed covers: "
          f"{counts['reused']} reused a cover already there, {counts['online']} found online, "
          f"{counts['none']} not found. {counts['songs']} songs {'would get' if args.dry_run else 'got'} "
          f"a cover, {counts['errors']} errors.")


if __name__ == "__main__":
    main()
