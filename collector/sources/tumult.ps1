# sources/tumult.ps1 - Tumult, huis voor vrijetijdskunst (Sint Jansstraat 3): agenda + losse workshops.
# Werkwijze:
#   1. Agenda: JSON-API https://tumultgroningen.nl/api/v1/activities (die de Vue-agenda zelf gebruikt): titel, datum,
#      labels (status "Uitverkocht", "Gratis", "Te gast", leeftijd), intro, afbeelding.
#   2. Per activiteit in het bereik de detailpagina: tabel met per uitvoering datum, begin-eind, locatie, prijs en
#      knop ("Tickets" -> Ticketworks-pagina tickets.tumultgroningen.nl, of uitgeschakeld "Uitverkocht").
#      Bij een Ticketworks-link wordt de bestelpagina gecontroleerd (plus-knoppen = te koop).
#      Geen knop + gratis -> walkin; geen knop + prijs -> walkin (kaarten aan de deur).
#   3. Workshops (eenmalig, 1-2 bijeenkomsten): /api/v1/courses?disciplines=<discipline>,<type Workshop>; detailpagina
#      voor tijd/prijs/inschrijfknop. Meerweekse cursussen worden niet opgenomen.
$Source = @{ Id = 'tumult'; Name = 'Tumult Groningen'; Url = 'https://tumultgroningen.nl/agenda'; Priority = 10 }

$script:TuBase = 'https://tumultgroningen.nl'
$script:TuVenue = 'Tumult'
$script:TuAddress = 'Sint Jansstraat 3'
$script:TuMaxDetails = 40
$script:TuMaxGenericWorkshops = 6
# discipline-id,type-id van "Workshop" per discipline (uit de links "Alle workshops" op /workshops-groningen)
$script:TuWorkshopLists = @(
  @{ Q = '3628,3643'; Name = 'Beeldende kunst' },
  @{ Q = '3629,3689'; Name = 'Muziek' },
  @{ Q = '3630,3696'; Name = 'Theater' }
)
$script:TuPlaces = @{ 'forum' = @('Forum Groningen', 'Nieuwe Markt 1') }

function Get-TuLocation([string]$Loc) {
  $l = Get-CleanText $Loc
  if (-not $l -or $l -match '(?i)^sint[ -]jansstraat 3\b|tumult') { return @($script:TuVenue, $script:TuAddress) }
  $m = [regex]::Match($l, '^(.+?)\s*\((.+)\)\s*$')
  if ($m.Success) {
    $addr = ($m.Groups[2].Value -replace ',?\s*\d{4}\s?[A-Z]{2}\b', '' -replace '(?i),?\s*groningen\s*$', '').Trim(' ', ',')
    $nm = $m.Groups[1].Value.Trim()
    if ($script:TuPlaces.ContainsKey($nm.ToLowerInvariant())) { $nm = $script:TuPlaces[$nm.ToLowerInvariant()][0] }
    return @($nm, $addr)
  }
  $k = $l.ToLowerInvariant()
  if ($script:TuPlaces.ContainsKey($k)) { return $script:TuPlaces[$k] }
  if ($l -match '\d') { return @($l, ($l -replace '(?i),?\s*groningen\s*$', '')) }
  return @($l, $null)
}

function Get-TuRows([string]$Html) {
  # Uitvoeringen/data uit de tabel(len) op een detailpagina.
  $rows = [System.Collections.Generic.List[object]]::new()
  foreach ($tb in [regex]::Matches($Html, '<tbody class="m-table__body">(.*?)</tbody>', 'Singleline')) {
    foreach ($tr in [regex]::Matches($tb.Groups[1].Value, '<tr\b[^>]*>(.*?)</tr>', 'Singleline')) {
      $cells = @{}
      $last = $null
      foreach ($td in [regex]::Matches($tr.Groups[1].Value, '<td data-label="([^"]*)"\s*>(.*?)</td>', 'Singleline')) {
        $cells[$td.Groups[1].Value] = $td.Groups[2].Value
        $last = $td.Groups[2].Value
      }
      if (-not $cells.ContainsKey('Datum')) { continue }
      $btnLabel = $null; $btnHref = $null; $disabled = $false
      if ($last -and $last -match 'a-btn') {
        $btnLabel = Get-CleanText ([regex]::Match($last, 'a-btn__label">(.*?)</span>', 'Singleline').Groups[1].Value)
        $hm = [regex]::Match($last, '<a\s[^>]*href="([^"]+)"')
        if ($hm.Success) { $btnHref = [System.Net.WebUtility]::HtmlDecode($hm.Groups[1].Value) }
        $disabled = ($last -match 'a-btn[^"]*\bdisabled\b')
      }
      $lessons = $null
      if ($cells.ContainsKey('Aantal lessen')) { $lm = [regex]::Match((Get-CleanText $cells['Aantal lessen']), '(\d+)'); if ($lm.Success) { $lessons = [int]$lm.Groups[1].Value } }
      $span = $null
      $cm = [regex]::Match(($tr.Groups[1].Value -replace '&quot;', '"'), '"startDate":"(\d{4}-\d{2}-\d{2})","endDate":"(\d{4}-\d{2}-\d{2})","lessons":(\d+)')
      if ($cm.Success) {
        $span = ((ConvertFrom-IsoDate $cm.Groups[2].Value) - (ConvertFrom-IsoDate $cm.Groups[1].Value)).TotalDays
        if (-not $lessons) { $lessons = [int]$cm.Groups[3].Value }
      }
      $rows.Add([pscustomobject]@{
          Date     = Get-CleanText $cells['Datum']
          DayTime  = $(if ($cells.ContainsKey('Dag en tijd')) { Get-CleanText $cells['Dag en tijd'] } else { '' })
          Location = $(if ($cells.ContainsKey('Locatie')) { Get-CleanText $cells['Locatie'] } else { '' })
          Price    = $(if ($cells.ContainsKey('Prijs')) { Get-CleanText $cells['Prijs'] } else { '' })
          Lessons  = $lessons
          SpanDays = $span
          BtnLabel = $btnLabel
          BtnHref  = $btnHref
          Disabled = $disabled
        })
    }
  }
  return $rows.ToArray()
}

function Get-TuPrice([string]$Text) {
  if (-not $Text) { return $null }
  if ($Text -match '(?i)gratis|free') { return 'Gratis' }
  $n = ConvertTo-Number $Text
  if ($null -eq $n) { return $null }
  if ($n -le 0) { return 'Gratis' }
  return Format-Price $n
}

function Get-TuTicketAvailability([string]$Url) {
  # Ticketworks-bestelpagina (tickets.tumultgroningen.nl): plus-knoppen per prijs = te koop.
  try {
    $h = Invoke-Fetch -Url $Url
    if ($h -match 'btn-lg plus"' -or $h -match 'choose-tickets-rank-price') { return 'available' }
    $lab = [regex]::Match($h, "(?i)not-on-sale[^>]*>([^<]+)<")
    if ($lab.Success) { $a = Get-AvailabilityFromText $lab.Groups[1].Value; if ($a) { return $a } }
    if ($h -match '(?i)uitverkocht') { return 'soldout' }
    return 'unknown'
  }
  catch { Write-SourceLog "Tumult: ticketpagina niet leesbaar ($Url): $($_.Exception.Message)"; return $null }
}

function Get-TuApiImage($Item) {
  foreach ($c in @(Get-PropPath $Item 'image.children')) {
    if ($null -eq $c) { continue }
    if ((Get-Prop $c 'tag') -eq 'img') { $src = Get-PropPath $c 'attributes.src'; if ($src) { return Resolve-Url $script:TuBase ([string]$src) } }
  }
  return $null
}

function Get-TuPageInfo([string]$Html) {
  $img = $null
  $m = [regex]::Match($Html, '<meta[^>]+property="og:image"[^>]*>', 'IgnoreCase')
  if ($m.Success) { $img = Get-Attr $m.Value 'content' }
  if (-not $img) { $m = [regex]::Match($Html, '"image":\{"@type":"ImageObject","url":"([^"]+)"'); if ($m.Success) { $img = $m.Groups[1].Value -replace '\\/', '/' } }
  $desc = $null
  foreach ($p in [regex]::Matches($Html, 'm-text-block__text o-editor-content">\s*(.*?)</div>', 'Singleline')) {
    foreach ($pp in [regex]::Matches($p.Groups[1].Value, '<p>(.*?)</p>', 'Singleline')) {
      $t = Get-CleanText $pp.Groups[1].Value
      if ($t.Length -ge 30 -and $t -notmatch '(?i)korting of subsidie') { $desc = $t; break }
    }
    if ($desc) { break }
  }
  $alert = Get-CleanText ([regex]::Match($Html, 'a-alert__message">(.*?)</div>', 'Singleline').Groups[1].Value)
  return @{ Image = $img; Description = $desc; Alert = $alert }
}

function Get-TuCategory([string]$Title, [string]$Intro, [string[]]$Labels, [bool]$Workshop, [string]$Discipline) {
  $t = ($Title + ' ' + $Intro).ToLowerInvariant()
  $maxAge = $null
  foreach ($l in $Labels) { $am = [regex]::Match([string]$l, '(\d+(?:,\d+)?)\s*-\s*(\d+)\s*jr'); if ($am.Success) { $maxAge = [int]$am.Groups[2].Value } }
  $kids = ($null -ne $maxAge -and $maxAge -le 12)
  if ($Workshop) {
    if ($kids) { return @('familie', "Kinderworkshop $Discipline".Trim()) }
    return @('workshop', "Workshop $Discipline".Trim())
  }
  if ($t -match 'workshop|masterclass') { return @('workshop', 'Workshop') }
  if ($kids -or $t -match 'kinder|peuter|dreumes|baby|op schoot|familievoorstelling') { return @('familie', 'Voor kinderen') }
  if ($t -match 'expositie|tentoonstelling|exposeren') { return @('expo', 'Expositie') }
  if ($t -match 'theater|voorstelling|toneel|improvisatie|musical|cabaret') { return @('theater', 'Theater') }
  if ($t -match 'meezing') { return @('muziek', 'Meezingavond') }
  if ($t -match 'jazz') { return @('muziek', 'Jazz') }
  if ($t -match 'koor') { return @('muziek', 'Koor') }
  if ($t -match 'klassiek|concours') { return @('muziek', 'Klassiek') }
  if ($t -match 'concert|muziek|band|orkest|ensemble|jam|optreden|zing') { return @('muziek', 'Concert') }
  if ($t -match 'kunstbende|festival') { return @('evenement', 'Festival') }
  return @('evenement', 'Activiteit')
}

function Get-TuDayRange([string]$Text) {
  # "do 17 dec 2026" of "vr 26 feb 2027 t/m za 27 feb 2027" -> @(eerste dag, laatste dag); $null zonder concrete datum.
  if (-not $Text -or $Text -notmatch '\d{1,2}\s+\p{L}{3,}') { return $null }
  $parts = $Text -split '\s+t/m\s+'
  $a = ConvertFrom-DutchDate $parts[0]
  if (-not $a) { return $null }
  $b = $a
  if ($parts.Count -gt 1) { $x = ConvertFrom-DutchDate $parts[-1]; if ($x -and $x -ge $a) { $b = $x } }
  return @($a.Date, $b.Date)
}

function Get-TuRowTimes($Row, [datetime]$Day) {
  $ts = @([regex]::Matches([string]$Row.DayTime, '\b([01]?\d|2[0-3])[:.]([0-5]\d)\b'))
  $start = $null; $end = $null
  if ($ts.Count -ge 1) { $start = $Day.AddHours([int]$ts[0].Groups[1].Value).AddMinutes([int]$ts[0].Groups[2].Value) }
  if ($ts.Count -ge 2) {
    $end = $Day.AddHours([int]$ts[1].Groups[1].Value).AddMinutes([int]$ts[1].Groups[2].Value)
    if ($start -and $end -le $start) { $end = $end.AddDays(1) }
  }
  return @($start, $end)
}

function Get-TuRowAvailability($Row, [string[]]$StatusLabels, [string]$PriceText) {
  # -> @(availability, note)
  if ($Row.BtnLabel) {
    $a = Get-AvailabilityFromText $Row.BtnLabel
    if ($a -and $a -ne 'available') { return @($a, $Row.BtnLabel) }
  }
  if ($StatusLabels -and $StatusLabels.Count) {
    $a = Get-AvailabilityFromText ($StatusLabels -join ' ')
    if ($a -and $a -ne 'available') { return @($a, ($StatusLabels -join ', ')) }
  }
  if ($Row.BtnHref -and -not $Row.Disabled) {
    if ($Row.BtnHref -match 'mtTicket/performance') {
      $a = Get-TuTicketAvailability $Row.BtnHref
      if ($a -eq 'unknown') { return @('unknown', 'Kaartverkoop geeft geen status') }
      if ($a) { return @($a, $null) }
    }
    return @('available', $null)
  }
  if ($Row.Disabled -and $Row.BtnLabel) {
    if ($Row.BtnLabel -match '(?i)^\s*(vol|volgeboekt|gesloten|inschrijving gesloten)\b') { return @('soldout', $Row.BtnLabel) }
    return @('unknown', $Row.BtnLabel)
  }
  if ($PriceText -eq 'Gratis') { return @('walkin', 'Gratis, vrij toegankelijk') }
  if ($PriceText) { return @('walkin', 'Geen online kaartverkoop; kaarten aan de deur') }
  return @('unknown', $null)
}

function Get-SourceEvents {
  param([datetime]$From, [datetime]$To)

  $detailCount = 0
  $emitted = @{}

  # ---------- 1. Agenda ----------
  $items = [System.Collections.Generic.List[object]]::new()
  $page = 1; $pages = 1
  do {
    $j = Invoke-FetchJson -Url "$($script:TuBase)/api/v1/activities?page=$page" -Headers @{ 'Accept' = 'application/json' }
    if ($page -eq 1 -and $null -eq (Get-Prop $j 'data')) { throw 'Tumult: /api/v1/activities gaf geen data (API gewijzigd?)' }
    foreach ($x in @(Get-Prop $j 'data')) { if ($null -ne $x) { $items.Add($x) } }
    $tp = Get-PropPath $j 'meta.pagination.total_pages'
    if ($tp) { $pages = [int]$tp }
    $page++
  } while ($page -le [Math]::Min($pages, 5))
  Write-SourceLog "Tumult: $($items.Count) agenda-items via de API"

  $occ = @{}
  $byUrl = New-Object System.Collections.Specialized.OrderedDictionary
  foreach ($it in $items) {
    try {
      $url = [string](Get-Prop $it 'url')
      $rng = Get-TuDayRange ([string](Get-Prop $it 'formatted_date'))
      if (-not $url -or -not $rng) { continue }
      if ($rng[1] -lt $From.Date -or $rng[0] -ge $To) { continue }
      if (-not $byUrl.Contains($url)) { $byUrl[$url] = $it }
      $d = $rng[0]; $n = 0
      while ($d -le $rng[1] -and $n -lt 40) { $occ["$url|$($d.ToString('yyyy-MM-dd'))"] = $it; $d = $d.AddDays(1); $n++ }
    }
    catch { Write-SourceLog "Tumult: agenda-item overgeslagen: $($_.Exception.Message)" }
  }

  foreach ($url in @($byUrl.Keys)) {
    $it = $byUrl[$url]
    $title = Get-CleanText ([string](Get-Prop $it 'title'))
    try {
      if ($detailCount -ge $script:TuMaxDetails) { Write-SourceLog 'Tumult: maximum aantal detailpagina''s bereikt'; break }
      $detailCount++
      $html = Invoke-Fetch -Url $url
      $info = Get-TuPageInfo $html
      $intro = Get-CleanText ([string](Get-Prop $it 'intro_text'))
      $desc = if ($intro) { $intro } else { $info.Description }
      $img = if ($info.Image) { $info.Image } else { Get-TuApiImage $it }
      $soldDoorNote = ($html -match '(?i)aan de deur')

      # uitvoeringen in het bereik, gegroepeerd per dag + locatie (meerdere tijden -> sessies)
      $groups = New-Object System.Collections.Specialized.OrderedDictionary
      foreach ($r in @(Get-TuRows $html)) {
        $day = ConvertFrom-DutchDate $r.Date
        if (-not $day) { continue }
        $day = $day.Date
        if ($day -lt $From.Date -or $day -ge $To) { continue }
        $key = "$($day.ToString('yyyy-MM-dd'))|$($r.Location)"
        if (-not $groups.Contains($key)) { $groups[$key] = [System.Collections.Generic.List[object]]::new() }
        $groups[$key].Add(@{ Row = $r; Day = $day })
      }
      if ($groups.Count -eq 0) { Write-SourceLog "Tumult: geen uitvoering in bereik in de tabel van '$title'"; continue }

      foreach ($key in @($groups.Keys)) {
        $list = $groups[$key]
        $day = $list[0].Day
        $api = $occ["$url|$($day.ToString('yyyy-MM-dd'))"]
        if (-not $api) { $api = $it }
        $labels = @(@(Get-Prop $api 'labels') | Where-Object { $null -ne $_ })
        $statusLabels = @($labels | Where-Object { (Get-Prop $_ 'type') -eq 'status' } | ForEach-Object { [string](Get-Prop $_ 'title') })
        $labelTitles = @($labels | ForEach-Object { [string](Get-Prop $_ 'title') })

        $sessions = [System.Collections.Generic.List[object]]::new()
        $best = $null; $bestNote = $null; $start = $null; $end = $null; $ticketUrl = $null; $priceText = $null; $allDay = $false
        $rank = @{ 'available' = 6; 'limited' = 5; 'walkin' = 4; 'unknown' = 3; 'soldout' = 2; 'cancelled' = 1 }
        foreach ($e in $list) {
          $r = $e.Row
          $tt = Get-TuRowTimes $r $day
          $p = Get-TuPrice $r.Price
          if ($p -and -not $priceText) { $priceText = $p }
          $av = Get-TuRowAvailability $r $statusLabels $p
          $s = $tt[0]
          if (-not $s) { $s = $day; $allDay = $true }
          if (-not $start -or $s -lt $start) { $start = $s }
          if ($tt[1] -and (-not $end -or $tt[1] -gt $end)) { $end = $tt[1] }
          if ($r.BtnHref -and -not $ticketUrl) { $ticketUrl = $r.BtnHref }
          if (-not $best -or $rank[$av[0]] -gt $rank[$best]) { $best = $av[0]; $bestNote = $av[1] }
          if ($list.Count -gt 1 -and $tt[0]) {
            $sp = @{ Start = $tt[0]; Availability = $av[0] }
            if ($r.BtnHref) { $sp.TicketUrl = $r.BtnHref }
            $sessions.Add((New-Session @sp))
          }
        }
        if ($best -eq 'soldout' -and $soldDoorNote) { $bestNote = 'Uitverkocht; mogelijk nog kaarten aan de deur' }
        if ($labelTitles -contains 'Te gast' -and -not $bestNote) { $bestNote = $null }

        $loc = Get-TuLocation $list[0].Row.Location
        $cat = Get-TuCategory $title $desc $labelTitles $false ''
        $ev = @{
          Title = $title; Start = $start; Venue = $loc[0]; Category = $cat[0]; Subcategory = $cat[1]
          Availability = $best; Url = $url
        }
        if ($allDay -and $sessions.Count -eq 0) { $ev.AllDay = $true }
        if ($end -and -not $ev.AllDay) { $ev.End = $end }
        if ($loc[1]) { $ev.Address = $loc[1] }
        if ($priceText) { $ev.Price = $priceText }
        if ($bestNote) { $ev.AvailabilityNote = $bestNote }
        if ($ticketUrl) { $ev.TicketUrl = $ticketUrl }
        if ($img) { $ev.Image = $img }
        if ($desc) { $ev.Description = $desc }
        if ($sessions.Count -gt 1) { $ev.Sessions = $sessions.ToArray() }
        $k = "$url|$($start.ToString('yyyy-MM-dd HH:mm'))"
        if ($emitted.ContainsKey($k)) { continue }
        $emitted[$k] = $true
        New-Event @ev
      }
    }
    catch { Write-SourceLog "Tumult: fout bij '$title': $($_.Exception.Message)" }
  }

  # ---------- 2. Losse workshops ----------
  $seen = @{}
  $generic = 0
  foreach ($wl in $script:TuWorkshopLists) {
    $wsItems = @()
    try { $wsItems = @(Get-Prop (Invoke-FetchJson -Url "$($script:TuBase)/api/v1/courses?disciplines=$($wl.Q)" -Headers @{ 'Accept' = 'application/json' }) 'data') }
    catch { Write-SourceLog "Tumult: workshoplijst $($wl.Name) mislukt: $($_.Exception.Message)"; continue }
    foreach ($w in $wsItems) {
      if ($null -eq $w) { continue }
      $title = Get-CleanText ([string](Get-Prop $w 'title'))
      try {
        $id = [string](Get-Prop $w 'id')
        if ($seen.ContainsKey($id)) { continue }
        $seen[$id] = $true
        $url = [string](Get-Prop $w 'url')
        $fd = [string](Get-Prop $w 'formatted_date')
        $rng = Get-TuDayRange $fd
        if ($rng) {
          if ($rng[1] -lt $From.Date -or $rng[0] -ge $To) { continue }
        }
        else {
          # alleen een weekdag ("Zondag, ochtend"): de tabel op de detailpagina noemt de data
          if ($generic -ge $script:TuMaxGenericWorkshops) { continue }
          $generic++
        }
        if ($detailCount -ge $script:TuMaxDetails) { break }
        $detailCount++
        $html = Invoke-Fetch -Url $url
        $info = Get-TuPageInfo $html
        $labelTitles = @(@(Get-Prop $w 'labels') | Where-Object { $null -ne $_ } | ForEach-Object { [string](Get-Prop $_ 'title') })
        $statusLabels = @($labelTitles | Where-Object { $_ -match '(?i)uitverkocht|vol\b|wachtlijst|geannuleerd|vervalt' })
        $cat = Get-TuCategory $title '' $labelTitles $true $wl.Name
        $age = @($labelTitles | Where-Object { $_ -match '\d\s*jr' }) | Select-Object -First 1
        foreach ($r in @(Get-TuRows $html)) {
          $day = ConvertFrom-DutchDate $r.Date
          if (-not $day) { continue }
          $day = $day.Date
          if ($day -lt $From.Date -or $day -ge $To) { continue }
          if (($r.Lessons -and $r.Lessons -gt 2) -or ($r.SpanDays -and $r.SpanDays -gt 2)) { Write-SourceLog "Tumult: meerdaagse cursus overgeslagen: $title"; continue }
          $tt = Get-TuRowTimes $r $day
          $p = Get-TuPrice $r.Price
          $av = Get-TuRowAvailability $r $statusLabels $p
          if ($av[0] -eq 'walkin' -and -not $r.BtnHref) { $av = @('unknown', 'Geen inschrijfknop gevonden') }
          $note = $av[1]
          if ($av[0] -eq 'available' -and $info.Alert -match '(?i)aan de deur') { $note = 'Aanmelden niet verplicht; ook kaartjes aan de deur' }
          $ev = @{
            Title = $title; Start = $(if ($tt[0]) { $tt[0] } else { $day }); Venue = $script:TuVenue; Address = $script:TuAddress
            Category = $cat[0]; Subcategory = $(if ($age) { "$($cat[1]) ($age)" } else { $cat[1] }); Availability = $av[0]; Url = $url
          }
          if (-not $tt[0]) { $ev.AllDay = $true }
          if ($tt[1]) { $ev.End = $tt[1] }
          if ($p) { $ev.Price = $p }
          if ($note) { $ev.AvailabilityNote = $note }
          if ($r.BtnHref) { $ev.TicketUrl = $r.BtnHref }
          $wimg = if ($info.Image) { $info.Image } else { Get-TuApiImage $w }
          if ($wimg) { $ev.Image = $wimg }
          if ($info.Description) { $ev.Description = $info.Description }
          $k = "$url|$($ev.Start.ToString('yyyy-MM-dd HH:mm'))"
          if ($emitted.ContainsKey($k)) { continue }
          $emitted[$k] = $true
          New-Event @ev
        }
      }
      catch { Write-SourceLog "Tumult: fout bij workshop '$title': $($_.Exception.Message)" }
    }
  }
}
