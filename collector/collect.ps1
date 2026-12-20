# =====================================================================
# collect.ps1 - haalt alle bronnen op en schrijft app\data\events.json
# =====================================================================
# Gebruik (vanuit de projectmap):
#   powershell -NoProfile -ExecutionPolicy Bypass -File collector\collect.ps1
#   ... -Only spot,vera -OutFile C:\temp\test.json      (alleen deze bronnen, apart bestand)
#
# Werking:
#  1. Elke bron (collector\sources\*.ps1, behalve _*.ps1) draait in een eigen runspace,
#     maximaal -Threads tegelijk. Elke regel in toevoegen\websites.csv wordt ook een bron
#     (id web-<naam>, sjabloon sources\_website.ps1). Een reservebron (FallbackFor = '<id>' in $Source)
#     telt alleen mee als die hoofdbron in dezelfde run faalt of niets vindt.
#  2. Faalt een bron, dan worden haar evenementen van de vorige run (max. 24 uur oud)
#     overgenomen en als 'stale' gemarkeerd, plus haar uitverkochte items uit state\hidden.json.
#  3. Evenementen uit collector\state\discovered.json (AI-zoekstap, max. 36 uur oud) komen erbij.
#  4. Dubbelingen tussen bronnen worden samengevoegd (eigen site van de locatie wint), ook als
#     de tijden tot 90 minuten verschillen (zelfde plek, vergelijkbare titel).
#  5. Meerdere voorstellingen van hetzelfde op dezelfde dag en plek worden een kaart met tijden.
#  6. Uitverkocht en geannuleerd valt eruit; de rest gaat naar events.json.
# =====================================================================
param(
  [string[]]$Only,
  [string[]]$Skip,
  [int]$Days = 7,
  [int]$Threads = 6,
  [int]$TotalTimeoutSec = 1200,
  [string]$OutFile,
  [string]$DiscoveredFile,
  [string]$HiddenFile,
  [string]$LogDir
)
$ErrorActionPreference = 'Stop'
# Via powershell -File komt "-Only spot,vera" binnen als een tekst: zelf splitsen.
$Only = @($Only | ForEach-Object { "$_" -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
$Skip = @($Skip | ForEach-Object { "$_" -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
$here = $PSScriptRoot
$root = Split-Path -Parent $here
if (-not $OutFile) { $OutFile = Join-Path $root 'app\data\events.json' }
if (-not $DiscoveredFile) { $DiscoveredFile = Join-Path $here 'state\discovered.json' }
# Uitverkochte/geannuleerde items van de vorige run (niet gepubliceerd). Valt een bron uit, dan
# houden deze de kopieen bij VisitGroningen e.d. tegen.
if (-not $HiddenFile) { $HiddenFile = Join-Path $here 'state\hidden.json' }
if (-not $LogDir) { $LogDir = Join-Path $here 'out' }
$libPath = Join-Path $here 'lib.ps1'
. $libPath

$runStart = Get-NowNL
$from = Get-TodayNL
$to = $from.AddDays($Days)
Write-Host ("Verzamelen voor {0:yyyy-MM-dd} t/m {1:yyyy-MM-dd} (gestart {2:HH:mm} NL)" -f $from, $to.AddDays(-1), $runStart)

# ---------------------------------------------------------------------
# 1. Bronnen parallel draaien
# ---------------------------------------------------------------------
$allFiles = @(Get-ChildItem -Path (Join-Path $here 'sources') -Filter '*.ps1' | Where-Object { $_.Name -notlike '_*' } | Sort-Object Name)
$files = $allFiles
if ($Only) { $files = @($files | Where-Object { $Only -contains $_.BaseName }) }
if ($Skip) { $files = @($files | Where-Object { $Skip -notcontains $_.BaseName }) }

# Websites uit toevoegen\websites.csv: elke regel wordt een bron "web-<naam>" (sjabloon _website.ps1)
$webTemplate = Join-Path $here 'sources\_website.ps1'
$webJobs = [System.Collections.Generic.List[object]]::new()
$usedIds = @{}
foreach ($f in $allFiles) { $usedIds[$f.BaseName] = $true }
foreach ($row in @(Import-GvCsv (Join-Path (Get-ToevoegenDir) 'websites.csv'))) {
  if (-not (Test-GvEnabled $row['aan'])) { continue }
  if (-not (Test-GvUrl (([string]$row['url']) -replace '^webcal://', 'https://'))) { Write-Host "  websites.csv regel $($row._regel): geen geldige url, overgeslagen"; continue }
  if (-not $row['naam']) { $row['naam'] = ([Uri](([string]$row['url']) -replace '^webcal://', 'https://')).Host -replace '^www\.', '' }
  $base = 'web-' + (Get-GvSlug $row['naam'])
  $id = $base
  $n = 2
  while ($usedIds.ContainsKey($id)) { $id = "$base-$n"; $n++ }
  $usedIds[$id] = $true
  $row['_id'] = $id
  $webJobs.Add([pscustomobject]@{ Id = $id; Row = $row })
}
$webJobs = $webJobs.ToArray()
if ($Only) { $webJobs = @($webJobs | Where-Object { $Only -contains $_.Id }) }
if ($Skip) { $webJobs = @($webJobs | Where-Object { $Skip -notcontains $_.Id }) }
if (-not ($files.Count + $webJobs.Count)) { throw 'Geen bronbestanden gevonden.' }

$worker = @'
param($LibPath, $SourcePath, $FromText, $Days, $Extra)
$result = [ordered]@{
  id = $(if ($Extra -and $Extra['_id']) { $Extra['_id'] } else { [IO.Path]::GetFileNameWithoutExtension($SourcePath) }); name = $null; url = $null; priority = 1
  ok = $false; count = 0; error = $null; ms = 0; requests = 0; events = '[]'; log = ''
}
$sw = [Diagnostics.Stopwatch]::StartNew()
try {
  $SourceArgs = $Extra
  . $LibPath
  . $SourcePath
  if ($Source) {
    if ($Source.Id) { $result.id = $Source.Id }
    $result.name = $Source.Name
    $result.url = $Source.Url
    if ($Source.Priority) { $result.priority = [int]$Source.Priority }
    if ($Source.FallbackFor) { $result.fallbackFor = [string]$Source.FallbackFor }
  }
  $from = [datetime]::ParseExact($FromText, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
  $to = $from.AddDays([int]$Days)
  $events = @(Get-SourceEvents -From $from -To $to | Where-Object { $null -ne $_ -and $_.PSObject.Properties['id'] -and $_.PSObject.Properties['availability'] })
  $result.count = $events.Count
  $result.events = ConvertTo-Json -InputObject @($events) -Depth 8 -Compress
  $result.ok = $true
}
catch {
  $msg = $_.Exception.Message
  if ($_.InvocationInfo -and $_.InvocationInfo.ScriptLineNumber) { $msg += ' (regel ' + $_.InvocationInfo.ScriptLineNumber + ')' }
  $result.error = $msg
}
finally {
  $result.ms = $sw.ElapsedMilliseconds
  try { $result.requests = $script:FetchCount } catch { }
  try { $result.log = ($script:SourceLog -join "`n") } catch { }
  try { Remove-Item -LiteralPath $script:WorkDir -Recurse -Force -ErrorAction SilentlyContinue } catch { }
}
[pscustomobject]$result
'@

$iss = [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
$iss.ExecutionPolicy = [Microsoft.PowerShell.ExecutionPolicy]::Bypass
$pool = [runspacefactory]::CreateRunspacePool(1, $Threads, $iss, $Host)
$pool.Open()
$jobs = [System.Collections.Generic.List[object]]::new()
foreach ($f in $files) {
  $pm = [regex]::Match([IO.File]::ReadAllText($f.FullName), 'Priority\s*=\s*(\d+)')
  $pr = if ($pm.Success) { [int]$pm.Groups[1].Value } else { 1 }
  $ps = [powershell]::Create()
  $ps.RunspacePool = $pool
  [void]$ps.AddScript($worker).AddArgument($libPath).AddArgument($f.FullName).AddArgument($from.ToString('yyyy-MM-dd')).AddArgument($Days).AddArgument($null)
  $jobs.Add([pscustomobject]@{ Id = $f.BaseName; Priority = $pr; PS = $ps; Handle = $ps.BeginInvoke(); Done = $false; Result = $null })
}
foreach ($w in $webJobs) {
  $ps = [powershell]::Create()
  $ps.RunspacePool = $pool
  [void]$ps.AddScript($worker).AddArgument($libPath).AddArgument($webTemplate).AddArgument($from.ToString('yyyy-MM-dd')).AddArgument($Days).AddArgument($w.Row)
  $jobs.Add([pscustomobject]@{ Id = $w.Id; Priority = 8; PS = $ps; Handle = $ps.BeginInvoke(); Done = $false; Result = $null })
}

$deadline = [DateTime]::UtcNow.AddSeconds($TotalTimeoutSec)
while ($true) {
  $open = @($jobs | Where-Object { -not $_.Done })
  if (-not $open.Count) { break }
  foreach ($j in $open) {
    if ($j.Handle.IsCompleted) {
      $r = $null
      try { $r = @($j.PS.EndInvoke($j.Handle)) | Where-Object { $_ -and $_.PSObject.Properties['events'] } | Select-Object -Last 1 } catch { }
      if (-not $r) {
        $err = 'onbekende fout'
        if ($j.PS.Streams.Error.Count) { $err = $j.PS.Streams.Error[0].ToString() }
        $r = [pscustomobject]@{ id = $j.Id; name = $j.Id; url = $null; priority = $j.Priority; ok = $false; count = 0; error = $err; ms = 0; requests = 0; events = '[]'; log = '' }
      }
      $j.Result = $r
      $j.Done = $true
      $j.PS.Dispose()
      $status = if ($r.ok) { 'ok  ' } else { 'FOUT' }
      Write-Host ("  {0} {1,-18} {2,4} items {3,6:N1} s {4,4} req {5}" -f $status, $r.id, $r.count, ($r.ms / 1000), $r.requests, $(if ($r.error) { '- ' + $r.error } else { '' }))
    }
  }
  if ([DateTime]::UtcNow -gt $deadline) {
    foreach ($j in @($jobs | Where-Object { -not $_.Done })) {
      try { $j.PS.Stop() } catch { }
      $j.Result = [pscustomobject]@{ id = $j.Id; name = $j.Id; url = $null; priority = $j.Priority; ok = $false; count = 0; error = 'tijdslimiet overschreden'; ms = $TotalTimeoutSec * 1000; requests = 0; events = '[]'; log = '' }
      $j.Done = $true
      Write-Host ("  FOUT {0,-18} tijdslimiet overschreden" -f $j.Id)
    }
    break
  }
  Start-Sleep -Milliseconds 200
}
$pool.Close()
$pool.Dispose()
$results = @($jobs | ForEach-Object { $_.Result })

# logboek per bron (niet gepubliceerd; handig bij storingen)
New-Item -ItemType Directory -Force -Path $LogDir | Out-Null
$logText = New-Object System.Text.StringBuilder
foreach ($r in $results) {
  [void]$logText.AppendLine(('==== {0} ({1}) ok={2} items={3} ms={4} requests={5} {6}' -f $r.id, $r.name, $r.ok, $r.count, $r.ms, $r.requests, $r.error))
  [void]$logText.AppendLine([string]$r.log)
}
[IO.File]::WriteAllText((Join-Path $LogDir 'last-run.log'), $logText.ToString(), $script:Utf8NoBom)

# ---------------------------------------------------------------------
# 2. Ruwe evenementen verzamelen (+ vorige run bij storing, + AI-vondsten)
# ---------------------------------------------------------------------
$raw = [System.Collections.Generic.List[object]]::new()
$prio = @{}
$byId = @{}
foreach ($r in $results) { $byId[[string]$r.id] = $r }
foreach ($r in $results) {
  $prio[$r.id] = [int]$r.priority
  if (-not $r.ok) { continue }
  # Reservebron (FallbackFor): alleen gebruiken als de hoofdbron in deze run faalde of niets vond
  $fb = if ($r.PSObject.Properties['fallbackFor']) { [string]$r.fallbackFor } else { '' }
  if ($fb -and $byId.ContainsKey($fb) -and $byId[$fb].ok -and [int]$byId[$fb].count -gt 0) {
    $r | Add-Member -NotePropertyName standby -NotePropertyValue $true -Force
    Write-Host ("  reserve {0} niet gebruikt: {1} werkte" -f $r.id, $fb)
    continue
  }
  foreach ($e in @(ConvertFrom-JsonSafe $r.events)) {
    if ($null -eq $e) { continue }
    $raw.Add($e)
  }
}

$previous = $null
if (Test-Path -LiteralPath $OutFile) {
  try { $previous = ConvertFrom-JsonSafe ([IO.File]::ReadAllText($OutFile)) } catch { Write-Warning "Vorige events.json niet leesbaar: $($_.Exception.Message)" }
}
$prevHidden = $null
if (Test-Path -LiteralPath $HiddenFile) {
  try { $prevHidden = ConvertFrom-JsonSafe ([IO.File]::ReadAllText($HiddenFile)) } catch { Write-Warning "hidden.json niet leesbaar: $($_.Exception.Message)" }
}
$prevStatus = @{}
if ($previous -and $previous.sources) { foreach ($s in @($previous.sources)) { if ($s.id) { $prevStatus[[string]$s.id] = $s } } }

$nowIso = ConvertTo-IsoNL $runStart
$sourceStatus = [System.Collections.Generic.List[object]]::new()
foreach ($r in ($results | Sort-Object id)) {
  $last = $null
  if ($r.ok) { $last = $nowIso }
  elseif ($prevStatus.ContainsKey($r.id) -and $prevStatus[$r.id].lastSuccess) { $last = [string]$prevStatus[$r.id].lastSuccess }
  $carried = 0
  if (-not $r.ok -and $previous -and $last) {
    $lastDt = ConvertFrom-IsoDate $last
    if ($lastDt -and ($runStart - $lastDt).TotalHours -le 24) {
      foreach ($e in @($previous.events)) {
        if ($e -and [string]$e.source -eq $r.id) {
          $e | Add-Member -NotePropertyName stale -NotePropertyValue $true -Force
          $raw.Add($e)
          $carried++
        }
      }
      # ook de uitverkochte/geannuleerde items van die bron, zodat kopieen elders verborgen blijven
      if ($prevHidden) { foreach ($e in @($prevHidden.events)) { if ($e -and [string]$e.source -eq $r.id) { $raw.Add($e) } } }
    }
  }
  $st = [ordered]@{ id = $r.id; name = $r.name; url = $r.url; ok = [bool]$r.ok; count = [int]$r.count; ms = [int]$r.ms; requests = [int]$r.requests }
  if ($r.PSObject.Properties['standby'] -and $r.standby) { $st.count = 0; $st.note = 'reserve, niet nodig in deze run' }
  if ($r.error) { $st.error = [string]$r.error }
  if ($last) { $st.lastSuccess = $last }
  if ($carried) { $st.carriedOver = $carried }
  $sourceStatus.Add([pscustomobject]$st)
}

$discoveredCount = 0
if (Test-Path -LiteralPath $DiscoveredFile) {
  try {
    $disc = ConvertFrom-JsonSafe ([IO.File]::ReadAllText($DiscoveredFile))
    $gen = ConvertFrom-IsoDate ([string]$disc.generatedAt)
    if ($gen -and ($runStart - $gen).TotalHours -le 36) {
      foreach ($e in @($disc.events)) { if ($e) { $raw.Add($e); $discoveredCount++ } }
      $prio['ontdekt'] = 0
    }
  }
  catch { Write-Warning "discovered.json niet leesbaar: $($_.Exception.Message)" }
}

# ---------------------------------------------------------------------
# 3. Normaliseren en ontdubbelen
# ---------------------------------------------------------------------
$stopwords = @('de', 'het', 'een', 'en', 'van', 'the', 'a', 'an', 'and', 'of', 'in', 'met', 'live', 'groningen', 'tour', 'show', 'concert', 'voorstelling', 'zaal', 'grote', 'kleine', 'theater', 'presents', 'presenteert', 'feat', 'ft', 'vs', 'tegen')

function Get-NormText([string]$Text) {
  if (-not $Text) { return '' }
  $s = $Text.ToLowerInvariant().Normalize([Text.NormalizationForm]::FormD)
  $sb = New-Object System.Text.StringBuilder
  foreach ($ch in $s.ToCharArray()) {
    if ([Globalization.CharUnicodeInfo]::GetUnicodeCategory($ch) -ne [Globalization.UnicodeCategory]::NonSpacingMark) { [void]$sb.Append($ch) }
  }
  $s = [regex]::Replace($sb.ToString(), '\b(uitverkocht|sold out|extra voorstelling|try-?out|premiere|nieuw|new)\b', ' ')
  return ([regex]::Replace($s, '[^a-z0-9]+', ' ')).Trim()
}

function Get-Tokens([string]$Norm) {
  $set = New-Object 'System.Collections.Generic.HashSet[string]'
  foreach ($w in $Norm.Split(' ')) { if ($w.Length -ge 2 -and $stopwords -notcontains $w) { [void]$set.Add($w) } }
  return , $set
}

function Get-Similarity($A, $B) {
  if ($A.Norm -eq $B.Norm) { return 1.0 }
  if ($A.Norm.Length -ge 4 -and $B.Norm.Length -ge 4 -and ($A.Norm.Contains($B.Norm) -or $B.Norm.Contains($A.Norm))) { return 0.85 }
  if (-not $A.Tokens.Count -or -not $B.Tokens.Count) { return 0.0 }
  $inter = 0
  foreach ($t in $A.Tokens) { if ($B.Tokens.Contains($t)) { $inter++ } }
  $union = $A.Tokens.Count + $B.Tokens.Count - $inter
  return [double]$inter / [double]$union
}

function Test-VenueCompatible($A, $B) {
  if (-not $A.VenueTokens.Count -or -not $B.VenueTokens.Count) { return $true }
  foreach ($t in $A.VenueTokens) { if ($B.VenueTokens.Contains($t)) { return $true } }
  return $false
}

function Get-MinGapMinutes($A, $B) {
  # Kleinste tijdsverschil tussen de aanvangstijden (incl. sessies) van twee items.
  $best = [double]::MaxValue
  foreach ($x in $A.Times) { foreach ($y in $B.Times) { $d = [Math]::Abs(($x - $y).TotalMinutes); if ($d -lt $best) { $best = $d } } }
  return $best
}

function Test-VenueStrict($A, $B) {
  # Zelfde plek, en beide bronnen noemen er een.
  if (-not $A.VenueTokens.Count -or -not $B.VenueTokens.Count) { return $false }
  return (Test-VenueCompatible $A $B)
}

function Get-HiddenStub($E, [string]$Availability) {
  $s = [ordered]@{ id = [string]$E.id; source = [string]$E.source; title = [string]$E.title; start = [string]$E.start; availability = $Availability }
  foreach ($f in @('end', 'allDay', 'venue', 'category')) {
    if ($E.PSObject.Properties[$f] -and $null -ne $E.$f -and "$($E.$f)" -ne '') { $s[$f] = $E.$f }
  }
  return [pscustomobject]$s
}

$items = [System.Collections.Generic.List[object]]::new()
foreach ($e in $raw) {
  $start = ConvertFrom-IsoDate ([string]$e.start)
  if (-not $start) { continue }
  $allDay = [bool]($e.PSObject.Properties['allDay'] -and $e.allDay)
  $end = $null
  if ($e.PSObject.Properties['end'] -and $e.end) { $end = ConvertFrom-IsoDate ([string]$e.end) }
  $endCheck = if ($end) { if ($allDay) { $end.AddDays(1) } else { $end } } elseif ($allDay) { $start.AddDays(1) } else { $start }
  if ($start -ge $to -or $endCheck -lt $from) { continue }
  $src = [string]$e.source
  $p = if ($prio.ContainsKey($src)) { $prio[$src] } else { 1 }
  $norm = Get-NormText ([string]$e.title)
  $venueNorm = if ($e.PSObject.Properties['venue']) { Get-NormText ([string]$e.venue) } else { '' }
  $key = if ($allDay) { 'D' + $start.ToString('yyyyMMdd') } else { 'T' + $start.ToString('yyyyMMddHHmm') }
  $times = [System.Collections.Generic.List[datetime]]::new()
  if (-not $allDay) {
    $times.Add($start)
    if ($e.PSObject.Properties['sessions'] -and $e.sessions) {
      foreach ($s in @($e.sessions)) {
        $sd = ConvertFrom-IsoDate ([string]$s.start)
        if ($sd -and $sd.Date -eq $start.Date -and -not $times.Contains($sd)) { $times.Add($sd) }
      }
    }
  }
  $items.Add([pscustomobject]@{
      Event = $e; Prio = $p; Norm = $norm; Tokens = (Get-Tokens $norm); VenueTokens = (Get-Tokens $venueNorm)
      Key = $key; Day = $start.ToString('yyyyMMdd'); Start = $start; Times = $times; AllDay = $allDay; Src = $src
      Film = ([string]$e.category -eq 'film'); Fields = @($e.PSObject.Properties).Count; Merged = $false
    })
}

$fillFields = @('subcategory', 'end', 'venue', 'address', 'price', 'free', 'availabilityNote', 'url', 'ticketUrl', 'image', 'description', 'hours')
$availRank = @{ 'unknown' = 0; 'walkin' = 1; 'available' = 2; 'limited' = 3; 'soldout' = 4; 'cancelled' = 5 }
$merged = [System.Collections.Generic.List[object]]::new()
$dupes = 0
foreach ($grp in ($items | Group-Object Day)) {
  $list = @($grp.Group | Sort-Object @{ Expression = 'Prio'; Descending = $true }, @{ Expression = 'Fields'; Descending = $true })
  for ($i = 0; $i -lt $list.Count; $i++) {
    $a = $list[$i]
    if ($a.Merged) { continue }
    $cluster = [System.Collections.Generic.List[object]]::new()
    $cluster.Add($a)
    for ($k = $i + 1; $k -lt $list.Count; $k++) {
      $b = $list[$k]
      if ($b.Merged -or $a.AllDay -ne $b.AllDay -or $a.Film -ne $b.Film) { continue }
      if ($a.Film -and -not (Test-VenueCompatible $a $b)) { continue }
      $same = $false
      # 0 = zelfde (sessie)tijd; dagitems alleen bij dezelfde begindatum
      $gap = if ($a.AllDay) { if ($a.Key -eq $b.Key) { 0 } else { 9999 } } else { Get-MinGapMinutes $a $b }
      if ($gap -eq 0) {
        $sim = Get-Similarity $a $b
        if ($a.Film) { $same = ($sim -ge 0.8) }
        elseif ($sim -ge 0.8) { $same = $true }
        elseif ($sim -ge 0.5 -and (Test-VenueCompatible $a $b)) { $same = $true }
      }
      elseif (-not $a.AllDay -and -not $a.Film -and $a.Src -ne $b.Src -and $gap -le 90 -and (Test-VenueStrict $a $b)) {
        # Zelfde voorstelling, andere tijd bij een andere bron (bijv. 'deuren open' tegenover 'aanvang').
        # Belangrijk: zo verdwijnt ook de kopie van een voorstelling die de zaal zelf als uitverkocht meldt.
        $same = ((Get-Similarity $a $b) -ge 0.5)
      }
      if ($same) { $b.Merged = $true; $cluster.Add($b) }
    }
    $primary = $a.Event
    $ids = New-Object System.Collections.Generic.List[string]
    $ids.Add([string]$primary.source)
    if ($cluster.Count -gt 1) {
      $dupes += $cluster.Count - 1
      foreach ($o in @($cluster | Select-Object -Skip 1)) {
        $oe = $o.Event
        if (-not $ids.Contains([string]$oe.source)) { $ids.Add([string]$oe.source) }
        foreach ($fld in $fillFields) {
          if (-not $primary.PSObject.Properties[$fld] -and $oe.PSObject.Properties[$fld] -and $null -ne $oe.$fld -and "$($oe.$fld)" -ne '') {
            $primary | Add-Member -NotePropertyName $fld -NotePropertyValue $oe.$fld -Force
          }
        }
        # Beschikbaarheid: de primaire (hoogste prioriteit) bron is leidend, tenzij die niets weet
        # of een even betrouwbare bron 'uitverkocht'/'geannuleerd' meldt.
        $pa = [string]$primary.availability; $oa = [string]$oe.availability
        if ($pa -eq 'unknown' -and $oa -ne 'unknown') { $primary.availability = $oa }
        elseif ($o.Prio -ge $a.Prio -and $availRank[$oa] -gt $availRank[$pa] -and $availRank[$oa] -ge 4) { $primary.availability = $oa }
      }
    }
    if ($ids.Count -gt 1) { $primary | Add-Member -NotePropertyName sources -NotePropertyValue $ids.ToArray() -Force }
    elseif ($primary.PSObject.Properties['sources']) { $primary.PSObject.Properties.Remove('sources') }
    $merged.Add($primary)
  }
}

# Losse voorstellingen van dezelfde bron met dezelfde titel, plek en dag -> een kaart met tijden.
$bestRank = @{ 'cancelled' = 0; 'soldout' = 1; 'unknown' = 2; 'walkin' = 3; 'limited' = 4; 'available' = 5 }
$groups = [ordered]@{}
$n = 0
foreach ($e in $merged) {
  $n++
  $gk = "los$n"
  $isAllDay = [bool]($e.PSObject.Properties['allDay'] -and $e.allDay)
  $hasSessions = [bool]($e.PSObject.Properties['sessions'] -and $e.sessions)
  if (-not $isAllDay -and -not $hasSessions) {
    $st = ConvertFrom-IsoDate ([string]$e.start)
    $vn = if ($e.PSObject.Properties['venue']) { Get-NormText ([string]$e.venue) } else { '' }
    if ($st) { $gk = '{0}|{1}|{2}|{3}' -f [string]$e.source, (Get-NormText ([string]$e.title)), $vn, $st.ToString('yyyyMMdd') }
  }
  if (-not $groups.Contains($gk)) { $groups[$gk] = [System.Collections.Generic.List[object]]::new() }
  $groups[$gk].Add($e)
}
$grouped = [System.Collections.Generic.List[object]]::new()
foreach ($g in $groups.Values) {
  if ($g.Count -eq 1) { $grouped.Add($g[0]); continue }
  $parts = @($g | Sort-Object { [string]$_.start })
  $base = $parts[0]
  $sess = [System.Collections.Generic.List[object]]::new()
  $srcIds = New-Object System.Collections.Generic.List[string]
  $best = 'cancelled'
  $notes = @{}
  foreach ($x in $parts) {
    $xa = [string]$x.availability
    $s = [ordered]@{ start = [string]$x.start; availability = $xa }
    $tu = if ($x.PSObject.Properties['ticketUrl'] -and $x.ticketUrl) { [string]$x.ticketUrl } elseif ($x.PSObject.Properties['url'] -and $x.url) { [string]$x.url } else { '' }
    if ($tu) { $s.ticketUrl = $tu }
    $sess.Add([pscustomobject]$s)
    if ($bestRank.ContainsKey($xa) -and $bestRank[$xa] -gt $bestRank[$best]) { $best = $xa }
    $notes[[string]$x.availabilityNote] = $true
    $xs = if ($x.PSObject.Properties['sources'] -and $x.sources) { @($x.sources) } else { @([string]$x.source) }
    foreach ($sid in $xs) { if ($sid -and -not $srcIds.Contains([string]$sid)) { $srcIds.Add([string]$sid) } }
  }
  $base | Add-Member -NotePropertyName sessions -NotePropertyValue $sess.ToArray() -Force
  $base.availability = $best
  if ($notes.Count -gt 1 -and $base.PSObject.Properties['availabilityNote']) { $base.PSObject.Properties.Remove('availabilityNote') }
  if ($srcIds.Count -gt 1) { $base | Add-Member -NotePropertyName sources -NotePropertyValue $srcIds.ToArray() -Force }
  $grouped.Add($base)
}

# ---------------------------------------------------------------------
# 4. Filteren: uitverkocht, geannuleerd, zonder vrije sessies
# ---------------------------------------------------------------------
$hiddenSold = 0; $hiddenCancel = 0
$hiddenStubs = [System.Collections.Generic.List[object]]::new()
$final = [System.Collections.Generic.List[object]]::new()
foreach ($e in $grouped) {
  $av = [string]$e.availability
  if ($av -eq 'soldout') { $hiddenSold++; $hiddenStubs.Add((Get-HiddenStub $e 'soldout')); continue }
  if ($av -eq 'cancelled') { $hiddenCancel++; $hiddenStubs.Add((Get-HiddenStub $e 'cancelled')); continue }
  if ($e.PSObject.Properties['sessions'] -and $e.sessions) {
    $open = @($e.sessions | Where-Object { $_ -and [string]$_.availability -ne 'soldout' -and [string]$_.availability -ne 'cancelled' } | Sort-Object start)
    if (-not $open.Count) { $hiddenSold++; $hiddenStubs.Add((Get-HiddenStub $e 'soldout')); continue }
    $e.sessions = $open
    if (-not ($e.PSObject.Properties['allDay'] -and $e.allDay)) { $e.start = [string]$open[0].start }
  }
  $final.Add($e)
}
$sorted = @($final | Sort-Object @{ Expression = { [string]$_.start } }, @{ Expression = { [string]$_.title } })

# ---------------------------------------------------------------------
# 5. Wegschrijven
# ---------------------------------------------------------------------
$out = [ordered]@{
  version = 1
  generatedAt = $nowIso
  timezone = 'Europe/Amsterdam'
  from = $from.ToString('yyyy-MM-dd')
  to = $to.AddDays(-1).ToString('yyyy-MM-dd')
  counts = [ordered]@{ events = $sorted.Count; hiddenSoldOut = $hiddenSold; hiddenCancelled = $hiddenCancel; duplicatesMerged = $dupes; discovered = $discoveredCount }
  sources = $sourceStatus.ToArray()
  events = $sorted
}
$json = ConvertTo-Json -InputObject ([pscustomobject]$out) -Depth 10 -Compress
New-Item -ItemType Directory -Force -Path (Split-Path -Parent $OutFile) | Out-Null
[IO.File]::WriteAllText($OutFile, $json, $script:Utf8NoBom)
if (-not $Only -and -not $Skip) {
  $hid = [ordered]@{ generatedAt = $nowIso; events = $hiddenStubs.ToArray() }
  New-Item -ItemType Directory -Force -Path (Split-Path -Parent $HiddenFile) | Out-Null
  [IO.File]::WriteAllText($HiddenFile, (ConvertTo-Json -InputObject ([pscustomobject]$hid) -Depth 6 -Compress), $script:Utf8NoBom)
}
Remove-Item -LiteralPath $script:WorkDir -Recurse -Force -ErrorAction SilentlyContinue

$okCount = @($sourceStatus | Where-Object { $_.ok }).Count
Write-Host ''
Write-Host ("Klaar: {0} evenementen ({1} uitverkocht en {2} geannuleerd verborgen, {3} dubbelingen samengevoegd, {4} via AI-zoekstap)." -f $sorted.Count, $hiddenSold, $hiddenCancel, $dupes, $discoveredCount)
Write-Host ("Bronnen: {0} van {1} gelukt. Bestand: {2} ({3:N0} KB)" -f $okCount, $sourceStatus.Count, $OutFile, ((Get-Item -LiteralPath $OutFile).Length / 1KB))
$failed = @($sourceStatus | Where-Object { -not $_.ok })
if ($failed.Count) { Write-Host ('Mislukt: ' + (($failed | ForEach-Object { $_.id }) -join ', ')) }
