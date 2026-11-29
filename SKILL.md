---
name: aoe-editor
description: >-
  End-to-end Age of Empires II recording processor and YouTube publisher. Use when the
  user invokes /aoe-editor or asks to slice AoE2 gameplay sessions into match clips,
  extract chapters, generate zoomed custom thumbnails, or upload and schedule matches
  via yutu.
---

# AoE Editor

Process raw Age of Empires II (AoE2) session recordings into standalone match clips, generate custom YouTube thumbnails, and publish/schedule uploads on YouTube.

## 1. Safety, Security & Keep-Awake Guardrails

### Source Recording Preservation (`- aoe-editor-done`)
* **NEVER delete, overwrite, or truncate original source recordings** (e.g., in `$env:USERPROFILE\Videos\`). Even after clips are exported, reviewed, or uploaded, keep the source intact. Only temporary scratch files (e.g., sample frame JPEGs) may be deleted.
* **Skip already-processed files:** Ignore any recording whose basename already ends with `- aoe-editor-done`.
* **Mark completed recordings:** Once all clips from a session are extracted, verified, and saved, append ` - aoe-editor-done` before the extension:
  ```powershell
  $item = Get-Item "<SourcePath>"
  Rename-Item -Path $item.FullName -NewName "$($item.BaseName) - aoe-editor-done$($item.Extension)"
  ```

### Credential & Secret Protection
* **NEVER read, print, cat, or inspect credential/token files** inside `$env:USERPROFILE\Videos\yt-uploader\` (`request.token`, `youtube.token.json`, `client_secrets.json`, or any `*.token` / secret `*.json` files).
* Only invoke `yutu` (via `YUTU_CREDENTIAL` and `YUTU_CACHE_TOKEN`) or run `clean-yt-tags.py` (which uses those tokens locally without ever printing or logging secrets).

### Helper Scripts (`<SkillDir>\scripts\`)
All four helper scripts live in the `scripts\` subfolder alongside this `SKILL.md` (not inside `$env:USERPROFILE\Videos\`). Always invoke them by their full path (e.g., `C:\Users\Michael\projects\aoe-editor-skill\scripts\...`):
* `extract-aoe-games.ps1` — date-folder derivation (`target-dir`), next game index (`next-game-num`), frame sampling (`sample-frames`), lossless cutting (`cut-game` / `batch-cut`), zoomed thumbnail extraction (`thumbnail`), and marking done (`mark-done`).
* `render-thumbnail.py` — renders two-tone outlined Impact/Arial Black typography + drop shadow onto zoomed `.png` thumbnails using Pillow.
* `clean-yt-tags.py` — strips the hardcoded `yutu🐰` tag from uploaded videos via YouTube Data API v3 without exposing secrets.
* `reorder-aoe-schedule.ps1` — priority registration (`-RegisterVideo`), live YouTube status pruning (`-CleanOnly`), and schedule reordering (`-Apply`).

### Native Keep-Awake (Unattended Processing & Uploads)
Use Windows `SetThreadExecutionState` (`ES_CONTINUOUS | ES_SYSTEM_REQUIRED = 0x80000001`) so CPU, disk, and network stay awake during long cuts or 1–3 hour uploads while allowing the monitor to sleep:
```powershell
$sig = '[DllImport("kernel32.dll", SetLastError=true)] public static extern int SetThreadExecutionState(int esFlags);'
$power = Add-Type -MemberDefinition $sig -Name 'PowerHelper' -Namespace 'SystemSleep' -PassThru
$power::SetThreadExecutionState([int]0x80000001) | Out-Null   # Enable keep-awake
# ... run batch processing / uploads ...
$power::SetThreadExecutionState([int]0x80000000) | Out-Null   # Release when done
```

---

## 2. Folder Structure & Naming Conventions

### Destination Directory (`Videos\aoe\<DDMmmYY>\`)
* **ALWAYS save clips and thumbnails under `$env:USERPROFILE\Videos\aoe\<DDMmmYY>\`** (e.g., `C:\Users\Michael\Videos\aoe\04Nov26\`). **NEVER** create date folders directly under `Videos\`.
* Parse the folder date from the recording filename (`YYYY-MM-DD ...` → `<Day><3-letter Month><2-digit Year>`):
  * `2026-10-27 20-35-29.mp4` → `27Oct26`
  * `2026-10-29 19-46-42.mp4` → `29Oct26`

### Local Video & Thumbnail Filenames
* **Same-day multi-recording numbering:** Before numbering games for a recording, check `$env:USERPROFILE\Videos\aoe\<DDMmmYY>\` (or run `extract-aoe-games.ps1 -Action next-game-num`) and continue numbering from `max(existing Game N) + 1` so separate sessions on the same day never collide or overwrite earlier clips.
* **1v1:** `Game <N> - <MyCiv> vs <OpponentCiv> (<Map> - <Result/Notes>).mp4`
  * *Example:* `Game 1 - Ethiopians vs Franks (Arabia - Win).mp4`
* **Team:** `Game <N> - <MyTeamCivs> vs <OpponentCivs> (<Map> - <Result/Notes>).mp4`
  * *Example:* `Game 3 - Khmer and Franks vs Persians and Bohemians (Arena - Win).mp4`
* **Thumbnail filename:** Must match the `.mp4` filename character-for-character, changing only `.mp4` to `.png`.

### YouTube Video Titles (No Spoilers, No Game Numbers)
Never include `Win`/`Loss` or `Game <N>` in YouTube titles:
* **1v1:** `<MyCiv> vs <OpponentCiv> AOE2 1v1 <Map>`
  * *Examples:* `Khmer vs Bohemians AOE2 1v1 Arena`, `Dravidians vs Tatars AOE2 1v1 Arabian Desert`
* **2v2:** `<Civ1> & <Civ2> vs <Civ3> & <Civ4> AOE2 2v2 <Map>`
  * *Example:* `Khmer & Franks vs Persians & Bohemians AOE2 2v2 Arena`
* **3v3:** `<Civ1>, <Civ2> & <Civ3> vs <Civ4>, <Civ5> & <Civ6> AOE2 3v3 <Map>`
  * *Example:* `Khmer, Bohemians & Goths vs Ethiopians, Romans & Celts AOE2 3v3 Arena`
* **4v4:** `<Civ1>, <Civ2>, <Civ3> & <Civ4> vs <Civ5>, <Civ6>, <Civ7> & <Civ8> AOE2 4v4 <Map>`
  * *Example:* `Ethiopians, Franks, Britons & Mayans vs Mongols, Tatars, Turks & Persians AOE2 4v4 Black Forest`

---

## 3. Match Detection, Filtering & Lossless Cutting

### Fast-Seek Scanning (Never Sequential Decode)
* **NEVER** run sequential full-video decodes like `-i "<InputFile>" -vf "fps=..."` (500,000+ frames on 2–3h 1440p60 recordings will freeze/stall).
* **ALWAYS** put `-ss` **before** `-i` for sub-200ms keyframe seeking, stepping every 120–180s across the recording first and narrowing down boundaries:
  ```powershell
  ffmpeg -hide_banner -loglevel error -ss <HH:MM:SS> -i "<InputFile>" -vframes 1 -update 1 -y "<ScratchDir>\frame.jpg"
  ```

### Match Boundaries & Filtering
* **Start point:** Right when the loading screen transitions into the game (Town Center + starting units appear).
* **Cut out:** Matchmaking queues, lobby/civ-draft countdowns, desktop browsing, and AFK breaks.
* **Short games (`< 7 minutes`):** Skip export (do not modify source), and **still increment the chronological `Game <N>` counter** (e.g., if Game 2 is 2m, export `Game 1` and `Game 3`).
* **One-sided / boring games:** Cut and save the clip locally as normal, then flag it to the user (clip details, timestamp, reason) for review before queueing it for YouTube.
* **End point & Zero Cut-Off Guarantee:**
  * **Escape/pause menu fades are NOT game ends**—never let scripts/heuristics cut on darkened menu overlays.
  * Every clip **must** include: (1) the match conclusion (`gg` chat, resignation message, or victory/defeat banner) AND (2) the post-game achievements/stats screens (Summary, Military, Economy, Technology, Society) plus any post-game map/replay review viewed by the player.
  * End strictly when the player exits the post-game screen/replay back to the Main Menu or Ranked Queue.

### Lossless Extraction & End-Frame Verification
```powershell
ffmpeg -hide_banner -loglevel warning -ss <StartTime> -to <EndTime> -i "<InputFile>" -c copy -avoid_negative_ts make_zero -y "<OutputFile>"
```
After every cut, extract and visually inspect `duration - 2s` to confirm the clip resolved properly and was not cut off mid-combat or on a pause fade:
```powershell
ffmpeg -hide_banner -loglevel error -ss <DurationMinus2> -i "<OutputFile>" -vframes 1 -update 1 -y "<ScratchDir>\end_verify.jpg"
```

---

## 4. Authentic Thumbnail & Meme Guidelines

### 1. Zoom Framing & Perimeter Exclusion
* **Always zoom in (~1.4x–2.0x; ~1.6x recommended)** in 16:9 so units and skirmishes pop on mobile while keeping enough surrounding tactical context (walls, army lines, TC, projectiles) to tell the story—never extreme macro close-ups.
  * **1440p (`2560x1440`):** Crop `1600x900` (1.6x) or `1440x810` (1.78x) → scale to `2560x1440`.
  * **1080p (`1920x1080`):** Crop `1200x675` (1.6x) or `1080x608` (1.78x) → scale to `1920x1080`.
* **Strictly exclude facecam and scores:** Keep crop bounds clear of the webcam overlay (`x <= 390, y >= 890` on 1440p) and bottom-right score panel (`x >= 2100, y >= 1000` on 1440p).
* **Vibrance boost:** Saturation +18–25% (`1.20`) and contrast +5–10% (`1.08`):
  ```powershell
  ffmpeg -hide_banner -loglevel warning -ss <Timestamp> -i "<VideoPath>" -vframes 1 -vf "crop=1600:900:<X>:<Y>,scale=2560:1440:flags=lanczos,eq=saturation=1.20:contrast=1.08" -y "<ThumbnailPath>"
  ```

### 2. Action Frame Selection & Anti-Spoiler Rules
* **Live combat / active aggression only:** Pick an active clash, siege firing, or in-base raid (villagers fleeing, TC dives, forward pressure).
* **Contested turning points only (no already-won mop-up):** Choose moments when the game is still genuinely in the balance (scores close, both opponents still active) and the pictured play meaningfully swings or decides the match. **Never pick** late 2v1/3v2 cleanup frames or inconsequential plays after an opponent is already knocked out and the win is locked in.
* **Never pick:** Idle home farms, empty broken walls with no active troops, post-fight aftermath/corpses, or passive wall stand-offs.
* **No outcome leaks:** Never show `"Player X resigned"` chat, crossed-out names, or score disparities.

### 3. Hook Uniqueness, Accuracy & AoE2 Terminology
* **Player's POV (never the opponent's perspective):** Always frame thumbnail hooks from the recording player's (`Oblivic`'s) perspective—what *I* survived, defended, pulled off, or crushed (e.g., `"HE TRIED TO" / "TOWER RUSH ME!"`, `"SURVIVING HIS" / "CASTLE DROP!"`) rather than narrating how an opponent's play went wrong for them (never `"TOWER RUSH" / "BACKFIRED!"` or `"HE WENT TOO" / "ALL IN!"`).
* **Hook memory (`previous_hooks.txt`):** Read `$env:USERPROFILE\Videos\yt-uploader\previous_hooks.txt` before choosing a hook, never duplicate a past phrase, and append each finalized hook.
* **1:1 Visual Substantiation (Zero Hallucination):** Any unit or event named in the hook (`SIEGE ELEPHANTS`, `MANGUDAI`, `STEPPE LANCERS`, `CASTLE DENIED!`, `WHY IS THERE A HOLE?!`, `WALL BREACHED!`) **must be visibly verified at 1:1 zoom** on the frame—never guess from civ traits or end-game stats.
* **Precise AoE2 naming:**
  * Distinguish specific unit variants (e.g., `ELEPHANT ARCHER`, `Ballista Elephant`, `Armored/Siege Elephant` vs generic `Battle Elephant`).
  * Only attach civ adjectives to actual unique units/techs (never `"Genoese Trebuchets"`), and don't label generic buildings with civ names (`"Chinese Castle"`).
* **Highlight the defining story:** Focus on what made the match memorable (e.g., protracted Feudal war, all-in Donjon rush, teammate wiped out) rather than routine trebbing or generic map traits (`"Walling"` on Black Forest). Use authentic terms (`TREB WAR`, `CASTLE DROP`, `TRUSH`, `FAST IMP`, `SMUSH`, `CROSSFIRE`, `DOUCHING`, `RELIC HEIST`).
* Distinguish actual dedicated tower rushes/defense from routine towers, and distinguish early teammate abandons (unagreed quit while contested) from mutual `gg` defeats.

### 4. Typography & Contextual Meme Edits
* **Bold two-tone text via `render-thumbnail.py`:** Render large (`~150px` at 1440p, auto-scaled for 1080p, never `<100`), thick black outline, drop shadow, and contrasting colors (White `#FFFFFF` + Gold/Yellow `#FFD700`/`#FFE500` or Orange `#FF8C00`) directly onto the zoomed `.png`:
  ```powershell
  python "<SkillDir>\scripts\render-thumbnail.py" --input "<ThumbnailPath>" --top "LETS STEAL" --bottom "SOME GOLD!" --bottom-color "#FFD700" --position top-center
  ```
  * *More hook examples:* `"OUTPOST" / "REVENGE!"`, `"CASTLE" / "MELTERS"`, `"WHY MAKE" / "THESE?!"`, `"SCORPION" / "DEATHBALL"`, `"CELT SIEGE" / "UNSTOPPABLE"`.
* **Strict subject clearance:** Pick `--position` (`top-center`, `top-left`, `top-right`, `bottom-center`, `bottom-left`, `bottom-right`, or `--xy X,Y`) in negative space/fog/empty terrain—text must **never** cover focal units, buildings, or events named in the hook.
* **Varied meme edits:** When a unit carries (sunglasses, crown, glowing aura, arrows) or flops (facepalm, sad expression, clown, "this is fine"), rotate styles across videos—you can use the `image-generator` subagent on the zoomed gameplay frame **before** running `render-thumbnail.py` (instructing it to add only the meme edit without altering the battle, units, or adding HUD/scores). If raw action speaks best, keep it clean without stickers.

---

## 5. YouTube Metadata, Playlists & Scheduling (`yutu`)

### Descriptions & Fluid Chapters
Start at `0:00 - Dark Age`, include age transitions + `GG & Post-Game Analysis`, and weave in notable blunders/turning points chronologically (minimum 10s apart):
```text
Age of Empires II: Definitive Edition gameplay.

Chapters:
0:00 - Dark Age
03:45 Vil Lost to Boar
10:15 - Feudal Age
13:30 Hole in the Wall!
21:10 - Castle Age
24:50 Forward Castle Drop
31:40 - Imperial Age
34:15 Decisive Push
37:50 - GG & Post-Game Analysis
```
*(Blunders: `Vil Lost to Boar`, `Accidental TC Delete`, `Scout Trapped`, `Loom Forgotten`, `Bad Mangonel Shot`. Turning points: `Hole in the Wall!`, `Forward Castle Drop`, `Castle Denied!`, `Castle Age Push`, `Monk Relic Heist`, `Deathball Engagement`, `Flank Overrun`, `Last Stand`.)*

* **Category:** Gaming (`--categoryId 20`). *(YouTube Data API v3 / `yutu` does not expose a writable "Game title" field; keep `"Age of Empires II: Definitive Edition"` in description/tags, or pick the exact Game title manually in `studio.youtube.com` if needed.)*

### `yutu` Path & Environment Requirement
`yutu` (Go `os.DirFS`) rejects Windows absolute paths/backslashes. **Always** set `Location` and `YUTU_ROOT` to `$env:USERPROFILE\Videos` and use forward-slash relative paths (`aoe/<DDMmmYY>/<File>`):
```powershell
Set-Location -Path "$env:USERPROFILE\Videos"
$env:YUTU_ROOT = "$env:USERPROFILE\Videos"
$env:YUTU_CREDENTIAL = "yt-uploader/client_secrets.json"
$env:YUTU_CACHE_TOKEN = "yt-uploader/youtube.token.json"
```
*(Binary is `yutu`, or WinGet path `$env:LOCALAPPDATA\Microsoft\WinGet\Packages\eat-pray-ai.yutu_Microsoft.Winget.Source_8wekyb3d8bbwe\yutu.exe`.)*

### Playlist Config (`config.json`)
Load IDs dynamically from `$env:USERPROFILE\Videos\yt-uploader\config.json` (`channelId`, `playlist1v1` for `AOE2 1v1s`, `playlistTeam` for `AOE2 team games`):
```powershell
$ytCfg = Get-Content -Raw "$env:USERPROFILE\Videos\yt-uploader\config.json" | ConvertFrom-Json
```

### Live Queue Inspection & Prime-Time Schedule (`America/New_York` / ET)
Before computing `publishAt`, inspect scheduled private videos and recent public uploads (batching `yutu video list` in chunks of 50 IDs):
```powershell
$search = & yutu search list --for mine --types video --order date --maxResults 0 --output json | Out-String | ConvertFrom-Json
$aoeVideos = @($search | Where-Object { $_.snippet.title -match "AOE|vs|Definitive Edition" })
$allIds = @($aoeVideos | ForEach-Object { $_.id.videoId } | Where-Object { $_ })
$details = @()
for ($i = 0; $i -lt $allIds.Count; $i += 50) {
    $batch = $allIds[$i..([Math]::Min($i + 49, $allIds.Count - 1))] -join ","
    $details += @(& yutu video list "--ids=$batch" --parts snippet,status --output json | Out-String | ConvertFrom-Json)
}
$scheduled = @($details | Where-Object { $_.status.privacyStatus -eq "private" -and $_.status.publishAt } | Sort-Object { [DateTime]$_.status.publishAt } -Descending)
```
All scheduling times use **`America/New_York` (ET)** (converted to UTC ISO-8601 `publishAt` for YouTube):
* **Daily prime slots (never move):**
  * **Mon–Fri:** `15:00 ET`
  * **Sat–Sun:** `11:00 ET`
* **Missed prime slot recovery:** If the latest past prime slot passed without an upload (`no public upload at/after that slot or within 8h of it`), publish the missed video at the earliest time that:
  1. is **not between `02:00` and `06:00 ET`**, and
  2. is **at least `8 hours` from every other upload**, including upcoming prime slots.
  *(If that earliest valid recovery time is right now, upload immediately as `--privacy public` without `--publishAt` and skip `-RegisterVideo`; otherwise schedule it as `--privacy private --publishAt` alongside the prime slots.)*
* **Remaining / upcoming uploads:** Claim the fixed daily prime slots (`15:00 ET` Mon–Fri, `11:00 ET` Sat–Sun) sequentially without moving existing prime anchors.

### Priority Indexing & Automatic Reordering (`video_priority.json`)
Every `/aoe-editor` run must index scheduled uploads in `$env:USERPROFILE\Videos\yt-uploader\video_priority.json` and reorder unreleased slots by priority (`reorder-aoe-schedule.ps1` automatically checks `America/New_York` ET prime slots, missed-slot recovery, and recent public uploads):
* **Priority scale (0–10):** `6–10` promoted, `5` facecam default, `2–4` demoted active, `1` no-facecam default, `0` lowest backlog (always pushed behind priority >= 1).
* **Deterministic sort:** `Priority` desc (`10..1`, then `0`) → session recording date asc (`29Oct26` < `30Oct26` < `04Nov26`) → `Game <N>` asc.
* **Commands (invoke using `<SkillDir>\scripts\reorder-aoe-schedule.ps1`):**
  ```powershell
  # 1. Register newly uploaded clip
  & "<SkillDir>\scripts\reorder-aoe-schedule.ps1" -RegisterVideo "$env:USERPROFILE\Videos\aoe\<DDMmmYY>\<MatchingVideoName>.mp4" -YTId "<VideoID>" -HasFacecam $hasFacecam

  # 2. Dry-run reorder (auto-prunes videos confirmed public on YouTube—never assume from clock)
  & "<SkillDir>\scripts\reorder-aoe-schedule.ps1"

  # 3. Present proposed schedule to user for approval, then apply (uses Keep-Awake internally)
  & "<SkillDir>\scripts\reorder-aoe-schedule.ps1" -Apply
  ```
*(Use `-CleanOnly` to prune confirmed-`public` entries without rescheduling.)*

### Core `yutu` Commands
```powershell
$tags = "Age of Empires II: Definitive Edition,AoE2,AoE2 DE,Age of Empires,Gameplay"

# Upload scheduled private video (omit --publishAt when uploading immediately with --privacy public)
$uploaded = & yutu video insert --file "aoe/<DDMmmYY>/<VideoName>.mp4" --thumbnail "aoe/<DDMmmYY>/<MatchingThumbName>.png" `
  --title "<StandardTitle>" --description "<DescriptionWithChapters>" --privacy private --publishAt "<PublishAt_ISO8601>" `
  --tags $tags --categoryId 20 --output json --yes | Out-String | ConvertFrom-Json
$videoId = $uploaded.id

# Strip the default 'yutu🐰' tag injected by `yutu video insert`
python "<SkillDir>\scripts\clean-yt-tags.py" --ids $videoId

# Assign playlist ($pl1v1 or $plTeam)
& yutu playlistItem insert --kind video --playlistId "$targetPlaylist" --channelId "$channelId" --kVideoId $videoId --yes

# Update metadata / thumbnail if needed
& yutu video update --id $videoId --title "<StandardTitle>" --description "<DescriptionWithChapters>" --yes
& yutu thumbnail set --videoId $videoId --file "aoe/<DDMmmYY>/<MatchingThumbName>.png" --yes
```

---

## 6. Execution Checklist

1. **Scan recordings:** Skip files containing `- aoe-editor-done`. Fast-seek (`-ss` before `-i`) every 120–180s to map matches, civs, map, facecam presence, and fluid chapter timestamps (`00:00`-relative). Discard `< 7m` games while keeping `Game <N>` numbering; flag one-sided games for user review.
2. **Create folder:** `New-Item -ItemType Directory -Path "$env:USERPROFILE\Videos\aoe\<DDMmmYY>" -Force`.
3. **Cut & verify:** Stream-copy (`-c copy`) each game; inspect `duration - 2s` (`end_verify.jpg`) to verify full post-game resolution.
4. **Generate thumbnails:** Pick live-combat/in-base-raid frame, zoom (~1.6x) excluding facecam/scores, verify named units at 1:1 zoom, check/append `previous_hooks.txt`, render two-tone non-occluding text (+ optional meme edit), save matching `.png`.
5. **Review flagged games:** Present exported clips and ask user about any flagged one-sided games before uploading.
6. **Upload, index & reorder:** Enable Keep-Awake → upload via `yutu video insert --output json` → strip `yutu🐰` via `clean-yt-tags.py --ids <VideoID>` → assign playlist → register via `reorder-aoe-schedule.ps1 -RegisterVideo` → release Keep-Awake → run `reorder-aoe-schedule.ps1`, show proposed schedule to user, and apply on approval (`-Apply`).
7. **Mark done & clean scratch:** Delete temporary scratch frames only; rename source recording with ` - aoe-editor-done`.
