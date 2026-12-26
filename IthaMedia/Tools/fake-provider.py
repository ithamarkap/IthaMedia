"""A pretend Xtream provider for testing the IPTV section, with generated pictures. Needs ffmpeg.

    python3 Tools/fake-provider.py /tmp/fake-iptv 8099
    XTREAM=localhost:8099 /tmp/check-iptv

Account: demo / p+w. Live channels show a test pattern, the archive shows colour bars.
Every request is written to requests.txt in the given folder.
"""
import gzip, http.server, json, os, re, subprocess, sys, time, urllib.parse
from datetime import datetime, timezone

folder, port = os.path.abspath(sys.argv[1]), int(sys.argv[2])
os.makedirs(folder, exist_ok=True)
GROUPS = ["חדשות", "ספורט", "סרטים", "ילדים"]
SHOWS = ["מהדורת החדשות", "ארוחת ערב", "סרט: המסע", "ליגת האלופות", "מוזיקה ברצף", "עולם הטבע", "תוכנית אירוח"]
LENGTHS = [30, 60, 90, 45, 15, 60, 120]
START = int(time.time()) // 3600 * 3600


def encode(source, *output):
    return ["ffmpeg", "-y", "-loglevel", "error", *source, "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-g", "50", "-c:a", "aac", *output]


def picture(name, seconds=None):
    length = f":duration={seconds}" if seconds else ""
    return ["-f", "lavfi", "-i", f"{name}=size=640x360:rate=25{length}", "-f", "lavfi", "-i", f"anullsrc=r=44100:cl=stereo{',atrim=0:' + str(seconds) if seconds else ''}"]


def live(name, segments):
    os.makedirs(f"{folder}/{name}", exist_ok=True)
    return subprocess.Popen(encode(["-re", *picture("testsrc2")], "-f", "hls", "-hls_time", "2", "-hls_list_size", str(segments), "-hls_flags", "delete_segments", f"{folder}/{name}/i.m3u8"))


def guide():
    stamp = lambda t: datetime.fromtimestamp(t, timezone.utc).strftime("%Y%m%d%H%M%S +0000")
    out = ['<?xml version="1.0" encoding="UTF-8"?><tv>']
    for c in range(1, 60):
        out.append(f'<channel id="ch{c}.il"><display-name>ערוץ {c}</display-name></channel>')
        t, n = START - 3 * 86400, c
        while t < START + 2 * 86400:
            end = t + LENGTHS[n % 7] * 60
            out.append(f'<programme start="{stamp(t)}" stop="{stamp(end)}" channel="ch{c}.il"><title>{SHOWS[n % 7]}</title><desc>תיאור של {SHOWS[n % 7]} בערוץ {c}.</desc></programme>')
            t, n = end, n + 1
    return gzip.compress("".join(out + ["</tv>"]).encode())


class Handler(http.server.SimpleHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args): pass

    def answer(self, body, kind="application/json"):
        body = body if isinstance(body, bytes) else json.dumps(body).encode()
        # Apple's player reads films in parts.
        part = re.fullmatch(r"bytes=(\d+)-(\d*)", self.headers.get("Range", ""))
        self.send_response(206 if part else 200)
        if part:
            first, last, size = int(part[1]), min(int(part[2] or len(body)), len(body) - 1), len(body)
            body = body[first:last + 1]
            self.send_header("Content-Range", f"bytes {first}-{last}/{size}")
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        with open(f"{folder}/requests.txt", "a") as log: log.write(self.path + "\n")
        url = urllib.parse.urlparse(self.path)
        query = dict(urllib.parse.parse_qsl(url.query))
        path = urllib.parse.unquote(url.path)
        good = query.get("username") == "demo" and query.get("password") == "p+w"
        if path == "/player_api.php": return self.answer(self.api(query) if good else {"user_info": {"auth": 0}})
        if path == "/xmltv.php" and good: return self.answer(GUIDE, "application/gzip")
        if match := re.fullmatch(r"/(live|timeshift|movie|series)/demo/p\+w/(.+)", path):
            kind, rest = match.groups()
            if kind == "live": target = "/long/i.m3u8" if int(rest.split(".")[0]) % 2 else "/short/i.m3u8"
            elif kind == "timeshift": target = "/archive/i.m3u8"
            else: target = "/film.mp4"
            self.send_response(302)
            self.send_header("Location", target)
            self.send_header("Content-Length", "0")
            return self.end_headers()
        if ".." in path: return self.send_error(404)
        try:
            with open(folder + path, "rb") as file: body = file.read()
        except OSError: return self.send_error(404)
        return self.answer(body, "application/vnd.apple.mpegurl" if path.endswith("m3u8") else "video/mp4" if path.endswith("mp4") else "video/mp2t")

    def api(self, query):
        match query.get("action"):
            case None: return {"user_info": {"auth": 1, "exp_date": str(START + 90 * 86400)}, "server_info": {"timezone": "Asia/Jerusalem"}}
            case "get_live_categories": return [{"category_id": str(i), "category_name": g} for i, g in enumerate(GROUPS)]
            case "get_live_streams":
                return [{"num": 61 - c, "name": f"ערוץ {c}" + (" HD" if c % 5 == 0 else ""), "stream_id": c, "epg_channel_id": f"ch{c}.il" if c < 60 else None,
                         "category_id": str(c % 4), "tv_archive": int(c % 3 != 0), "tv_archive_duration": "3"} for c in range(1, 61)]
            case "get_vod_categories" | "get_series_categories": return [{"category_id": "9", "category_name": "ניסיון"}]
            case "get_vod_streams": return [{"name": "סרט לדוגמה", "stream_id": 900, "category_id": "9", "container_extension": "mp4"}]
            case "get_series": return [{"name": "סדרה לדוגמה", "series_id": 7, "category_id": "9"}]
            case "get_series_info": return {"episodes": {"1": [{"id": str(700 + n), "episode_num": n, "title": f"פרק {n}", "container_extension": "mp4"} for n in (1, 2)]}}
        return []


GUIDE = guide()
os.makedirs(f"{folder}/archive", exist_ok=True)
subprocess.run(encode(picture("smptehdbars", 25), "-f", "hls", "-hls_time", "4", "-hls_playlist_type", "vod", f"{folder}/archive/i.m3u8"), check=True)
subprocess.run(encode(picture("smptehdbars", 30), "-movflags", "+faststart", f"{folder}/film.mp4"), check=True)
streams = [live("short", 6), live("long", 300)]
print("ready", flush=True)
try: http.server.ThreadingHTTPServer(("127.0.0.1", port), Handler).serve_forever()
finally: [s.terminate() for s in streams]
