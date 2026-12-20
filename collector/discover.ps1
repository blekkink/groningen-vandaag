# =====================================================================
# discover.ps1 - AI-zoekstap: Claude zoekt (web search + web fetch) naar evenementen in Groningen
# die de vaste bronnen missen, controleert beschikbaarheid en schrijft collector\state\discovered.json
# (niet gepubliceerd; bevat ook model en kosten).
# collect.ps1 voegt die vondsten (max. 36 uur oud) daarna samen met de rest.
# =====================================================================
# Vereist:   omgevingsvariabele ANTHROPIC_API_KEY (op GitHub: repository secret).
# Optioneel: GV_MODEL         (standaard claude-opus-5-5; goedkoper: claude-haiku-5-5)
#            GV_EFFORT        (standaard medium)
#            GV_MAX_SEARCHES  (standaard 12)   GV_MAX_FETCHES (standaard 15)
# Draait hooguit 1x per dag (vanaf 06:00 NL), tenzij -Force.
# Gebruik:   powershell -NoProfile -ExecutionPolicy Bypass -File collector\discover.ps1 [-Force]
# =====================================================================
param(
  [switch]$Force,
  [switch]$DryRun,   # schrijft alleen het API-verzoek naar collector\out\discover-request.json (geen sleutel of kosten nodig)
  [string]$EventsFile,
  [string]$OutFile,
  [int]$Days = 2
)
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$root = Split-Path -Parent $here
if (-not $EventsFile) { $EventsFile = Join-Path $root 'app\data\events.json' }
if (-not $OutFile) { $OutFile = Join-Path $root 'collector\state\discovered.json' }
. (Join-Path $here 'lib.ps1')
$Source = @{ Id = 'ontdekt'; Name = 'AI-zoekstap (Claude)'; Url = 'https://www.anthropic.com'; Priority = 0 }

$apiKey = $env:ANTHROPIC_API_KEY
if (-not $apiKey -and -not $DryRun) { Write-Host 'AI-zoekstap overgeslagen: geen ANTHROPIC_API_KEY ingesteld.'; exit 0 }
if ($DryRun) { $Force = $true }

$model = if ($env:GV_MODEL) { $env:GV_MODEL } else { 'claude-opus-5-5' }
$effort = if ($env:GV_EFFORT) { $env:GV_EFFORT } else { 'medium' }
$maxSearches = if ($env:GV_MAX_SEARCHES) { [int]$env:GV_MAX_SEARCHES } else { 12 }
$maxFetches = if ($env:GV_MAX_FETCHES) { [int]$env:GV_MAX_FETCHES } else { 15 }
$now = Get-NowNL
$today = $now.Date
$nl = [Globalization.CultureInfo]::GetCultureInfo('nl-NL')

if (-not $Force) {
  if ($now.Hour -lt 6) { Write-Host 'AI-zoekstap overgeslagen: pas vanaf 06:00.'; exit 0 }
  if (Test-Path -LiteralPath $OutFile) {
    try {
      $prev = ConvertFrom-JsonSafe ([IO.File]::ReadAllText($OutFile))
      $prevGen = ConvertFrom-IsoDate ([string]$prev.generatedAt)
      if ($prevGen -and $prevGen.Date -eq $today) { Write-Host ("AI-zoekstap overgeslagen: vandaag al gedaan ({0:HH:mm})." -f $prevGen); exit 0 }
    }
    catch { }
  }
}

# ---------------------------------------------------------------------
# Context: wat de app al weet
# ---------------------------------------------------------------------
$known = New-Object System.Collections.Generic.List[string]
$sourceNames = New-Object System.Collections.Generic.List[string]
$rangeEnd = $today.AddDays($Days)
if (Test-Path -LiteralPath $EventsFile) {
  $data = ConvertFrom-JsonSafe ([IO.File]::ReadAllText($EventsFile))
  foreach ($s in @($data.sources)) { if ($s -and $s.name) { $sourceNames.Add([string]$s.name) } }
  $films = @{}
  foreach ($e in @($data.events)) {
    if (-not $e) { continue }
    $st = ConvertFrom-IsoDate ([string]$e.start)
    if (-not $st -or $st -ge $rangeEnd) { continue }
    $allDay = [bool]($e.PSObject.Properties['allDay'] -and $e.allDay)
    $en = if ($e.PSObject.Properties['end'] -and $e.end) { ConvertFrom-IsoDate ([string]$e.end) } else { $st }
    if ($allDay -and $en) { $en = $en.AddDays(1) }
    if ($en -lt $today) { continue }
    $venue = if ($e.PSObject.Properties['venue']) { [string]$e.venue } else { '' }
    if ([string]$e.category -eq 'film') {
      $k = "film: $($e.title) @ $venue"
      if (-not $films.ContainsKey($k)) { $films[$k] = $true; $known.Add($k) }
      continue
    }
    $when = if ($allDay) { 'doorlopend' } else { $st.ToString('dd-MM HH:mm') }
    $known.Add("$when | $($e.title) @ $venue")
  }
}
if ($known.Count -gt 400) { $known = [System.Collections.Generic.List[string]]@($known | Select-Object -First 400) }

$dayNames = @()
for ($i = 0; $i -lt $Days; $i++) { $dayNames += $today.AddDays($i).ToString('dddd d MMMM yyyy', $nl) }
$daysText = $dayNames -join ' en '

$system = @"
You are the research assistant of "Vandaag in Groningen", an app that shows people what they can spontaneously do today and tomorrow in the city of Groningen (the Netherlands).

Your job: use web search and web fetch to find events in the city of Groningen on $daysText that the app does not know yet and that people can still attend.

What counts: concerts and live music (also small gigs in cafes and pubs), theatre, comedy, club nights and parties, markets, fairs, festivals, events on squares (Grote Markt, Vismarkt, A-Kerkhof, Ebbingekwartier and others) and in parks (Noorderplantsoen, Stadspark), public lectures and debates (University of Groningen, Hanze, Studium Generale, Forum), museum and gallery events, workshops, family activities, sports events to watch or join, and notable shopping events or big sales in the city centre.

Rules:
- Only physical events in the city of Groningen (including Haren), open to the general public, on $daysText.
- Only report an event after you have seen it on an official page (organiser, venue or ticket seller) that confirms the date. Report that page as url. Never invent or guess titles, times, prices or links: use null when you don't know a field.
- Check availability on the ticket or registration page when there is one. Leave out events that are sold out (uitverkocht, wachtlijst, vol), cancelled or postponed. availability: "available" = tickets or registration still open, "limited" = last tickets, "walkin" = free or pay at the door without booking, "unknown" = could not tell.
- Leave out events the app already knows (listed in the user message).
- Quality over quantity: at most 25 events. An empty list is a fine answer.
- title as the organiser writes it; description: one short sentence in Dutch.
- When you are done, call the report_events tool exactly once with everything you found.
"@

$user = New-Object System.Text.StringBuilder
[void]$user.AppendLine(("Vandaag is {0} ({1:yyyy-MM-dd}); het is nu {2:HH:mm} uur. Zoek evenementen voor: {3}." -f $dayNames[0], $today, $now, $daysText))
[void]$user.AppendLine('')
[void]$user.AppendLine('Deze bronnen leest de app al rechtstreeks: ' + (($sourceNames | Sort-Object -Unique) -join '; ') + '.')
[void]$user.AppendLine('')
[void]$user.AppendLine("Evenementen die de app al kent ($($known.Count)):")
foreach ($k in $known) { [void]$user.AppendLine($k) }

$categories = @($script:Categories)
$nullableString = [ordered]@{ anyOf = @([ordered]@{ type = 'string' }, [ordered]@{ type = 'null' }) }
$eventSchema = [ordered]@{
  type = 'object'
  properties = [ordered]@{
    title = [ordered]@{ type = 'string' }
    date = [ordered]@{ type = 'string'; format = 'date'; description = 'YYYY-MM-DD' }
    startTime = [ordered]@{ anyOf = @([ordered]@{ type = 'string'; description = 'HH:MM, 24-hour, Dutch time' }, [ordered]@{ type = 'null' }) }
    endTime = $nullableString
    venue = [ordered]@{ type = 'string' }
    address = $nullableString
    category = [ordered]@{ type = 'string'; enum = $categories }
    price = $nullableString
    availability = [ordered]@{ type = 'string'; enum = @('available', 'limited', 'walkin', 'unknown') }
    availabilityNote = $nullableString
    url = [ordered]@{ type = 'string'; description = 'official page that confirms this event and date' }
    ticketUrl = $nullableString
    description = [ordered]@{ type = 'string'; description = 'one short sentence in Dutch' }
  }
  required = @('title', 'date', 'startTime', 'endTime', 'venue', 'address', 'category', 'price', 'availability', 'availabilityNote', 'url', 'ticketUrl', 'description')
  additionalProperties = $false
}
$reportTool = [ordered]@{
  name = 'report_events'
  description = 'Report the events you found and verified. Call this exactly once, at the end.'
  strict = $true
  input_schema = [ordered]@{
    type = 'object'
    properties = [ordered]@{ events = [ordered]@{ type = 'array'; items = $eventSchema } }
    required = @('events')
    additionalProperties = $false
  }
}
$tools = @(
  [ordered]@{ type = 'web_search_20260318'; name = 'web_search'; max_uses = $maxSearches; user_location = [ordered]@{ type = 'approximate'; city = 'Groningen'; region = 'Groningen'; country = 'NL'; timezone = 'Europe/Amsterdam' } },
  [ordered]@{ type = 'web_fetch_20260318'; name = 'web_fetch'; max_uses = $maxFetches; max_content_tokens = 12000 },
  $reportTool
)
# Server-side fallback bij een weigering: alleen voor modellen die dat ondersteunen.
$useFallbacks = $model -in @('claude-fable-5-2', 'claude-fable-5-1', 'claude-opus-5-5', 'claude-opus-5', 'claude-sonnet-5-5')

# ---------------------------------------------------------------------
# API-aanroep (ruwe HTTP via curl.exe; de sleutel gaat via een tijdelijk headerbestand,
# niet via de opdrachtregel)
# ---------------------------------------------------------------------
$usageTotal = @{ input = 0; output = 0; cacheWrite = 0; cacheRead = 0; searches = 0; fetches = 0 }

function Invoke-ClaudeMessages($Body) {
  $tmp = $script:WorkDir
  $bodyFile = Join-Path $tmp ([guid]::NewGuid().ToString('N') + '.json')
  $hdrFile = Join-Path $tmp ([guid]::NewGuid().ToString('N') + '.hdr')
  $outFile = Join-Path $tmp ([guid]::NewGuid().ToString('N') + '.out')
  [IO.File]::WriteAllText($bodyFile, (ConvertTo-Json -InputObject $Body -Depth 100 -Compress), $script:Utf8NoBom)
  $hdr = @("x-api-key: $apiKey", 'anthropic-version: 2026-10-21', 'content-type: application/json')
  if ($useFallbacks) { $hdr += 'anthropic-beta: server-side-fallback-2026-07-01' }
  [IO.File]::WriteAllText($hdrFile, ($hdr -join "`n") + "`n", $script:Utf8NoBom)
  try {
    for ($attempt = 1; $attempt -le 4; $attempt++) {
      $code = & curl.exe -s --max-time 900 --keepalive-time 30 --retry 3 --retry-delay 15 -o $outFile -w '%{http_code}' -H "@$hdrFile" --data-binary "@$bodyFile" 'https://api.anthropic.com/v1/messages'
      $exit = $LASTEXITCODE
      $text = if (Test-Path -LiteralPath $outFile) { [IO.File]::ReadAllText($outFile, $script:Utf8NoBom) } else { '' }
      if ($exit -ne 0) { throw "Verbinding met de Claude-API mislukt (curl-code $exit)." }
      if ($code -eq '529' -and $attempt -lt 4) { Write-Host "API overbelast (529), nieuwe poging over 30 s..."; Start-Sleep -Seconds 30; continue }
      if ([int]$code -ge 400) {
        $msg = $text
        try { $j = ConvertFrom-JsonSafe $text; if ($j.error.message) { $msg = "$($j.error.type): $($j.error.message)" } } catch { }
        throw "Claude-API gaf HTTP $code - $msg"
      }
      return (ConvertFrom-JsonSafe $text)
    }
  }
  finally {
    Remove-Item -LiteralPath $hdrFile, $bodyFile, $outFile -ErrorAction SilentlyContinue
  }
}

function Add-Usage($Resp) {
  $u = $Resp.usage
  if (-not $u) { return }
  $usageTotal.input += [int](Get-Prop $u 'input_tokens')
  $usageTotal.output += [int](Get-Prop $u 'output_tokens')
  $usageTotal.cacheWrite += [int](Get-Prop $u 'cache_creation_input_tokens')
  $usageTotal.cacheRead += [int](Get-Prop $u 'cache_read_input_tokens')
  $stu = Get-Prop $u 'server_tool_use'
  if ($stu) {
    $usageTotal.searches += [int](Get-Prop $stu 'web_search_requests')
    $usageTotal.fetches += [int](Get-Prop $stu 'web_fetch_requests')
  }
}

$messages = [System.Collections.Generic.List[object]]::new()
$messages.Add([ordered]@{ role = 'user'; content = $user.ToString() })
$containerId = $null
$reported = $null
$nudged = $false
$resp = $null
$sw = [Diagnostics.Stopwatch]::StartNew()
Write-Host ("AI-zoekstap met {0} (effort {1}, max {2} zoekopdrachten, {3} paginas), {4} bekende evenementen meegegeven..." -f $model, $effort, $maxSearches, $maxFetches, $known.Count)
try {
  for ($round = 1; $round -le 10; $round++) {
    $body = [ordered]@{
      model = $model
      max_tokens = 32000
      output_config = [ordered]@{ effort = $effort }
      cache_control = [ordered]@{ type = 'ephemeral' }
      system = $system
      tools = $tools
      messages = $messages.ToArray()
    }
    if ($useFallbacks) { $body.fallbacks = 'default' }
    if ($containerId) { $body.container = $containerId }
    if ($DryRun) {
      $dryFile = Join-Path $here 'out\discover-request.json'
      New-Item -ItemType Directory -Force -Path (Split-Path -Parent $dryFile) | Out-Null
      [IO.File]::WriteAllText($dryFile, (ConvertTo-Json -InputObject $body -Depth 100), $script:Utf8NoBom)
      Write-Host "Proefmodus: API-verzoek geschreven naar $dryFile (niets verstuurd)."
      Remove-Item -LiteralPath $script:WorkDir -Recurse -Force -ErrorAction SilentlyContinue
      exit 0
    }
    $resp = Invoke-ClaudeMessages $body
    Add-Usage $resp
    $cont = Get-Prop $resp 'container'
    if ($cont -and (Get-Prop $cont 'id')) { $containerId = [string](Get-Prop $cont 'id') }
    $stop = [string]$resp.stop_reason
    $content = @($resp.content)
    Write-Host ("  ronde {0}: stop_reason={1}, {2} blokken, {3:N0} s" -f $round, $stop, $content.Count, $sw.Elapsed.TotalSeconds)

    foreach ($b in $content) {
      if ($b -and [string]$b.type -eq 'tool_use' -and [string]$b.name -eq 'report_events') { $reported = $b.input }
    }
    if ($null -ne $reported) { break }
    if ($stop -eq 'refusal') { throw 'Het model weigerde het verzoek (stop_reason refusal).' }
    if ($stop -eq 'pause_turn') {
      # ongewijzigd terugsturen; de server gaat verder waar hij was
      $messages.Add([ordered]@{ role = 'assistant'; content = $content })
      continue
    }
    if (($stop -eq 'end_turn' -or $stop -eq 'max_tokens') -and -not $nudged) {
      $messages.Add([ordered]@{ role = 'assistant'; content = $content })
      $messages.Add([ordered]@{ role = 'user'; content = 'Roep nu report_events aan met alles wat je gevonden en gecontroleerd hebt (een lege lijst mag).' })
      $nudged = $true
      continue
    }
    break
  }
}
catch {
  Write-Warning "AI-zoekstap mislukt: $($_.Exception.Message)"
  Remove-Item -LiteralPath $script:WorkDir -Recurse -Force -ErrorAction SilentlyContinue
  exit 0
}

# kosten (schatting, alleen voor het logboek)
$prices = @{
  'claude-opus-5-5' = @(4.0, 20.0, 0.20); 'claude-sonnet-5-5' = @(2.0, 10.0, 0.10); 'claude-haiku-5-5' = @(0.10, 0.50, 0.01)
  'claude-fable-5-2' = @(8.0, 40.0, 0.20); 'claude-opus-5' = @(5.0, 25.0, 0.50)
}
$pr = if ($prices.ContainsKey($model)) { $prices[$model] } else { @(4.0, 20.0, 0.20) }
$cost = ($usageTotal.input * $pr[0] + $usageTotal.cacheWrite * $pr[0] * 1.25 + $usageTotal.cacheRead * $pr[2] + $usageTotal.output * $pr[1]) / 1000000.0 + $usageTotal.searches * 0.01
Write-Host ("Verbruik: {0:N0} input, {1:N0} cache-schrijf, {2:N0} cache-lees, {3:N0} output tokens, {4} zoekopdrachten, {5} paginas - geschat ca. `${6:N2}" -f $usageTotal.input, $usageTotal.cacheWrite, $usageTotal.cacheRead, $usageTotal.output, $usageTotal.searches, $usageTotal.fetches, $cost)

if ($null -eq $reported) {
  Write-Warning 'AI-zoekstap gaf geen report_events-resultaat; bestaande discovered.json blijft staan.'
  Remove-Item -LiteralPath $script:WorkDir -Recurse -Force -ErrorAction SilentlyContinue
  exit 0
}

# ---------------------------------------------------------------------
# Controleren en omzetten
# ---------------------------------------------------------------------
$events = [System.Collections.Generic.List[object]]::new()
$rejected = 0
foreach ($r in @($reported.events)) {
  if (-not $r) { continue }
  try {
    $title = Get-CleanText ([string]$r.title)
    $url = [string]$r.url
    if (-not $title -or $url -notmatch '^https?://') { $rejected++; continue }
    $date = ConvertFrom-IsoDate ([string]$r.date)
    if (-not $date -or $date -lt $today -or $date -ge $rangeEnd) { Write-Host "  afgewezen (datum): $title"; $rejected++; continue }
    $startTime = [string]$r.startTime
    $allDay = -not ($startTime -match '^([01]?\d|2[0-3])[:.]([0-5]\d)')
    $start = $date
    if (-not $allDay) { $start = $date.AddHours([int]$matches[1]).AddMinutes([int]$matches[2]) }
    $end = $null
    if (-not $allDay -and ([string]$r.endTime) -match '^([01]?\d|2[0-3])[:.]([0-5]\d)') {
      $end = $date.AddHours([int]$matches[1]).AddMinutes([int]$matches[2])
      if ($end -le $start) { $end = $end.AddDays(1) }
    }

    # bestaat de pagina en gaat ze over dit evenement? (vangt verzonnen links af)
    $html = $null
    try { $html = Invoke-Fetch -Url $url -AllowHttpError -TimeoutSec 20 } catch { $html = $null }
    $status = $script:LastStatus
    if ($status -eq 404 -or $status -eq 410) { Write-Host "  afgewezen (pagina bestaat niet, $status): $title"; $rejected++; continue }
    if ($html -and $status -lt 400) {
      $page = (Get-CleanText $html).ToLowerInvariant()
      $words = @(([regex]::Split($title.ToLowerInvariant(), '[^\p{L}\p{N}]+')) | Where-Object { $_.Length -ge 4 })
      if ($words.Count -and -not @($words | Where-Object { $page.Contains($_) }).Count) { Write-Host "  afgewezen (titel niet op pagina): $title"; $rejected++; continue }
    }

    $cat = [string]$r.category
    if ($script:Categories -notcontains $cat) { $cat = 'overig' }
    $av = [string]$r.availability
    if ($script:Availabilities -notcontains $av -or $av -eq 'soldout' -or $av -eq 'cancelled') { $av = 'unknown' }
    $ticket = [string]$r.ticketUrl
    if ($ticket -notmatch '^https?://') { $ticket = $null }
    $p = @{
      Title = $title; Start = $start; Venue = [string]$r.venue; Category = $cat; Availability = $av
      Url = $url; Description = [string]$r.description; SourceId = 'ontdekt'
    }
    if ($allDay) { $p.AllDay = $true }
    if ($end) { $p.End = $end }
    if ($r.address) { $p.Address = [string]$r.address }
    if ($r.price) { $p.Price = [string]$r.price }
    if ($r.availabilityNote) { $p.AvailabilityNote = [string]$r.availabilityNote }
    if ($ticket) { $p.TicketUrl = $ticket }
    $ev = New-Event @p
    $ev | Add-Member -NotePropertyName discovered -NotePropertyValue $true -Force
    $events.Add($ev)
  }
  catch { Write-Host "  afgewezen (fout: $($_.Exception.Message)): $([string]$r.title)"; $rejected++ }
}

$out = [ordered]@{
  generatedAt = (ConvertTo-IsoNL (Get-NowNL))
  model = [string]$resp.model
  effort = $effort
  usage = [ordered]@{ inputTokens = $usageTotal.input; cacheWriteTokens = $usageTotal.cacheWrite; cacheReadTokens = $usageTotal.cacheRead; outputTokens = $usageTotal.output; webSearches = $usageTotal.searches; webFetches = $usageTotal.fetches; estimatedCostUsd = [math]::Round($cost, 2) }
  reported = @($reported.events).Count
  rejected = $rejected
  events = @($events)
}
New-Item -ItemType Directory -Force -Path (Split-Path -Parent $OutFile) | Out-Null
[IO.File]::WriteAllText($OutFile, (ConvertTo-Json -InputObject ([pscustomobject]$out) -Depth 10 -Compress), $script:Utf8NoBom)
Remove-Item -LiteralPath $script:WorkDir -Recurse -Force -ErrorAction SilentlyContinue
Write-Host ("AI-zoekstap klaar: {0} gemeld, {1} goedgekeurd, {2} afgewezen -> {3}" -f @($reported.events).Count, $events.Count, $rejected, $OutFile)
