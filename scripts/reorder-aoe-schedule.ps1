<#
.SYNOPSIS
    AoE Video Priority & Rescheduling Tool
.DESCRIPTION
    Manages AoE video priorities and YouTube publishing schedules using video_priority.json:
    - Registers newly cut clips with priorities (Default 5 for facecam, 1 for no-facecam, 0 for lowest backlog, 6-10 promoted)
    - Verifies live YouTube release statuses and automatically prunes released (public) videos
    - Reorders pending scheduled releases on YouTube so prioritized videos claim prime-time slots and backlog videos are bumped back
    - Updates YouTube video publishAt dates and strips re-injected yutu tags
#>
param(
    [Parameter(Mandatory=$false)]
    [switch]$Apply = $false,

    [Parameter(Mandatory=$false)]
    [switch]$CleanOnly = $false, # Only prune released videos from video_priority.json without rescheduling

    [Parameter(Mandatory=$false)]
    [string]$StartDate = "", # First prime slot date in ET (YYYY-MM-DD). If omitted, auto-detected.

    [Parameter(Mandatory=$false)]
    [string]$TimeZoneId = "Eastern Standard Time", # Windows TZ ID for America/New_York (ET)

    [Parameter(Mandatory=$false)]
    [string]$RegisterVideo = "", # Path to newly cut .mp4 to register into priority index

    [Parameter(Mandatory=$false)]
    [string]$YTId = "", # YouTube video ID if registering

    [Parameter(Mandatory=$false)]
    [bool]$HasFacecam = $true, # Whether the registered video has facecam

    [Parameter(Mandatory=$false)]
    [int]$Priority = -1, # Explicit priority override (-1 = auto: 5 if facecam, 1 if no facecam)

    [Parameter(Mandatory=$false)]
    [string]$PriorityFile = "$env:USERPROFILE\Videos\yt-uploader\video_priority.json"
)

$ErrorActionPreference = "Stop"

# Ensure environment variables for yutu
Set-Location -Path "$env:USERPROFILE\Videos"
$env:YUTU_ROOT = "$env:USERPROFILE\Videos"
$env:YUTU_CREDENTIAL = "yt-uploader/client_secrets.json"
$env:YUTU_CACHE_TOKEN = "yt-uploader/youtube.token.json"

function ConvertFrom-JsonArray([string]$json) {
    if (-not $json -or -not $json.Trim()) { return @() }
    $parsed = $json | ConvertFrom-Json
    if ($null -eq $parsed) { return @() }
    if ($parsed -is [System.Array]) { return $parsed }
    return @($parsed)
}

# Load or initialize JSON list
$items = @()
if (Test-Path $PriorityFile) {
    $raw = Get-Content -Raw $PriorityFile -Encoding UTF8
    $items = @(ConvertFrom-JsonArray $raw)
}

# --- Action: Register Video ---
if ($RegisterVideo) {
    if (-not (Test-Path $RegisterVideo)) {
        Write-Error "Video file not found: $RegisterVideo"
        exit 1
    }

    $fileItem = Get-Item $RegisterVideo
    $fileName = $fileItem.Name
    $hash = (Get-FileHash $fileItem.FullName -Algorithm SHA256).Hash.ToUpper()

    # Determine relative path relative to Videos\aoe or Videos
    $relPath = $fileItem.FullName
    $videosAoe = Join-Path $env:USERPROFILE "Videos\aoe"
    $videosRoot = Join-Path $env:USERPROFILE "Videos"
    if ($relPath.StartsWith($videosAoe, [System.StringComparison]::OrdinalIgnoreCase)) {
        $relPath = $relPath.Substring($videosAoe.Length).TrimStart('\', '/')
    } elseif ($relPath.StartsWith($videosRoot, [System.StringComparison]::OrdinalIgnoreCase)) {
        $relPath = $relPath.Substring($videosRoot.Length).TrimStart('\', '/')
    }

    $relParts = $relPath -split '[\\/]'
    $session = if ($relParts.Count -gt 1) { $relParts[0] } else { "" }
    $prio = if ($Priority -ge 0) { $Priority } elseif ($HasFacecam) { 5 } else { 1 }

    $existing = @($items | Where-Object {
        ($_.Hash -and $_.Hash.ToUpper() -eq $hash) -or
        ($YTId -and $_.YTId -eq $YTId) -or
        $_.FileName -eq $fileName
    })
    if ($existing.Count -gt 0) {
        foreach ($e in $existing) {
            $e.Priority = $prio
            $e.Facecam = [bool]$HasFacecam
            if ($YTId) { $e.YTId = $YTId }
            $e.Hash = $hash
            $e.RelPath = $relPath
            $e.Session = $session
            Write-Host "Updated registered video: $fileName (Priority: $prio, YTId: $($e.YTId))" -ForegroundColor Cyan
        }
    } else {
        $newEntry = [PSCustomObject]@{
            Priority = $prio
            FileName = $fileName
            Session = $session
            YTId = $YTId
            Facecam = [bool]$HasFacecam
            Hash = $hash
            RelPath = $relPath
        }
        $items += $newEntry
        Write-Host "Registered new video: $fileName (Priority: $prio, YTId: $YTId)" -ForegroundColor Green
    }

    # Save to PriorityFile as JSON array even when count == 1
    ConvertTo-Json -InputObject @($items) -Depth 4 | Set-Content -Path $PriorityFile -Encoding UTF8

    if (-not $Apply) {
        Write-Host "Video registered successfully in $PriorityFile. Run reorder-aoe-schedule.ps1 to review schedule or -Apply to update YouTube." -ForegroundColor Yellow
        return
    }
}

if ($items.Count -eq 0) {
    Write-Warning "No videos found in $PriorityFile."
    return
}

# --- Dynamic Schedule & Live YouTube Inspection ---
Write-Host "Inspecting live status of scheduled YouTube videos..." -ForegroundColor Cyan
$liveStatusMap = @{}
$allYTIds = @($items | Where-Object { $_.YTId } | ForEach-Object { $_.YTId })

if ($allYTIds.Count -gt 0) {
    # Query in batches of 50
    for ($i = 0; $i -lt $allYTIds.Count; $i += 50) {
        $batch = $allYTIds[$i..([Math]::Min($i + 49, $allYTIds.Count - 1))]
        $batchIds = $batch -join ","
        try {
            $jsonStr = & yutu video list "--ids=$batchIds" --parts status --output json | Out-String
            foreach ($v in (ConvertFrom-JsonArray $jsonStr)) {
                $liveStatusMap[$v.id] = $v.status
            }
        } catch {
            Write-Warning "Failed to query live status for batch: $_"
        }
    }
}

# --- Check & Prune Released Videos from Priority Index (Verified on YouTube) ---
$releasedItems = @()
foreach ($item in $items) {
    if ($item.YTId -and $liveStatusMap.ContainsKey($item.YTId)) {
        $st = $liveStatusMap[$item.YTId]
        # Never assume: Only prune if confirmed public by YouTube API
        if ($st.privacyStatus -eq "public") {
            $releasedItems += $item
        }
    }
}

if ($releasedItems.Count -gt 0) {
    Write-Host "`nFound $($releasedItems.Count) video(s) already released (public) on YouTube. Cleaning up from $PriorityFile..." -ForegroundColor Cyan
    $releasedIds = @($releasedItems | Where-Object { $_.YTId } | ForEach-Object { $_.YTId })
    foreach ($rel in $releasedItems) {
        Write-Host "  - Pruned released video: $($rel.FileName) (YTId: $($rel.YTId)) [Live YouTube Status: Public]" -ForegroundColor Green
    }

    # Prune from $items and update PriorityFile as JSON array
    $items = @($items | Where-Object { -not $_.YTId -or ($releasedIds -notcontains $_.YTId) })
    ConvertTo-Json -InputObject @($items) -Depth 4 | Set-Content -Path $PriorityFile -Encoding UTF8
    Write-Host "Priority index cleaned up: $($releasedItems.Count) released video(s) removed.`n" -ForegroundColor Green
} else {
    Write-Host "Live verification: All checked videos remain unreleased (private) on YouTube. Nothing to prune." -ForegroundColor Gray
}

if ($CleanOnly) {
    Write-Host "CleanOnly specified. Exiting without rescheduling." -ForegroundColor Yellow
    return
}

# --- Filter Only Pending Scheduled Videos ---
$nowUtc = [DateTimeOffset]::UtcNow
$pendingItems = @()

foreach ($item in $items) {
    if (-not $item.YTId) {
        $pendingItems += [PSCustomObject]@{
            Item = $item
            CurrentPublishAt = $null
            IsPending = $true
        }
        continue
    }

    if (-not $liveStatusMap.ContainsKey($item.YTId)) {
        Write-Warning "Video $($item.YTId) ($($item.FileName)) was not found on YouTube (deleted or inaccessible); skipping reschedule."
        continue
    }

    $st = $liveStatusMap[$item.YTId]
    if ($st.privacyStatus -eq "public") {
        continue
    }
    if ($st.publishAt) {
        $pubDate = [DateTimeOffset]::Parse($st.publishAt, [System.Globalization.CultureInfo]::InvariantCulture).ToUniversalTime()
        if ($pubDate -lt $nowUtc) {
            Write-Warning "Video $($item.YTId) ($($item.FileName)) has past publishAt ($($st.publishAt)) while still $($st.privacyStatus); skipping."
            continue
        }
        $pendingItems += [PSCustomObject]@{
            Item = $item
            CurrentPublishAt = $st.publishAt
            IsPending = $true
        }
        continue
    }

    $pendingItems += [PSCustomObject]@{
        Item = $item
        CurrentPublishAt = $null
        IsPending = $true
    }
}

if ($pendingItems.Count -eq 0) {
    Write-Host "No pending scheduled videos found to reschedule." -ForegroundColor Green
    return
}

# --- Dynamic ET Slot Generation (Mon-Fri 15:00 ET, Sat-Sun 11:00 ET; missed-slot recovery >=8h & outside 02:00-06:00 ET) ---
$etTz = [System.TimeZoneInfo]::FindSystemTimeZoneById($TimeZoneId)

function Convert-EtToUtc([DateTime]$etUnspecified) {
    $unspecified = [DateTime]::SpecifyKind($etUnspecified, [DateTimeKind]::Unspecified)
    $utcDt = [System.TimeZoneInfo]::ConvertTimeToUtc($unspecified, $etTz)
    return [DateTimeOffset]::new($utcDt, [TimeSpan]::Zero)
}

function Convert-UtcToEt([DateTimeOffset]$utcInstant) {
    return [System.TimeZoneInfo]::ConvertTime($utcInstant, $etTz)
}

function Get-PrimeSlotEt([DateTime]$etDate) {
    $d = $etDate.Date
    if ($d.DayOfWeek -eq [DayOfWeek]::Saturday -or $d.DayOfWeek -eq [DayOfWeek]::Sunday) {
        return $d.AddHours(11)
    }
    return $d.AddHours(15)
}

$recentPublicUtc = @()
try {
    $chJson = & yutu channel list --for mine --parts contentDetails --output json | Out-String
    $ch = @(ConvertFrom-JsonArray $chJson)
    if ($ch.Count -gt 0) {
        $uploadsId = $ch[0].contentDetails.relatedPlaylists.uploads
        if ($uploadsId) {
            $plJson = & yutu playlistItem list --playlistId $uploadsId --parts contentDetails --maxResults 15 --output json | Out-String
            $recentIds = @((ConvertFrom-JsonArray $plJson) | ForEach-Object { $_.contentDetails.videoId } | Where-Object { $_ }) -join ","
            if ($recentIds) {
                $recentJson = & yutu video list "--ids=$recentIds" --parts snippet,status --output json | Out-String
                foreach ($rv in (ConvertFrom-JsonArray $recentJson)) {
                    if ($rv.status.privacyStatus -eq "public" -and $rv.snippet.publishedAt) {
                        $pubInstant = [DateTimeOffset]::Parse($rv.snippet.publishedAt, [System.Globalization.CultureInfo]::InvariantCulture).ToUniversalTime()
                        $recentPublicUtc += $pubInstant
                    }
                }
            }
        }
    }
} catch {
    Write-Warning "Could not inspect recent public uploads: $_"
}

$nowEt = Convert-UtcToEt $nowUtc
$todayEt = $nowEt.Date

# Determine upcoming prime slots (prime slots never move)
$primeStartEt = if ($StartDate) {
    [DateTime]::ParseExact($StartDate, "yyyy-MM-dd", [System.Globalization.CultureInfo]::InvariantCulture).Date
} else {
    $todayEt
}

$primeSlots = @()
$scanDate = $primeStartEt
$neededPrimes = $pendingItems.Count + 3
while ($primeSlots.Count -lt $neededPrimes) {
    $pEt = Get-PrimeSlotEt $scanDate
    $pUtc = Convert-EtToUtc $pEt
    $tooCloseToPublic = $false
    foreach ($pubUtc in $recentPublicUtc) {
        if ([Math]::Abs(($pUtc - $pubUtc).TotalHours) -lt 8.0) {
            $tooCloseToPublic = $true
            break
        }
    }
    if ($pUtc -ge $nowUtc.AddMinutes(5) -and (-not $tooCloseToPublic)) {
        $primeSlots += [PSCustomObject]@{
            EtTime      = (Convert-UtcToEt $pUtc)
            UtcInstant  = $pUtc
            IsImmediate = $false
            Kind        = "PRIME"
        }
    }
    $scanDate = $scanDate.AddDays(1)
}

# Check if the most recent past prime slot passed without an upload (skip if -StartDate manually given)
$candidateSlots = @() + $primeSlots
if (-not $StartDate) {
    $todayPrimeEt = Get-PrimeSlotEt $todayEt
    $todayPrimeUtc = Convert-EtToUtc $todayPrimeEt
    $latestPastPrimeEt = if ($todayPrimeUtc -le $nowUtc) { $todayPrimeEt } else { Get-PrimeSlotEt ($todayEt.AddDays(-1)) }
    $latestPastPrimeUtc = Convert-EtToUtc $latestPastPrimeEt

    $latestCovered = $false
    foreach ($pubUtc in $recentPublicUtc) {
        if ($pubUtc -ge $latestPastPrimeUtc -or [Math]::Abs(($pubUtc - $latestPastPrimeUtc).TotalHours) -lt 8.0) {
            $latestCovered = $true
            break
        }
    }

    if (-not $latestCovered) {
        # Find earliest recovery time >= nowEt outside 02:00-06:00 ET and >= 8h from all recent public & upcoming prime slots
        $candEt = [DateTimeOffset]::new($nowEt.Year, $nowEt.Month, $nowEt.Day, $nowEt.Hour, $nowEt.Minute, 0, $nowEt.Offset)
        if ($nowEt.Second -gt 0) { $candEt = $candEt.AddMinutes(1) }

        $allBlockers = @($recentPublicUtc) + @($primeSlots | ForEach-Object { $_.UtcInstant })
        for ($iter = 0; $iter -lt 200; $iter++) {
            $tod = $candEt.TimeOfDay
            if ($tod -ge [TimeSpan]::new(2, 0, 0) -and $tod -lt [TimeSpan]::new(6, 0, 0)) {
                $candUtc = Convert-EtToUtc ([DateTime]::new($candEt.Year, $candEt.Month, $candEt.Day, 6, 0, 0))
                $candEt = Convert-UtcToEt $candUtc
                continue
            }
            $candUtc = Convert-EtToUtc $candEt
            $conflict = $null
            foreach ($bUtc in $allBlockers) {
                if ([Math]::Abs(($candUtc - $bUtc).TotalHours) -lt 8.0) {
                    if ($null -eq $conflict -or $bUtc -lt $conflict) {
                        $conflict = $bUtc
                    }
                }
            }
            if ($null -ne $conflict) {
                $candUtc = $conflict.AddHours(8)
                $candEt = Convert-UtcToEt $candUtc
                continue
            }
            break
        }

        $candUtc = Convert-EtToUtc $candEt
        $isImm = ($candUtc -le $nowUtc.AddMinutes(2))
        $candidateSlots += [PSCustomObject]@{
            EtTime      = $candEt
            UtcInstant  = $candUtc
            IsImmediate = $isImm
            Kind        = "CATCHUP"
        }
        Write-Host "Missed prime slot detected ($($latestPastPrimeEt.ToString('yyyy-MM-dd HH:mm')) ET); earliest recovery slot: $($candEt.ToString('yyyy-MM-dd HH:mm')) ET$(if($isImm){' [IMMEDIATE]'})." -ForegroundColor Yellow
    }
}

$orderedSlots = @($candidateSlots | Sort-Object { $_.UtcInstant })

function Get-SortDate([string]$relPath, [string]$session = "") {
    $candidates = @()
    if ($relPath) { $candidates += ($relPath -split '[\\/]')[0] }
    if ($session) { $candidates += $session }
    foreach ($folder in $candidates) {
        try {
            return [DateTime]::ParseExact($folder, "ddMMMyy", [System.Globalization.CultureInfo]::InvariantCulture)
        } catch {}
    }
    return [DateTime]::MinValue
}

function Get-GameNum([string]$relPath) {
    if ($relPath -match 'Game\s+(\d+)') {
        return [int]$Matches[1]
    }
    return 999
}

# Sort items:
# 1. Priority descending (10 down to 0)
# 2. Chronological date of session
# 3. Game number
$sortedPending = $pendingItems | Sort-Object -Property @{Expression = { $_.Item.Priority }; Descending = $true}, `
                                                       @{Expression = { Get-SortDate $_.Item.RelPath $_.Item.Session }; Descending = $false}, `
                                                       @{Expression = { Get-GameNum $_.Item.RelPath }; Descending = $false}

$schedulePlan = @()
for ($idx = 0; $idx -lt $sortedPending.Count; $idx++) {
    $p = $sortedPending[$idx]
    $item = $p.Item
    $slot = $orderedSlots[$idx]
    $newInstant = $slot.UtcInstant
    $newPublishAt = if ($slot.IsImmediate) { "IMMEDIATE (public)" } else { $newInstant.ToString("yyyy-MM-ddTHH:mm:ssZ", [System.Globalization.CultureInfo]::InvariantCulture) }
    $slotEtLabel = $slot.EtTime.ToString("yyyy-MM-dd HH:mm ddd 'ET'", [System.Globalization.CultureInfo]::InvariantCulture)

    $status = "UNCHANGED"
    if ($slot.IsImmediate) {
        $status = "PUBLISH_NOW"
    } elseif (-not $p.CurrentPublishAt) {
        $status = "NEW"
    } else {
        $curInstant = [DateTimeOffset]::Parse($p.CurrentPublishAt, [System.Globalization.CultureInfo]::InvariantCulture).ToUniversalTime()
        if ($curInstant -ne $newInstant) {
            $status = "MOVE"
        }
    }

    $sessionLabel = if ($item.Session) {
        $item.Session
    } elseif ($item.RelPath -and ($item.RelPath -match '[\\/]')) {
        ($item.RelPath -split '[\\/]')[0]
    } else {
        "Unknown"
    }

    $schedulePlan += [PSCustomObject]@{
        Priority = $item.Priority
        Facecam = if ($null -ne $item.Facecam) { if ($item.Facecam) { "YES" } else { "NO" } } elseif ($item.Priority -ge 5) { "YES" } else { "NO" }
        Slot = $slot.Kind
        ScheduleET = $slotEtLabel
        CurrentPublishAt = $p.CurrentPublishAt
        NewPublishAt = $newPublishAt
        IsImmediate = $slot.IsImmediate
        Status = $status
        YTId = $item.YTId
        FileName = $item.FileName
        Session = $sessionLabel
    }
}

Write-Host "`n=== Proposed Video Publishing Schedule (America/New_York ET) ===" -ForegroundColor Cyan
$schedulePlan | Format-Table -Property Priority, Facecam, Slot, ScheduleET, NewPublishAt, Status, YTId, Session, FileName -AutoSize

$moves = @($schedulePlan | Where-Object { $_.Status -ne "UNCHANGED" -and $_.YTId })
$color = if ($moves.Count -gt 0) { "Yellow" } else { "Green" }
Write-Host "Total pending videos: $($schedulePlan.Count) | Updates needed: $($moves.Count)" -ForegroundColor $color

if (-not $Apply) {
    Write-Host "`n[DRY RUN] No changes were made to YouTube." -ForegroundColor Yellow
    Write-Host "Run with -Apply to update YouTube video publish dates." -ForegroundColor Yellow
    return
}

if ($moves.Count -eq 0) {
    Write-Host "`nAll videos are already scheduled with the correct dates! No YouTube updates required." -ForegroundColor Green
    return
}

Write-Host "`nApplying schedule changes to YouTube..." -ForegroundColor Green
if (-not ([System.Management.Automation.PSTypeName]'SystemSleep.PowerHelper').Type) {
    $sig = '[DllImport("kernel32.dll", SetLastError=true)] public static extern int SetThreadExecutionState(int esFlags);'
    Add-Type -MemberDefinition $sig -Name 'PowerHelper' -Namespace 'SystemSleep'
}
[SystemSleep.PowerHelper]::SetThreadExecutionState([int]0x80000001) | Out-Null

try {
    $movedIds = @()
    $publishedNowIds = @()
    foreach ($entry in $moves) {
        if ($entry.IsImmediate) {
            Write-Host "Publishing immediately ($($entry.YTId) $($entry.FileName)) -> PUBLIC [was $($entry.CurrentPublishAt)]"
            & yutu video update --id $entry.YTId --privacy public --yes
            if ($LASTEXITCODE -eq 0) {
                $movedIds += $entry.YTId
                $publishedNowIds += $entry.YTId
            } else {
                Write-Warning "yutu video update failed for $($entry.YTId) (exit code $LASTEXITCODE)"
            }
        } else {
            Write-Host "Updating $($entry.YTId) ($($entry.FileName)) -> $($entry.ScheduleET) ($($entry.NewPublishAt)) [was $($entry.CurrentPublishAt)]"
            & yutu video update --id $entry.YTId --privacy private --publishAt $entry.NewPublishAt --yes
            if ($LASTEXITCODE -eq 0) {
                $movedIds += $entry.YTId
            } else {
                Write-Warning "yutu video update failed for $($entry.YTId) (exit code $LASTEXITCODE)"
            }
        }
    }

    if ($publishedNowIds.Count -gt 0) {
        $items = @($items | Where-Object { -not $_.YTId -or ($publishedNowIds -notcontains $_.YTId) })
        ConvertTo-Json -InputObject @($items) -Depth 4 | Set-Content -Path $PriorityFile -Encoding UTF8
    }

    if ($movedIds.Count -gt 0) {
        $cleanScript = Join-Path $PSScriptRoot "clean-yt-tags.py"
        if (Test-Path $cleanScript) {
            Write-Host "Stripping yutu tag from $($movedIds.Count) rescheduled video(s)..." -ForegroundColor Cyan
            & python $cleanScript --ids ($movedIds -join ",")
        }
    }

    Write-Host "All schedule updates applied successfully!" -ForegroundColor Green
} finally {
    [SystemSleep.PowerHelper]::SetThreadExecutionState([int]0x80000000) | Out-Null
}
