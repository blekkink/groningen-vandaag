# sources/pathe.ps1 - Pathe Groningen via de interne JSON-API van pathe.nl (dezelfde die de site zelf gebruikt).
#   1. De bioscooppagina (1 request): de Angular "ng-state" bevat al /api/cinema/pathe-groningen/shows
#      (films + speeldagen), /api/shows (titels/posters) en /api/show/<film> (synopsis, genres).
#      Lukt dat niet, dan worden die API's los opgehaald.
#   2. Per film per speeldag: /api/show/<film>/showtimes/pathe-groningen/<jjjj-mm-dd>
#      -> elke voorstelling met status ('available' / 'soldout'), versie (ov/nlnl), tags (3d, imax, avp, ...),
#      zaal en de boekingslink (refCmd, de "tunnelUrl" van de site). Zelfde logica als de site:
#      soldout -> uitverkocht; reserveerbaar-tot verstreken -> voorbij (weggelaten).
$Source = @{ Id = 'pathe'; Name = ('Path' + [char]0xE9 + ' Groningen'); Url = 'https://www.pathe.nl/nl/bioscopen/pathe-groningen'; Priority = 10 }

$script:PatheBase = 'https://www.pathe.nl'
$script:PatheCinema = 'pathe-groningen'
$script:PatheVenue = 'Path' + [char]0xE9 + ' Groningen'
$script:PatheAddress = 'Gedempte Zuiderdiep 78, Groningen'
$script:PatheMaxRequests = 115

function Get-PatheEntries($Object) {
  # Eigenschappen van een JSON-object (PSCustomObject of Dictionary) als Name/Value-paren.
  if ($null -eq $Object -or $Object -is [string] -or $Object -is [ValueType]) { return }
  if ($Object -is [System.Collections.IDictionary]) {
    foreach ($k in @($Object.Keys)) { [pscustomobject]@{ Name = [string]$k; Value = $Object[$k] } }
    return
  }
  foreach ($p in $Object.PSObject.Properties) { [pscustomobject]@{ Name = $p.Name; Value = $p.Value } }
}

function Get-PatheSessionLabel($Showtime) {
  # "OV", "NL gesproken", "OV 3D", "NL gesproken, Voorpremiere", ...
  $parts = New-Object System.Collections.Generic.List[string]
  $ver = ([string](Get-Prop $Showtime 'version')).Trim().ToLowerInvariant()
  if ($ver -match '^nl') { $parts.Add('NL gesproken') }
  elseif ($ver -match '^ov') { $parts.Add('OV') }
  elseif ($ver) { $parts.Add($ver.ToUpperInvariant()) }
  $tags = @(@(Get-Prop $Showtime 'tags') | ForEach-Object { ([string]$_).ToLowerInvariant() } | Select-Object -Unique)
  $formats = [ordered]@{ '3d' = '3D'; 'imax' = 'IMAX'; '4dx' = '4DX'; 'screenx' = 'ScreenX'; 'dolby' = 'Dolby Cinema'; 'hfr' = 'HFR' }
  foreach ($k in $formats.Keys) { if ($tags -contains $k) { $parts.Add($formats[$k]) } }
  $label = $parts -join ' '
  $special = [ordered]@{
    'avp' = ('Voorpremi' + [char]0xE8 + 're'); 'publiekspremiere' = ('Publiekspremi' + [char]0xE8 + 're')
    'ladiesnight' = 'Ladies Night'; 'sneaknight' = 'Sneak Night'; '50plus' = 'FILM+'; 'includingqa' = 'Inclusief Q&A'
    'castbezoek' = 'Castbezoek'; 'debrief' = 'Nagesprek'; 'kleuter' = 'Kleuterbios'; 'nightscreening' = 'Nachtvoorstelling'
    'marathon' = 'Marathon'; 'horrornight' = 'Horror Night'; 'pridenight' = 'Pride Night'; 'unlimitednight' = 'Unlimited Night'
    'live' = 'Live'
  }
  $sp = @(foreach ($k in $special.Keys) { if ($tags -contains $k) { $special[$k] } })
  if ($sp.Count) { $label = (@($label) + $sp | Where-Object { $_ }) -join ', ' }
  return $label
}

function Get-PatheShortText([string]$Text, [int]$Max = 230) {
  # Eerste een of twee zinnen van de synopsis.
  $t = Get-CleanText $Text
  if (-not $t) { return $null }
  $res = ''
  $n = 0
  foreach ($s in [regex]::Split($t, '(?<=[.!?])\s+')) {
    if ($res -and ($res.Length + $s.Length + 1) -gt $Max) { break }
    $res = ($res + ' ' + $s).Trim()
    $n++
    if ($n -ge 2) { break }
  }
  if (-not $res) { $res = $t }
  return $res
}

function Get-PatheShowInfo([string]$Slug, [hashtable]$State, [hashtable]$Summary) {
  # Titel, genres, poster en korte omschrijving; uit de ng-state, anders los via de API (als het budget het toelaat).
  $d = $State["$script:PatheBase/api/show/$Slug"]
  if ($null -eq $d -and $script:FetchCount -lt $script:PatheMaxRequests) {
    try { $d = Invoke-FetchJson -Url ('{0}/api/show/{1}?language=nl' -f $script:PatheBase, $Slug) }
    catch { Write-SourceLog "Filminfo $Slug niet opgehaald: $($_.Exception.Message)" }
  }
  $sum = $Summary[$Slug]
  $title = [string](Get-Prop $d 'title')
  if (-not $title) { $title = [string](Get-Prop $sum 'title') }
  if (-not $title) {
    $title = ($Slug -replace '-\d+$', '' -replace '-', ' ')
    if ($title.Length) { $title = $title.Substring(0, 1).ToUpperInvariant() + $title.Substring(1) }
  }
  $genres = @(Get-Prop $d 'genres')
  if (-not $genres.Count -or -not $genres[0]) { $genres = @(Get-Prop $sum 'genres') }
  $img = [string](Get-PropPath $d 'posterPath.lg')
  if (-not $img) { $img = [string](Get-PropPath $sum 'posterPath.lg') }
  if (-not $img) { $img = [string](Get-PropPath $sum 'posterPath.md') }
  $desc = Get-PatheShortText ([string](Get-Prop $d 'synopsis'))
  $dur = Get-Prop $d 'duration'
  if ($null -eq $dur) { $dur = Get-Prop $sum 'duration' }
  return [pscustomobject]@{
    Title       = $title
    Genres      = ((@($genres) | Where-Object { $_ } | ForEach-Object { [string]$_ }) -join ', ')
    Image       = $img
    Description = $desc
    Duration    = $dur
  }
}

function Get-SourceEvents {
  param([datetime]$From, [datetime]$To)
  $now = Get-NowNL

  # 1. Bioscooppagina met ng-state (bevat de API-antwoorden die de server al heeft opgehaald)
  $state = @{}
  try {
    $html = Invoke-Fetch -Url $Source.Url
    $ng = Get-ScriptJson $html 'ng-state'
    foreach ($e in @(Get-PatheEntries $ng)) {
      $u = [string](Get-Prop $e.Value 'u')
      if ($u) { $state[($u -replace '\?.*$', '')] = Get-Prop $e.Value 'b' }
    }
    Write-SourceLog ('ng-state: {0} API-antwoorden' -f $state.Count)
  }
  catch { Write-SourceLog "Bioscooppagina niet bruikbaar, val terug op API: $($_.Exception.Message)" }

  $shows = $state["$script:PatheBase/api/cinema/$script:PatheCinema/shows"]
  if ($null -eq (Get-Prop $shows 'shows')) {
    $shows = Invoke-FetchJson -Url ('{0}/api/cinema/{1}/shows?language=nl' -f $script:PatheBase, $script:PatheCinema)
  }
  $showMap = Get-Prop $shows 'shows'
  if ($null -eq $showMap) { throw 'Pathe: geen filmlijst (api/cinema/pathe-groningen/shows) gevonden' }

  $summary = @{}
  foreach ($s in @(Get-Prop $state["$script:PatheBase/api/shows"] 'shows')) {
    $slug = [string](Get-Prop $s 'slug')
    if ($slug) { $summary[$slug] = $s }
  }

  # 2. Welke film speelt op welke dag binnen het bereik?
  $jobs = [System.Collections.Generic.List[object]]::new()
  foreach ($sh in @(Get-PatheEntries $showMap)) {
    foreach ($d in @(Get-PatheEntries (Get-Prop $sh.Value 'days'))) {
      $date = ConvertFrom-IsoDate $d.Name
      if ($null -eq $date -or $date -lt $From.Date -or $date -ge $To) { continue }
      $order = 999
      $co = Get-Prop $d.Value 'cineOrder'
      if ($null -ne $co) { $order = [int]$co }
      $jobs.Add([pscustomobject]@{ Slug = $sh.Name; Date = $date; Day = $d.Value; Order = $order })
    }
  }
  Write-SourceLog ('{0} film-dagen in bereik' -f $jobs.Count)

  # 3. Speeltijden per film per dag (dichtstbijzijnde dagen eerst, binnen het request-budget)
  $info = @{}
  $ok = 0; $failed = 0; $skipped = 0
  foreach ($job in @($jobs | Sort-Object Date, Order)) {
    if ($script:FetchCount -ge $script:PatheMaxRequests) { $skipped++; continue }
    $day = $job.Date.ToString('yyyy-MM-dd', $script:Inv)
    try {
      $url = '{0}/api/show/{1}/showtimes/{2}/{3}?language=nl' -f $script:PatheBase, $job.Slug, $script:PatheCinema, $day
      $times = @(Invoke-FetchJson -Url $url)
      $ok++
      $sessions = [System.Collections.Generic.List[object]]::new()
      foreach ($st in $times) {
        $start = ConvertFrom-IsoDate ([string](Get-Prop $st 'time'))
        if ($null -eq $start -or $start.Date -ne $job.Date) { continue }
        if ($start -lt $now) { continue }
        $status = ([string](Get-Prop $st 'status')).ToLowerInvariant()
        $resEnd = ConvertFrom-IsoDate ([string](Get-Prop $st 'reservabilityEnd'))
        if ($resEnd -and $resEnd -lt $now) { continue }
        if ($status -eq 'soldout') { $av = 'soldout' }
        elseif ($status -eq 'available') { $av = 'available' }
        else { $av = 'unknown'; Write-SourceLog "Onbekende status '$status' bij $($job.Slug) $day" }
        $label = Get-PatheSessionLabel $st
        $sessions.Add([pscustomobject]@{ Start = $start; Availability = $av; TicketUrl = [string](Get-Prop $st 'refCmd'); Label = $label })
      }
      if ($sessions.Count -eq 0) { continue }
      $sorted = @($sessions | Sort-Object Start)

      if (-not $info.ContainsKey($job.Slug)) { $info[$job.Slug] = Get-PatheShowInfo $job.Slug $state $summary }
      $fi = $info[$job.Slug]

      $open = @($sorted | Where-Object { $_.Availability -ne 'soldout' })
      if (@($sorted | Where-Object { $_.Availability -eq 'available' }).Count) { $avail = 'available' }
      elseif ($open.Count) { $avail = 'unknown' }
      else { $avail = 'soldout' }
      $first = if ($open.Count) { $open[0] } else { $sorted[0] }

      $sub = $fi.Genres
      $flag = [string](Get-Prop $job.Day 'flag')
      if (-not $sub -and $flag) { $sub = $flag }

      $sessObjs = @(foreach ($s in $sorted) { New-Session -Start $s.Start -TicketUrl $s.TicketUrl -Availability $s.Availability -Label $s.Label })
      $note = $null
      if ($avail -eq 'soldout') { $note = 'Alle voorstellingen van deze dag zijn uitverkocht' }
      New-Event -Title $fi.Title -Start $first.Start -Venue $script:PatheVenue -Address $script:PatheAddress `
        -Category 'film' -Subcategory $sub -Availability $avail -AvailabilityNote $note `
        -Url ('{0}/nl/films/{1}' -f $script:PatheBase, $job.Slug) -TicketUrl $first.TicketUrl `
        -Image $fi.Image -Description $fi.Description -Sessions $sessObjs
    }
    catch {
      $failed++
      Write-SourceLog "FOUT speeltijden $($job.Slug) $day : $($_.Exception.Message)"
    }
  }
  if ($skipped) { Write-SourceLog "$skipped film-dagen overgeslagen: request-budget ($script:PatheMaxRequests) op" }
  if ($jobs.Count -gt 0 -and $ok -eq 0) { throw "Pathe: geen enkele speeltijdenlijst opgehaald ($failed fouten)" }
}
