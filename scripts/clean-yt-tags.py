"""Strip yutu-injected tags from YouTube videos using YouTube Data API v3.

Reads OAuth credentials/tokens from Videos/yt-uploader without printing secrets.
"""

import argparse
import json
import os
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

YT_API_BASE = "https://www.googleapis.com/youtube/v3"


def default_yt_dir() -> Path:
    return Path(os.environ.get("USERPROFILE", Path.home())) / "Videos" / "yt-uploader"


def load_json(path: Path) -> dict:
    with path.open("r", encoding="utf-8") as f:
        return json.load(f)


def refresh_access_token(token_path: Path, secrets_path: Path) -> str:
    token_data = load_json(token_path)
    secrets_raw = load_json(secrets_path)
    client = secrets_raw.get("installed") or secrets_raw.get("web") or secrets_raw

    refresh_token = token_data.get("refresh_token")
    client_id = client.get("client_id")
    client_secret = client.get("client_secret")
    token_uri = client.get("token_uri") or "https://oauth2.googleapis.com/token"
    if not (refresh_token and client_id and client_secret):
        raise RuntimeError("Missing OAuth refresh fields; re-authenticate via `yutu channel list --for mine`.")

    body = urllib.parse.urlencode(
        {
            "client_id": client_id,
            "client_secret": client_secret,
            "refresh_token": refresh_token,
            "grant_type": "refresh_token",
        }
    ).encode("utf-8")
    req = urllib.request.Request(token_uri, data=body, method="POST")
    with urllib.request.urlopen(req, timeout=30) as resp:
        refreshed = json.loads(resp.read().decode("utf-8"))

    token_data["access_token"] = refreshed["access_token"]
    with token_path.open("w", encoding="utf-8") as f:
        json.dump(token_data, f, indent=2)
    return token_data["access_token"]


class YouTubeClient:
    def __init__(self, token_path: Path, secrets_path: Path) -> None:
        self.token_path = token_path
        self.secrets_path = secrets_path
        token_data = load_json(token_path)
        self.access_token = token_data.get("access_token") or refresh_access_token(token_path, secrets_path)

    def request(self, method: str, url: str, payload: dict | None = None) -> dict:
        data = json.dumps(payload).encode("utf-8") if payload is not None else None
        for attempt in range(2):
            headers = {"Authorization": f"Bearer {self.access_token}"}
            if data is not None:
                headers["Content-Type"] = "application/json"
            req = urllib.request.Request(url, data=data, headers=headers, method=method)
            try:
                with urllib.request.urlopen(req, timeout=30) as resp:
                    return json.loads(resp.read().decode("utf-8"))
            except urllib.error.HTTPError as exc:
                if exc.code == 401 and attempt == 0:
                    self.access_token = refresh_access_token(self.token_path, self.secrets_path)
                    continue
                detail = exc.read().decode("utf-8", errors="replace")
                raise RuntimeError(f"YouTube API {method} {url} failed ({exc.code}): {detail}") from exc
        raise RuntimeError("Unreachable")

    def list_my_video_ids(self) -> list[str]:
        ids: list[str] = []
        seen: set[str] = set()

        def add_id(vid: str | None) -> None:
            if vid and vid not in seen:
                seen.add(vid)
                ids.append(vid)

        # 1. Uploads playlist (reliable for all public/unlisted videos)
        ch = self.request("GET", f"{YT_API_BASE}/channels?part=contentDetails&mine=true")
        for item in ch.get("items", []):
            uploads_id = item.get("contentDetails", {}).get("relatedPlaylists", {}).get("uploads")
            if uploads_id:
                page_token = ""
                while True:
                    params = {"part": "contentDetails", "playlistId": uploads_id, "maxResults": "50"}
                    if page_token:
                        params["pageToken"] = page_token
                    res = self.request("GET", f"{YT_API_BASE}/playlistItems?{urllib.parse.urlencode(params)}")
                    for pl_item in res.get("items", []):
                        add_id(pl_item.get("contentDetails", {}).get("videoId"))
                    page_token = res.get("nextPageToken", "")
                    if not page_token:
                        break

        # 2. forMine search (catches private/scheduled videos omitted from public uploads playlist)
        page_token = ""
        while True:
            params = {"part": "id", "forMine": "true", "type": "video", "order": "date", "maxResults": "50"}
            if page_token:
                params["pageToken"] = page_token
            res = self.request("GET", f"{YT_API_BASE}/search?{urllib.parse.urlencode(params)}")
            for item in res.get("items", []):
                add_id(item.get("id", {}).get("videoId"))
            page_token = res.get("nextPageToken", "")
            if not page_token:
                break

        return ids

    def get_videos(self, video_ids: list[str]) -> list[dict]:
        items: list[dict] = []
        for i in range(0, len(video_ids), 50):
            batch = ",".join(video_ids[i : i + 50])
            params = urllib.parse.urlencode({"part": "snippet,status", "id": batch})
            res = self.request("GET", f"{YT_API_BASE}/videos?{params}")
            items.extend(res.get("items", []))
        return items

    def update_snippet_tags(self, video: dict, new_tags: list[str]) -> dict:
        snippet = dict(video["snippet"])
        keep_keys = ("title", "description", "categoryId", "defaultLanguage", "defaultAudioLanguage")
        body_snippet = {k: snippet[k] for k in keep_keys if k in snippet and snippet[k] is not None}
        body_snippet["tags"] = new_tags
        return self.request(
            "PUT",
            f"{YT_API_BASE}/videos?part=snippet",
            payload={"id": video["id"], "snippet": body_snippet},
        )


def is_aoe_video(video: dict) -> bool:
    snippet = video.get("snippet", {})
    title = snippet.get("title", "")
    desc = snippet.get("description", "")
    tags = " ".join(snippet.get("tags", []))
    haystack = f"{title}\n{desc}\n{tags}".lower()
    return any(k in haystack for k in ("aoe2", "aoe", "age of empires", "definitive edition"))


def main() -> None:
    parser = argparse.ArgumentParser(description="Remove yutu tags from YouTube videos.")
    parser.add_argument("--ids", help="Comma-separated YouTube video IDs to clean")
    parser.add_argument("--all-aoe", action="store_true", help="Scan all channel AoE videos and strip yutu tags")
    parser.add_argument("--dry-run", action="store_true", help="Show changes without calling videos.update")
    parser.add_argument("--token", help="Path to youtube.token.json")
    parser.add_argument("--secrets", help="Path to client_secrets.json")
    args = parser.parse_args()

    if not args.ids and not args.all_aoe:
        parser.error("Specify --ids <id1,id2> or --all-aoe")

    yt_dir = default_yt_dir()
    token_path = Path(args.token) if args.token else yt_dir / "youtube.token.json"
    secrets_path = Path(args.secrets) if args.secrets else yt_dir / "client_secrets.json"

    client = YouTubeClient(token_path, secrets_path)
    target_ids = [v.strip() for v in args.ids.split(",") if v.strip()] if args.ids else client.list_my_video_ids()
    videos = client.get_videos(target_ids)

    updated = 0
    for video in videos:
        if args.all_aoe and not is_aoe_video(video):
            continue
        snippet = video.get("snippet", {})
        tags = snippet.get("tags", [])
        cleaned = [t for t in tags if "yutu" not in t.lower()]
        if len(cleaned) == len(tags):
            continue
        vid = video["id"]
        privacy = video.get("status", {}).get("privacyStatus", "?")
        title = snippet.get("title", "")
        if args.dry_run:
            print(f"[DRY RUN] {vid} [{privacy}] {title} -> remove {len(tags) - len(cleaned)} tag(s)")
        else:
            client.update_snippet_tags(video, cleaned)
            print(f"Cleaned {vid} [{privacy}] {title}")
            updated += 1

    print(f"Done. Videos updated: {updated}")


if __name__ == "__main__":
    main()
