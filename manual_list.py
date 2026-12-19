"""
manual_list.py
──────────────
Lists the tracks that could not be restored automatically, so they can be
downloaded by hand.

A track is on the list when:
  - its download failed (for example an age-restricted video), or
  - no link was found, or
  - the link found is doubtful (length or title differs from the original), or
  - with --include-pending: it has a good link but is not downloaded yet

Reads   output/links.csv, output/missing_tracks.csv, output/download_log.csv
        output/rejected_links.csv    optional: links that turned out to be the wrong
                                     song (Artist, Title, Album, URL); not offered again
Writes  output/manual_download.csv   one row per track, most-loved first
        output/manual_download.txt   the same list, easier to read
        output/manual_links.txt      the links only, one per line (paste into MediaHuman)
        output/pending_links.txt     only the good links not downloaded yet (--include-pending)

For each track it gives the problem, the doubtful or blocked link (if any),
a ready-made YouTube search link, and the exact file path the track should
be saved to so it sits with the automatically restored ones.

Usage:
  python manual_list.py
  python manual_list.py --dest "E:\\Music"
  python manual_list.py --include-pending   # when download.py will not be run again
"""
import argparse
import csv
import os
import re
import sys
from urllib.parse import quote_plus

from download import clean, target_path

FIELDS = ["Rating", "Plays", "Artist", "Title", "Album", "Year", "Track", "Minutes",
          "Problem", "Link Tried", "Video Title", "Video Minutes", "Search", "Save As"]

PENDING = "Not downloaded yet (good link)"


def key(r):
    return (r["Artist"], r["Title"], r["Album"])


_artist_files = {}


def saved_under_real_title(save_as, m):
    """True when a library track with a placeholder title ("Track 05") was saved by
    hand under its real title in the same album folder: "05 - Real Title.mp3"."""
    track = str(m.get("Track") or "").strip()
    if not track.isdigit() or not re.fullmatch(r"(track|pista)\s*\d+", m["Title"].strip(), re.I):
        return False
    folder = os.path.dirname(save_as)
    prefix = f"{int(track):02d} - "
    return os.path.isdir(folder) and any(f.startswith(prefix) and f.lower().endswith(".mp3") for f in os.listdir(folder))


def filed_in_an_album(dest, m):
    """True when a track with no album in the library was saved by hand inside one of
    the artist's album folders, e.g. "Artist\\2012 - Album\\05 - Title (English).mp3".
    The file name must start with the library title, followed by a non-letter
    (so "Song" does not match "Song2020")."""
    if m.get("Album"):
        return False
    artist_dir = os.path.join(dest, clean(m.get("Album Artist") or m["Artist"], "Unknown Artist"))
    if artist_dir not in _artist_files:
        names = []
        for root, _dirs, files in os.walk(artist_dir):
            names += [re.sub(r"^\d+\s*-\s*", "", os.path.splitext(f)[0]).casefold() for f in files if f.lower().endswith(".mp3")]
        _artist_files[artist_dir] = names
    title = clean(m["Title"]).casefold()
    return bool(title) and any(n.startswith(title) and not n[len(title):len(title) + 1].isalnum()
                               for n in _artist_files[artist_dir])


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--links", default=os.path.join("output", "links.csv"))
    ap.add_argument("--missing", default=os.path.join("output", "missing_tracks.csv"))
    ap.add_argument("--log", default=os.path.join("output", "download_log.csv"))
    ap.add_argument("--rejected", default=os.path.join("output", "rejected_links.csv"))
    ap.add_argument("--dest", default=os.path.join(os.path.expanduser("~"), "Music"))
    ap.add_argument("--out-dir", default="output")
    ap.add_argument("--include-pending", action="store_true",
                    help="also list tracks with a good link that were not downloaded yet")
    args = ap.parse_args()

    for p in (args.links, args.missing):
        if not os.path.exists(p):
            sys.exit(f"ERROR: {p} not found. Run find_missing.py and get_links.py first.")

    with open(args.missing, newline="", encoding="utf-8-sig") as f:
        meta = {}
        for r in csv.DictReader(f):
            meta.setdefault(key(r), r)

    # Last logged status per track: a later success cancels an earlier failure.
    failures = {}
    if os.path.exists(args.log):
        with open(args.log, newline="", encoding="utf-8-sig") as f:
            for r in csv.DictReader(f):
                if r["Status"] == "FAILED":
                    failures[key(r)] = r["Error"]
                else:
                    failures.pop(key(r), None)

    # Links already checked by ear or by name and found to be the wrong song.
    rejected = set()
    if os.path.exists(args.rejected):
        with open(args.rejected, newline="", encoding="utf-8-sig") as f:
            rejected = {key(r) + (r["URL"],) for r in csv.DictReader(f)}

    rows = []
    with open(args.links, newline="", encoding="utf-8-sig") as f:
        for link in csv.DictReader(f):
            k = key(link)
            m = meta.get(k) or {"Artist": link["Artist"], "Title": link["Title"], "Album": link["Album"],
                                "Album Artist": link["Artist"], "Year": "", "Track": "", "Genre": ""}
            save_as = target_path(args.dest, m)
            if os.path.exists(save_as) or filed_in_an_album(args.dest, m) or saved_under_real_title(save_as, m):
                continue  # already restored, by the script or by hand

            if link["Match"] in ("good", "close"):
                err = failures.get(k, "")
                if not err or "not a bot" in err:
                    # never tried, or YouTube was blocking: nothing wrong with the link
                    if not args.include_pending:
                        continue
                    problem = PENDING
                elif "confirm your age" in err:
                    problem = "Age-restricted video (needs a signed-in account)"
                elif "unavailable" in err.lower() or "private" in err.lower():
                    problem = "Video unavailable or private"
                else:
                    problem = "Download failed: " + err[:80]
            elif link["Match"] == "NOT FOUND":
                problem = "No result found"
            elif "length" in link["Match"]:
                problem = "Doubtful match: length differs from the original"
            elif "title" in link["Match"]:
                problem = "Doubtful match: title differs from the original"
            else:
                problem = link["Match"]

            if k + (link["URL"],) in rejected:
                problem = "Link was the wrong song"
                link = {**link, "URL": "", "Video Title": "", "Video Minutes": ""}

            query = f"{link['Artist']} {link['Title']}".strip()
            rows.append({
                "Rating": link["Rating"], "Plays": link["Plays"],
                "Artist": link["Artist"], "Title": link["Title"], "Album": link["Album"],
                "Year": m.get("Year", ""), "Track": m.get("Track", ""), "Minutes": link["Minutes"],
                "Problem": problem,
                "Link Tried": link["URL"], "Video Title": link.get("Video Title", ""),
                "Video Minutes": link.get("Video Minutes", ""),
                "Search": "https://www.youtube.com/results?search_query=" + quote_plus(query),
                "Save As": save_as,
            })

    rows.sort(key=lambda r: (-int(r["Rating"] or 0), -int(r["Plays"] or 0), r["Artist"].lower(), r["Album"].lower()))

    os.makedirs(args.out_dir, exist_ok=True)
    csv_path = os.path.join(args.out_dir, "manual_download.csv")
    with open(csv_path, "w", newline="", encoding="utf-8-sig") as f:
        w = csv.DictWriter(f, fieldnames=FIELDS)
        w.writeheader()
        w.writerows(rows)

    txt_path = os.path.join(args.out_dir, "manual_download.txt")
    with open(txt_path, "w", encoding="utf-8") as f:
        f.write(f"Tracks to download by hand: {len(rows)}\n")
        f.write("Save each file at the path shown so it sits with the restored ones.\n")
        for r in rows:
            stars = "*" * int(r["Rating"] or 0)
            f.write(f"\n{r['Artist']} - {r['Title']}  [{r['Album'] or 'no album'}]  "
                    f"{r['Minutes']} min  {stars}  plays: {r['Plays']}\n")
            f.write(f"  Problem:  {r['Problem']}\n")
            if r["Link Tried"]:
                f.write(f"  Tried:    {r['Link Tried']}  ({r['Video Title'][:60]}, {r['Video Minutes']} min)\n")
            f.write(f"  Search:   {r['Search']}\n")
            f.write(f"  Save as:  {r['Save As']}\n")

    # Plain URL list to paste into MediaHuman: one link per line, no duplicates.
    links_path = os.path.join(args.out_dir, "manual_links.txt")
    seen = set()
    with open(links_path, "w", encoding="utf-8") as f:
        for r in rows:
            if r["Link Tried"] and r["Link Tried"] not in seen:
                seen.add(r["Link Tried"])
                f.write(r["Link Tried"] + "\n")

    if args.include_pending:
        pending = list(dict.fromkeys(r["Link Tried"] for r in rows if r["Problem"] == PENDING and r["Link Tried"]))
        pending_path = os.path.join(args.out_dir, "pending_links.txt")
        with open(pending_path, "w", encoding="utf-8") as f:
            f.writelines(u + "\n" for u in pending)
        print(f"Wrote {pending_path}  ({len(pending)} links)")

    counts = {}
    for r in rows:
        counts[r["Problem"].split(":")[0]] = counts.get(r["Problem"].split(":")[0], 0) + 1
    print(f"Tracks to download by hand: {len(rows)}")
    for k in sorted(counts, key=counts.get, reverse=True):
        print(f"{counts[k]:>6}  {k}")
    print(f"\nWrote {csv_path}\nWrote {txt_path}")
    print(f"Wrote {links_path}  ({len(seen)} links, {sum(1 for r in rows if not r['Link Tried'])} tracks have no link)")


if __name__ == "__main__":
    main()
