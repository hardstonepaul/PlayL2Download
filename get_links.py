"""
get_links.py
────────────
Finds a YouTube link for each missing track listed by find_missing.py.

Reads   output/missing_tracks.csv
Writes  output/links.csv   track, chosen link, and how well the length matches
        output/links.txt   confident URLs, one per line (paste into MediaHuman)
        output/links_to_check.txt   tracks not found or with a doubtful match

For every track it searches YouTube for "Artist - Title" and looks at the
first few results. Among those whose length matches the original track it
prefers official uploads ("Artist - Topic" and the artist's own channel),
because they come from the label's master instead of a fan's re-rip. YouTube
serves every video at the same bit rates, so the uploader's source is what
decides the quality. Nothing is downloaded. Re-running continues where the
last run stopped.

Usage:
  python get_links.py                    # missing tracks rated 4 stars and up
  python get_links.py --min-rating 3     # include 3-star tracks
  python get_links.py --min-rating 0 --min-plays 5
  python get_links.py --limit 20         # only the first 20, as a test
  python get_links.py --refresh          # search again, replacing old links

Requires:  pip install yt-dlp
"""
import argparse
import csv
import os
import re
import sys
import time
import unicodedata

try:
    import yt_dlp
except ImportError:
    sys.exit("ERROR: yt-dlp is not installed. Run:  pip install yt-dlp")

FIELDS = ["Rating", "Plays", "Artist", "Title", "Album", "Minutes",
          "URL", "Video Title", "Channel", "Source", "Video Minutes", "Match"]

# Words that mark a video as something other than the original recording.
# Only counted against a result when the track's own title lacks the word.
OFF_WORDS = ("cover", "karaoke", "reaction", "tutorial", "lesson", "instrumental",
             "remix", "8d", "slowed", "nightcore", "tribute")


def track_key(row):
    return (row["Artist"], row["Title"], row["Album"])


def norm(text):
    text = unicodedata.normalize("NFKD", text or "")
    text = "".join(c for c in text if not unicodedata.combining(c)).lower()
    return re.sub(r"[^a-z0-9]+", " ", text).strip()


def source_kind(entry, artist):
    """Classify the uploader: 'topic', 'official' or 'other'."""
    channel = entry.get("channel") or entry.get("uploader") or ""
    if channel.endswith(" - Topic"):
        return "topic"
    c, a = norm(channel), norm(artist)
    if "vevo" in c.replace(" ", ""):
        return "official"
    if a and len(a) >= 3 and (c == a or c.startswith(a + " ") or c.endswith(" " + a)):
        return "official"
    if entry.get("channel_is_verified") and a and a in c:
        return "official"
    return "other"


def match_label(want_seconds, got_seconds):
    if not want_seconds or not got_seconds:
        return "unknown length"
    diff = abs(got_seconds - want_seconds)
    if diff <= max(5, want_seconds * 0.03):
        return "good"
    if diff <= max(20, want_seconds * 0.10):
        return "close"
    return "CHECK: length differs"


def search(ydl, query, want_seconds, n_results, artist, title):
    """Pick the best search result: right length first, then official source."""
    info = ydl.extract_info(f"ytsearch{n_results}:{query}", download=False)
    entries = [e for e in (info or {}).get("entries") or [] if e]
    if not entries:
        return None
    if not want_seconds:
        return entries[0]
    with_len = [e for e in entries if e.get("duration")]
    if not with_len:
        return entries[0]

    title_words = norm(title).split()

    def rank(pos_entry):
        pos, e = pos_entry
        label = match_label(want_seconds, e["duration"])
        length_rank = {"good": 0, "close": 1}.get(label, 2)
        source_rank = {"topic": 0, "official": 1, "other": 2}[source_kind(e, artist)]
        video_words = norm(e.get("title")).split()
        off = any(w in video_words and w not in title_words for w in OFF_WORDS)
        wrong_title = not title_matches(title, e.get("title"))
        # length class, right song, not a cover/remix, source, closeness, YouTube's order
        return (length_rank, wrong_title, off, source_rank, abs(e["duration"] - want_seconds), pos)

    return min(enumerate(with_len), key=rank)[1]


def title_matches(track_title, video_title):
    """True when most words of the track title appear in the video title.

    Guards against a same-length but different song. Titles with no Latin
    letters or digits cannot be compared this way and are let through.
    """
    words = [w for w in norm(track_title).split() if not w.isdigit()]
    if not words:
        return True
    video_words = set(norm(video_title).split())
    found = sum(1 for w in words if w in video_words)
    return found / len(words) >= 0.6


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--missing", default=os.path.join("output", "missing_tracks.csv"))
    ap.add_argument("--out-dir", default="output")
    ap.add_argument("--min-rating", type=int, default=4, help="minimum stars (0-5), default 4")
    ap.add_argument("--min-plays", type=int, default=0, help="minimum play count, default 0")
    ap.add_argument("--limit", type=int, default=0, help="stop after this many new searches")
    ap.add_argument("--results", type=int, default=5, help="search results to compare per track")
    ap.add_argument("--delay", type=float, default=1.0, help="seconds to wait between searches")
    ap.add_argument("--refresh", action="store_true",
                    help="search again for tracks matching the filter, replacing their links")
    args = ap.parse_args()

    if not os.path.exists(args.missing):
        sys.exit(f"ERROR: {args.missing} not found. Run find_missing.py first.")

    with open(args.missing, newline="", encoding="utf-8-sig") as f:
        wanted = [r for r in csv.DictReader(f)
                  if int(r["Rating"] or 0) >= args.min_rating and int(r["Plays"] or 0) >= args.min_plays]

    links_csv = os.path.join(args.out_dir, "links.csv")
    links_txt = os.path.join(args.out_dir, "links.txt")

    done = {}
    if os.path.exists(links_csv):
        with open(links_csv, newline="", encoding="utf-8-sig") as f:
            for r in csv.DictReader(f):
                done[track_key(r)] = r

    if args.refresh:
        for r in wanted:
            done.pop(track_key(r), None)

    todo = [r for r in wanted if track_key(r) not in done]
    if args.limit:
        todo = todo[:args.limit]
    print(f"{len(wanted)} tracks match the filter, {len(wanted) - len(todo)} already have a link or are "
          f"outside --limit, searching {len(todo)} now.", flush=True)

    opts = {"quiet": True, "no_warnings": True, "extract_flat": True, "skip_download": True}
    # Rewrite the file with the rows being kept, then append new results as they come.
    with yt_dlp.YoutubeDL(opts) as ydl, open(links_csv, "w", newline="", encoding="utf-8-sig") as f:
        w = csv.DictWriter(f, fieldnames=FIELDS, restval="", extrasaction="ignore")
        w.writeheader()
        w.writerows(done.values())
        f.flush()
        for i, r in enumerate(todo, 1):
            query = f"{r['Artist']} - {r['Title']}".strip(" -")
            want = float(r["Minutes"] or 0) * 60
            row = {k: r.get(k, "") for k in FIELDS[:6]}
            try:
                hit = search(ydl, query, want, args.results, r["Artist"], r["Title"])
            except Exception as exc:  # network hiccup, blocked search, etc.
                print(f"[{i}/{len(todo)}] FAILED  {query}  ({str(exc)[:80]})", flush=True)
                time.sleep(args.delay * 3)
                continue  # not written, so the next run retries it
            if hit is None:
                row.update({"URL": "", "Match": "NOT FOUND"})
            else:
                dur = hit.get("duration") or 0
                url = hit.get("url") or ""
                if not url.startswith("http"):
                    url = f"https://www.youtube.com/watch?v={hit.get('id')}"
                row.update({
                    "URL": url,
                    "Video Title": hit.get("title") or "",
                    "Channel": hit.get("channel") or hit.get("uploader") or "",
                    "Source": source_kind(hit, r["Artist"]),
                    "Video Minutes": round(dur / 60, 1) if dur else "",
                    "Match": match_label(want, dur),
                })
                if row["Match"] in ("good", "close") and not title_matches(r["Title"], hit.get("title")):
                    row["Match"] = "CHECK: title differs"
            w.writerow(row)
            f.flush()
            done[track_key(row)] = row
            print(f"[{i}/{len(todo)}] {row['Match']:<22} {query}", flush=True)
            time.sleep(args.delay)

    # links.txt holds only confident matches; doubtful ones need a human look.
    seen = set()
    with open(links_txt, "w", encoding="utf-8") as f:
        for r in done.values():
            if r.get("URL") and r["Match"] in ("good", "close") and r["URL"] not in seen:
                seen.add(r["URL"])
                f.write(r["URL"] + "\n")
    with open(os.path.join(args.out_dir, "links_to_check.txt"), "w", encoding="utf-8") as f:
        for r in done.values():
            if r["Match"] not in ("good", "close"):
                f.write(f"{r['Match']}: {r['Artist']} - {r['Title']}  [{r['Album']}]  {r.get('URL', '')}\n")

    labels = {}
    for r in done.values():
        labels[r["Match"]] = labels.get(r["Match"], 0) + 1
    print("\nLinks so far:")
    for k in sorted(labels):
        print(f"{labels[k]:>6}  {k}")
    print(f"\nWrote {links_csv}\nWrote {links_txt}")


if __name__ == "__main__":
    main()
