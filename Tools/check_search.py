"""Read-only availability audit for the first 50 songs. Never fetch any audio, store lyrics or claim audio identity."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import json
import re
import time
import urllib.parse
import urllib.request

ROOT = Path(__file__).resolve().parents[1]
LISTS = json.loads((ROOT / "Luno/Playlists.json").read_text(encoding="utf-8"))["lists"]
SAMPLE = LISTS[0]["tracks"][:50]

def key(text):
    return " ".join(re.findall(r"[^\W_]+", text.casefold().replace("ё", "е").replace("’", "'").replace("'", "")))

def artists(value):
    value = value.lower().replace("ё","е").replace("’","'")
    return sorted(" ".join(s.split()) for s in re.split(
        r"\s+(?:&|×|feat\.?|ft\.?|featuring)\s+|;\s*|,\s+", value) if s.strip())

def compatible(song, title, artist, duration):
    return (key(title) == key(song["title"]) and artists(artist) == artists(song["artist"]) and
            abs(duration - song["durationMS"] / 1000) <= 3)

def request(endpoint, params):
    url = endpoint + "?" + urllib.parse.urlencode(params, quote_via=urllib.parse.quote)
    req = urllib.request.Request(url, headers={"User-Agent":"Luno/2.8 (personal iOS music player)", "Accept":"application/json"})
    with urllib.request.urlopen(req, timeout=5) as response:
        return json.loads(response.read(8_000_000))

def lookup(song, source, country):
    artist = song["artist"]
    title = song["title"]
    if source == "apple":
        data = request("https://itunes.apple.com/search", dict(term=artist.split(", ")[0]+" "+title,
                       country=country,media="music",entity="song",limit=20))
        rows = data["results"]
        return {"rows":len(rows), "match":[v["trackId"] for v in rows if compatible(song, v["trackName"], v["artistName"], v.get("trackTimeMillis",0)/1000)]}
    if source == "audius":
        found = []
        for term in (artist+" "+title, title):
            data = request("https://api.audius.co/v1/tracks/search",dict(app_name="Luno",limit=40,query=term))
            rows=[v for v in data["data"] if v.get("access",{}).get("stream") and v.get("is_available")
                  and v.get("is_streamable") and not any(v.get(k) for k in ("is_stream_gated","is_unlisted","is_delete"))
                  and all(v.get(k) is None for k in ("stream_conditions","allowed_api_keys"))]
            found.extend(rows)
            if any(compatible(song,v["title"],v["user"]["name"],v["duration"]) for v in rows):
                break
            time.sleep(.45)
        return {"rows":len(found),"match":sorted({v["id"] for v in found if compatible(song,v["title"],v["user"]["name"],v["duration"])})}
    if source == "lyrics":
        data = request("https://lrclib.net/api/search",dict(track_name=title,artist_name=artist))
        rows = [v for v in data if compatible(song,v["trackName"],v["artistName"],v["duration"])
                and abs(v["duration"] - song["durationMS"] / 1000) <= 2
                and v["trackName"].strip().lower().replace("’","'") == song["title"].strip().lower().replace("’","'")]
        return {"match":any(v.get("plainLyrics") or v.get("syncedLyrics") for v in rows),
                "timed":any(v.get("syncedLyrics") for v in rows),"instrumental":any(v.get("instrumental") for v in rows)}
    raise ValueError(source)

def check(source, country, directory):
    path = directory / (source + "-" + country + ".json")
    results = json.loads(path.read_text(encoding="utf-8")) if path.exists() else {}
    for song in SAMPLE:
        uid = song["link"]
        if "match" in results.get(uid, {}):
            continue
        start = time.monotonic()
        try:
            row = lookup(song,source,country)
        except Exception as exc:
            row = {"error":str(getattr(exc, "code", type(exc).__name__))}
        row["seconds"] = round(time.monotonic()-start,3)
        results[uid] = row
        path.write_text(json.dumps(results,indent=2),encoding="utf-8")
        if row.get("error")=="429":
            break
        time.sleep(max(.1, (3.3 if source=="apple" else 1.4) - row["seconds"]))
    print(source, len(results), "metadata hits",sum(bool(v.get("match")) for v in results.values()),
          "errors",sum("error" in v for v in results.values()),flush=True)

if __name__=="__main__":
    args = argparse.ArgumentParser(description=__doc__)
    args.add_argument("--country",default="ES")
    args.add_argument("--sources",nargs="+",choices=["apple","audius","lyrics"],default=["apple","audius","lyrics"])
    opts = args.parse_args()
    if not re.fullmatch("[A-Z]{2}",opts.country):
        args.error("Use a two-letter region")
    dest = ROOT / "dist/v28/strict"
    dest.mkdir(exist_ok=True,parents=True)
    with ThreadPoolExecutor(max_workers=3) as pool:
        tasks = [pool.submit(check,name, opts.country, dest) for name in set(opts.sources)]
        for t in tasks:
            t.result()
