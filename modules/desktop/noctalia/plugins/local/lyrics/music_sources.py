"""Bounded public catalogue requests for NetEase and QQ Music."""

import base64
import binascii
import html
import json
import re
import time
import unicodedata
import urllib.error
import urllib.parse


BROWSER_AGENT = (
    "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 Chrome/130.0.0.0 Safari/537.36"
)
QQ_RPC = "https://u.y.qq.com/cgi-bin/musicu.fcg"
QQ_SEARCH = "music.search.SearchCgiService"
VERSION = re.compile(
    r"(?<![a-z])(?:live|remix|instrumental|karaoke|cover|acoustic)(?![a-z])|现场|伴奏|翻唱",
    re.I,
)
ARTIST_SEPARATOR = re.compile(
    r"\s*[,，/;&、×]\s*|\s+(?:feat\.?|ft\.?|featuring|and)\s+", re.I
)
ARTIST_ALIAS = re.compile(r"\s*\(([^()]+)\)")
TOPIC_SUFFIX = re.compile(r"\s*[-–—]\s*topic\s*$", re.I)
TITLE_NOISE_BRACKET = re.compile(
    r"\s*[\(\[【（]\s*(?:"
    r"(?:official\s+)?(?:music\s+|lyric\s+|lyrics\s+|audio\s+|full\s+|hd\s+|4k\s+|hq\s+)?(?:video|audio|visualizer|mv|m/v|song|version|ver\.?|clip|performance|session|film)"
    r"|lyrics?|lyrical|audio\s+only|full\s+song|full\s+video|hd|4k|uhd|hq|mv|m/v"
    r"|(?:remaster(?:ed)?(?:\s+\d{4})?)"
    r"|(?:from\s+[\"“'‘].*?[\"”'’]|from\s+[^)\]】）]+|original\s+motion\s+picture\s+soundtrack|ost)"
    r"|(?:feat\.?|ft\.?|featuring|with)\s+[^)\]】）]+"
    r"|(?:live(?:\s+(?:at|from|in|on|performance|session|version|video))?[^)\]】）]*)"
    r"|(?:the\s+first\s+take|tiny\s+desk(?:\s+concert)?|mtv\s+unplugged|coke\s+studio[^)\]】）]*|colors\s+show|vevo[^)\]】）]*|acoustic(?:\s+(?:version|session|live))?)"
    r")\s*[\)\]】）]",
    re.I,
)
TITLE_TRAILING_NOISE = re.compile(
    r"\s*(?:[-–—]|/)\s*(?:"
    r"(?:official\s+)?(?:music\s+|lyric\s+|lyrics\s+)?(?:video|audio|visualizer|mv|full\s+song|full\s+video|live(?:\s+(?:at|from|in|on)\s+.*)?)"
    r"|live\s+(?:at|from|in|on)\s+.*"
    r"|the\s+first\s+take|npr\s+music\s+tiny\s+desk\s+concert|mtv\s+unplugged|coke\s+studio.*|colors\s+show|acoustic(?:\s+version)?"
    r")\s*$",
    re.I,
)
TITLE_SPLIT_DASH = re.compile(r"\s+[-–—]\s+")
LIVE_LIKE_VERSIONS = {"live", "acoustic"}


def clean_artist_name(value):
    return TOPIC_SUFFIX.sub("", text(value)).strip()


def clean_title_name(value):
    cleaned = text(value)
    if not cleaned:
        return ""
    if "|" in cleaned:
        head = cleaned.split("|", 1)[0].strip()
        if head:
            cleaned = head
    if "//" in cleaned:
        head = cleaned.split("//", 1)[0].strip()
        if head:
            cleaned = head
    previous = None
    while cleaned != previous:
        previous = cleaned
        cleaned = TITLE_NOISE_BRACKET.sub("", cleaned).strip()
        cleaned = TITLE_TRAILING_NOISE.sub("", cleaned).strip()
    return cleaned.strip(" -–—|")


def track_lookup_variants(track):
    """Yield progressively relaxed (track_dict, relax_version) pairs for search."""
    base_title = text(track.get("title"))
    base_artist = text(track.get("artist"))
    cleaned_artist = clean_artist_name(base_artist)
    cleaned_title = clean_title_name(base_title)
    is_live_like = bool(versions(base_title) & LIVE_LIKE_VERSIONS)

    seen = set()
    variants = []

    def push(title, artist, album, relax_version=False):
        title, artist, album = text(title), text(artist), text(album)
        if not title:
            return
        key = (title.casefold(), artist.casefold(), album.casefold(), relax_version)
        if key in seen:
            return
        seen.add(key)
        candidate = dict(track)
        candidate["title"] = title
        candidate["artist"] = artist
        candidate["album"] = album
        variants.append((candidate, relax_version))

    push(base_title, cleaned_artist or base_artist, track.get("album"), False)
    if cleaned_title and (cleaned_title != base_title or cleaned_artist != base_artist):
        push(cleaned_title, cleaned_artist, "", False)

    # YouTube videos often encode "Artist - Title" (or "Title - Artist") in the
    # video title while the channel name is a festival, show, or record label.
    for raw_candidate in (cleaned_title, base_title):
        parts = TITLE_SPLIT_DASH.split(raw_candidate, maxsplit=1)
        if len(parts) == 2:
            left = clean_title_name(parts[0])
            right = clean_title_name(parts[1])
            if left and right:
                push(right, left, "", False)
                push(left, right, "", False)

    if is_live_like:
        # Live/acoustic videos rarely have an exact live-synced entry; allow
        # falling back to studio lyrics with relaxed duration tolerance.
        push(cleaned_title or base_title, cleaned_artist, "", True)
        for raw_candidate in (cleaned_title, base_title):
            parts = TITLE_SPLIT_DASH.split(raw_candidate, maxsplit=1)
            if len(parts) == 2:
                left = clean_title_name(parts[0])
                right = clean_title_name(parts[1])
                if left and right:
                    push(right, left, "", True)
                    push(left, right, "", True)

    return variants


def text(value):
    return str(value or "").strip()


def mapping(value):
    return value if isinstance(value, dict) else {}


def normalized(value):
    return "".join(
        c for c in unicodedata.normalize("NFKC", text(value)).casefold() if c.isalnum()
    )


def artist_matches(wanted, actual):
    def names(value):
        value = html.unescape(text(value))
        aliases = ARTIST_ALIAS.findall(value)
        primary = ARTIST_ALIAS.sub("", value)
        return {
            normalized(name)
            for name in [value, primary, *aliases, *ARTIST_SEPARATOR.split(primary)]
        } - {""}

    return bool(names(wanted) & names(actual))


def track_duration(track):
    value = float(track.get("duration") or 0)
    return value / 1000 if value > 10_000_000 else value


def artist_names(value):
    if isinstance(value, list):
        return " / ".join(
            text(item.get("name")) if isinstance(item, dict) else text(item)
            for item in value
        )
    return text(value)


def versions(value):
    aliases = {
        "现场": "live",
        "伴奏": "instrumental",
        "karaoke": "instrumental",
        "翻唱": "cover",
    }
    return {aliases.get(item, item) for item in VERSION.findall(text(value).lower())}


def song_metadata(song, source):
    if source == "netease":
        album = song.get("al", song.get("album", {})) or {}
        album = album if isinstance(album, dict) else {}
        return {
            "id": text(song.get("id")),
            "title": song.get("name", ""),
            "artist": artist_names(song.get("ar", song.get("artists", []))),
            "album": album.get("name", ""),
            "duration": song.get("dt", song.get("duration", 0)),
            "cover": album.get("picUrl", album.get("blurPicUrl", "")),
        }
    album = song.get("album") if isinstance(song.get("album"), dict) else {}
    album_mid = text(album.get("mid") or song.get("albummid") or song.get("albumMid"))
    return {
        "id": text(song.get("id", song.get("songid"))),
        "mid": text(song.get("mid", song.get("songmid"))),
        "title": song.get("name", song.get("songname", song.get("title", ""))),
        "subtitle": song.get("subtitle", ""),
        "artist": artist_names(song.get("singer", [])),
        "album": album.get("name", song.get("albumname", "")),
        "duration": float(song.get("interval") or song.get("duration") or 0) * 1000,
        "cover": "https://y.gtimg.cn/music/photo_new/T002R300x300M000"
        + album_mid
        + ".jpg"
        if album_mid
        else "",
    }


def ranked_songs(songs, track, source, relax_version=False):
    wanted_title = normalized(track.get("title"))
    wanted_artist = normalized(track.get("artist"))
    wanted_album = normalized(track.get("album"))
    wanted_version = versions(track.get("title"))
    wanted_duration = track_duration(track)
    ranked, seen = [], set()
    for index, raw in enumerate(songs if isinstance(songs, list) else []):
        if not isinstance(raw, dict):
            continue
        try:
            song = song_metadata(raw, source)
        except (ValueError, TypeError):
            continue
        identity = song.get("mid") or song["id"]
        if not identity or identity in seen:
            continue
        title, artist = normalized(song["title"]), normalized(song["artist"])
        if not wanted_title or not title:
            continue
        title_score = (
            6
            if title == wanted_title
            else 3
            if wanted_title in title or title in wanted_title
            else 0
        )
        if not title_score:
            continue
        if wanted_artist and not artist_matches(track.get("artist"), song["artist"]):
            continue
        version = versions(text(song["title"]) + " " + text(song.get("subtitle")))
        if not relax_version and version != wanted_version:
            continue
        if relax_version and (version - LIVE_LIKE_VERSIONS) != (
            wanted_version - LIVE_LIKE_VERSIONS
        ):
            continue
        try:
            difference = (
                abs(float(song["duration"] or 0) - wanted_duration)
                if wanted_duration and song["duration"]
                else float("inf")
            )
        except (TypeError, ValueError):
            continue
        max_diff = (
            max(90000, wanted_duration * 0.25)
            if relax_version
            else max(20000, wanted_duration * 0.1)
        )
        if difference != float("inf") and difference > max_diff:
            continue
        artist_score = (
            4
            if wanted_artist and artist == wanted_artist
            else 2
            if wanted_artist and artist
            else 0
        )
        album_score = int(
            bool(wanted_album and normalized(song["album"]) == wanted_album)
        )
        ranked.append(
            (
                -title_score,
                -artist_score,
                difference // 5000,
                -album_score,
                difference,
                index,
                song,
            )
        )
        seen.add(identity)
    ranked.sort(key=lambda item: item[:-1])
    return [item[-1] for item in ranked[:3]]


def direct_song(track, source):
    url = text(track.get("mediaUrl"))
    parsed = urllib.parse.urlsplit(url)
    query = urllib.parse.parse_qs(
        parsed.query or urllib.parse.urlsplit(parsed.fragment).query
    )
    host = (parsed.hostname or "").lower()
    if source == "netease":
        if host == "music.163.com" and (
            "song" in parsed.path or "song" in parsed.fragment
        ):
            song_id = (query.get("id") or [""])[0]
        elif parsed.scheme == "orpheus":
            match = re.search(r"song[:/](\d+)", url)
            song_id = match.group(1) if match else ""
        else:
            song_id = ""
        return (
            {"id": song_id, "cover": ""} if re.fullmatch(r"[1-9]\d*", song_id) else None
        )
    if host not in ("y.qq.com", "i.y.qq.com", "c.y.qq.com"):
        return None
    match = re.search(r"/(?:songDetail|song)/(\w+)", parsed.path)
    mid = (
        query.get("songmid") or query.get("mid") or [match.group(1) if match else ""]
    )[0]
    return (
        {"mid": mid, "id": "", "cover": ""}
        if re.fullmatch(r"[A-Za-z0-9]{14}", mid)
        else None
    )


def decode_lyric(value):
    if not isinstance(value, str) or not value.strip():
        return ""
    value = value.strip()
    if value.startswith(("[", "<", "{")) or "\n" in value:
        return value
    try:
        return base64.b64decode(value, validate=True).decode("utf-8")
    except (binascii.Error, UnicodeError, ValueError):
        return value


class CatalogueClient:
    def __init__(self, request_json, source, budget=24):
        self.request_json = request_json
        self.source = source
        self.deadline = time.monotonic() + budget
        self.diag = []
        self.headers = {
            "User-Agent": BROWSER_AGENT,
            "Referer": "https://music.163.com/"
            if source == "netease"
            else "https://y.qq.com/",
        }

    def request(self, url, params=None, payload=None):
        remaining = self.deadline - time.monotonic()
        if remaining <= 0:
            return {}
        if params:
            url += "?" + urllib.parse.urlencode(params)
        headers = dict(self.headers)
        body = None
        if payload is not None:
            headers["Content-Type"] = "application/json"
            body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        try:
            result = self.request_json(
                url, headers, data=body, timeout=min(5, remaining)
            )
            return result if isinstance(result, dict) else {}
        except urllib.error.HTTPError as error:
            self.diag.append("HTTP " + str(error.code))
        except (urllib.error.URLError, TimeoutError, OSError):
            self.diag.append("network failure")
        except (ValueError, UnicodeError):
            self.diag.append("invalid response")
        return {}

    def search(self, track):
        seen_queries = set()
        for variant, relax_version in track_lookup_variants(track):
            title = text(variant.get("title"))
            artist = text(variant.get("artist"))
            primary_artist = text(ARTIST_SEPARATOR.split(artist, maxsplit=1)[0])
            raw_queries = [
                (title + " " + artist).strip(),
                (title + " " + primary_artist).strip(),
                title,
            ]
            for query in raw_queries:
                if not query:
                    continue
                query_key = (query.casefold(), relax_version)
                if query_key in seen_queries:
                    continue
                seen_queries.add(query_key)
                if self.source == "netease":
                    for endpoint in ("/api/cloudsearch/pc", "/api/search/get"):
                        result = self.request(
                            "https://music.163.com" + endpoint,
                            {"s": query, "type": 1, "limit": 20, "offset": 0},
                        )
                        songs = (
                            mapping(result.get("result")).get("songs", [])
                            if result.get("code") == 200
                            else []
                        )
                        ranked = ranked_songs(
                            songs, variant, self.source, relax_version=relax_version
                        )
                        if ranked:
                            return ranked
                else:
                    result = self.request(
                        QQ_RPC,
                        payload={
                            QQ_SEARCH: {
                                "module": QQ_SEARCH,
                                "method": "DoSearchForQQMusicDesktop",
                                "param": {
                                    "query": query,
                                    "num_per_page": 20,
                                    "page_num": 1,
                                    "search_type": 0,
                                },
                            }
                        },
                    )
                    packet = mapping(result.get(QQ_SEARCH))
                    songs = (
                        mapping(
                            mapping(mapping(packet.get("data")).get("body")).get("song")
                        ).get("list", [])
                        if result.get("code") == 0 and packet.get("code") == 0
                        else []
                    )
                    ranked = ranked_songs(
                        songs, variant, self.source, relax_version=relax_version
                    )
                    if ranked:
                        return ranked
                    result = self.request(
                        "https://c.y.qq.com/soso/fcgi-bin/client_search_cp",
                        {"format": "json", "p": 1, "n": 20, "w": query},
                    )
                    songs = (
                        mapping(mapping(result.get("data")).get("song")).get("list", [])
                        if result.get("code") == 0
                        else []
                    )
                    ranked = ranked_songs(
                        songs, variant, self.source, relax_version=relax_version
                    )
                    if ranked:
                        return ranked
        return []

    def lyric_responses(self, song):
        if self.source == "netease":
            for endpoint in ("/api/song/lyric/v1", "/api/song/lyric"):
                result = self.request(
                    "https://music.163.com" + endpoint,
                    {
                        "id": song["id"],
                        "cp": "false",
                        "lv": 0,
                        "kv": 0,
                        "tv": 0,
                        "rv": 0,
                        "yv": 0,
                        "ytv": 0,
                        "yrv": 0,
                    },
                )
                if result.get("code") == 200:
                    yield result
        else:
            param = {}
            if song.get("mid"):
                param["songMID"] = song["mid"]
            if song.get("id", "").isdigit():
                param["songID"] = int(song["id"])
            result = self.request(
                QQ_RPC,
                payload={
                    "comm": {"ct": 24, "cv": 0},
                    "lyric": {
                        "module": "music.musichallSong.PlayLyricInfo",
                        "method": "GetPlayLyricInfo",
                        "param": param,
                    },
                },
            )
            packet = mapping(result.get("lyric"))
            if (
                result.get("code") == 0
                and packet.get("code") == 0
                and isinstance(packet.get("data"), dict)
            ):
                yield packet["data"]
            if song.get("mid"):
                result = self.request(
                    "https://c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg",
                    {
                        "songmid": song["mid"],
                        "format": "json",
                        "nobase64": 1,
                        "g_tk": 5381,
                    },
                )
                if result.get("code") == 0:
                    yield result
