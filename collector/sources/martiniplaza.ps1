# sources/martiniplaza.ps1 - MartiniPlaza (Leonard Springerlaan 2): theater, concerten, shows, beurzen, sport.
# Werkwijze:
#   1. Agenda-lijst via het endpoint dat de site zelf voor "meer laden" gebruikt, met datumfilter:
#      /nl/mvc/event/partial?view=list&p=<n>&StartDate=dd-MM-yyyy&EndDate=dd-MM-yyyy&guid=<agendablok>
#      (12 items per pagina; een item per voorstelling met data-program-id). De dataLayer-script op die pagina's
#      geeft per program-id datum + aanvangstijd ("18-12-2026 / 20:00") en de vanaf-prijs.
#   2. Detailpagina per productie: per voorstelling een ticket-block met knoptekst
#      "Bestel tickets" (te koop) / "Wachtlijst" (uitverkocht) / ... -> beschikbaarheid per program-id.
#   Ticketverkoop loopt via Ticketmatic; die widget wordt NIET aangeroepen (elke aanroep maakt daar een order aan).
#   Donar-wedstrijden worden overgeslagen (eigen bron).
$Source = @{ Id = 'martiniplaza'; Name = 'MartiniPlaza'; Url = 'https://www.martiniplaza.nl/agenda'; Priority = 10 }

$script:MpBase = 'https://www.martiniplaza.nl'
$script:MpGuid = '9ada5e71-8dd5-48c6-b9a5-9a2f139506a7'
$script:MpVenue = 'MartiniPlaza'
$script:MpAddress = 'Leonard Springerlaan 2'

function Get-MpCategory([string[]]$Labels, [string]$Title) {
  $genre = if ($Labels.Count) { $Labels[0] } else { '' }
  $all = ($Labels -join '|').ToLowerInvariant()
  switch -Regex ($genre.ToLowerInvariant()) {
    '^musical' { return @('theater', 'Musical') }
    '^toneel' { return @('theater', 'Toneel') }
    '^ballet' { return @('theater', 'Ballet') }
    '^cabaret' { return @('comedy', 'Cabaret') }
    '^show' { return @('theater', 'Show') }
    '^theatercollege' { return @('lezing', 'Theatercollege') }
    '^lezing' { return @('lezing', 'Lezing') }
    '^familie' { return @('familie', 'Familievoorstelling') }
    '^(muziek|concert)' { return @('muziek', 'Concert') }
    '^festival' { return @('evenement', 'Festival') }
    '^beurs' { return @('evenement', 'Beurs') }
    '^sport' { $sub = if ($Title -match '(?i)concours|paard') { 'Paardensport' } else { 'Sport' }; return @('sport', $sub) }
    '^(evenement|event)' { return @('evenement', 'Evenement') }
    '^congres' { return @('lezing', 'Congres') }
  }
  if ($all -match 'theater') { return @('theater', 'Theater') }
  if ($all -match 'muziek') { return @('muziek', 'Concert') }
  if ($all -match 'sport') { return @('sport', 'Sport') }
  if ($all -match 'beurs|event') { return @('evenement', 'Evenement') }
  return @('overig', $null)
}

function Get-MpListPage([int]$Page, [datetime]$From, [datetime]$To, [string]$Guid) {
  $sd = $From.ToString('dd-MM-yyyy', $script:Inv)
  $ed = $To.AddDays(-1).ToString('dd-MM-yyyy', $script:Inv)
  $url = "$($script:MpBase)/nl/mvc/event/partial?view=list&p=$Page&q=&genre=&StartDate=$sd&EndDate=$ed&label=&guid=$Guid"
  return Invoke-Fetch -Url $url
}

function Read-MpListItems([string]$Html) {
  # Lijstitems + dataLayer (program-id -> datum/tijd, prijs)
  $times = @{}
  foreach ($m in [regex]::Matches($Html, 'item_id:\s*(\d+),\s*price:\s*([\d.]+),.*?item_category3:\s*"([^"]*)"', 'Singleline')) {
    if (-not $times.ContainsKey($m.Groups[1].Value)) { $times[$m.Groups[1].Value] = @{ Price = $m.Groups[2].Value; When = $m.Groups[3].Value } }
  }
  $list = [System.Collections.Generic.List[object]]::new()
  $starts = [regex]::Matches($Html, '<div class="event list[^"]*">')
  for ($k = 0; $k -lt $starts.Count; $k++) {
    $s = $starts[$k].Index
    $e = if ($k + 1 -lt $starts.Count) { $starts[$k + 1].Index } else { $Html.Length }
    $b = $Html.Substring($s, $e - $s)
    $a = [regex]::Match($b, '<a data-program-id="(\d+)" href="([^"]+)">(.*?)</a>', 'Singleline')
    if (-not $a.Success) { continue }
    $progId = $a.Groups[1].Value
    $t = $times[$progId]
    $list.Add([pscustomobject]@{
        ProgramId = $progId
        Url       = Resolve-Url $script:MpBase $a.Groups[2].Value
        Title     = Get-CleanText $a.Groups[3].Value
        Labels    = @([regex]::Matches(([regex]::Match($b, '<div class="labels">(.*?)</div>', 'Singleline').Groups[1].Value), '<span>([^<]*)</span>') | ForEach-Object { Get-CleanText $_.Groups[1].Value })
        DayText   = Get-CleanText (([regex]::Match($b, '<span class="day">([^<]*)</span>').Groups[1].Value) + ' ' + ([regex]::Match($b, '<span class="month">([^<]*)</span>').Groups[1].Value))
        When      = $(if ($t) { $t.When } else { $null })
        PriceFrom = $(if ($t) { $t.Price } else { $null })
        Image     = Get-Attr ([regex]::Match($b, '<img\b[^>]*>').Value) 'src'
      })
  }
  return $list.ToArray()
}

function Get-MpDetail([string]$Url) {
  # Detailpagina: ticket-blocks per program-id + intro + algemene ticketlink.
  $html = Invoke-Fetch -Url $Url
  $r = @{ Blocks = @{}; Intro = $null; GenericLink = $null; GenericText = $null }
  $r.Intro = Get-CleanText ([regex]::Match($html, '<div class="intro-bold">(.*?)</div>', 'Singleline').Groups[1].Value)
  $ci = $html.IndexOf('<div class="ticket-block-container')
  if ($ci -lt 0) { return $r }
  $ce = $html.IndexOf('<div class="announcemenet-wrapper', $ci)
  if ($ce -lt 0) { $ce = [Math]::Min($html.Length, $ci + 60000) }
  $cont = $html.Substring($ci, $ce - $ci)
  $bs = [regex]::Matches($cont, '<div class="ticket-block[ "]')
  for ($k = 0; $k -lt $bs.Count; $k++) {
    $s = $bs[$k].Index
    $e = if ($k + 1 -lt $bs.Count) { $bs[$k + 1].Index } else { $cont.Length }
    $b = $cont.Substring($s, $e - $s)
    $link = [regex]::Match($b, '<a\b([^>]*class="[^"]*ticket-link[^"]*"[^>]*)>(.*?)</a>', 'Singleline')
    $btn = Get-CleanText ([regex]::Match($link.Groups[2].Value, '<span class="btn-text">(.*?)</span>', 'Singleline').Groups[1].Value)
    $href = Resolve-Url $script:MpBase (Get-Attr ('<a ' + $link.Groups[1].Value + '>') 'href')
    $progId = Get-Attr ('<a ' + $link.Groups[1].Value + '>') 'data-program-id'
    $info = @{
      Button = $btn; Href = $href
      Time   = Get-CleanText ([regex]::Match($b, 'Aanvang</p>\s*<p class="value">([^<]*)</p>').Groups[1].Value)
      Price  = Get-CleanText ([regex]::Match($b, 'Prijs v\.a\.</p>\s*<p class="value">([^<]*)</p>').Groups[1].Value)
      Text   = ConvertTo-PlainText $b
    }
    if ($progId) { $r.Blocks[$progId] = $info }
    elseif (-not $r.GenericLink) { $r.GenericLink = $href; $r.GenericText = $btn }
  }
  return $r
}

function Get-MpAvailability([string]$Button, [string]$Text) {
  $t = ("$Button").ToLowerInvariant()
  if ($t -match 'wachtlijst|uitverkocht|sold ?out') { return 'soldout' }
  if ($t -match 'geannuleerd|afgelast|vervalt|verplaatst') { return 'cancelled' }
  if ($t -match 'laatste') { return 'limited' }
  if ($t -match 'bestel|koop|reserveer|tickets|aanmelden|inschrijven') { return 'available' }
  $a = Get-AvailabilityFromText $Text
  return $a
}

function Get-MpDayTicketInfo([string]$Text, [datetime]$Date) {
  # Losse ticketpagina met een regel per dag (bijv. /nl/concours: "Maandag 21 december ... Dagkaart: EUR 10,- Tickets").
  if (-not $Text) { return $null }
  $months = @('januari', 'februari', 'maart', 'april', 'mei', 'juni', 'juli', 'augustus', 'september', 'oktober', 'november', 'december')
  $days = 'maandag|dinsdag|woensdag|donderdag|vrijdag|zaterdag|zondag'
  $t = $Text.ToLowerInvariant()
  $m = [regex]::Match($t, '\b(' + $days + ')\s+' + $Date.Day + '\s+' + $months[$Date.Month - 1] + '\b')
  if (-not $m.Success) { return $null }
  $rest = $t.Substring($m.Index + $m.Length)
  $nx = [regex]::Match($rest, '\b(' + $days + ')\s+\d{1,2}\s+[a-z]+|passe-partout')
  $seg = if ($nx.Success) { $rest.Substring(0, $nx.Index) } else { $rest.Substring(0, [Math]::Min(300, $rest.Length)) }
  $r = @{ Availability = $null; Note = $null; Price = $null }
  if ($seg -match 'uitverkocht|wachtlijst|sold ?out') { $r.Availability = 'soldout'; $r.Note = 'Uitverkocht' }
  elseif ($seg -match 'geannuleerd|afgelast') { $r.Availability = 'cancelled'; $r.Note = 'Geannuleerd' }
  elseif ($seg -match 'gratis (entree|toegang)') { $r.Availability = 'available'; $r.Price = 'Gratis'; $r.Note = 'Gratis entree, wel (gratis) ticket nodig' }
  elseif ($seg -match '\btickets?\b|bestel') { $r.Availability = 'available'; $r.Note = 'Dagkaart' }
  if (-not $r.Price) {
    $pm = [regex]::Match($seg, '(?:dagkaart|prijs|entree)\s*:?\s*(?:\p{Sc}|eur)\s*(\d+(?:[.,]\d{1,2})?)')
    if ($pm.Success) { $n = ConvertTo-Number $pm.Groups[1].Value; if ($n) { $r.Price = Format-Price $n } }
  }
  if (-not $r.Availability) { return $null }
  return $r
}

function Get-SourceEvents {
  param([datetime]$From, [datetime]$To)

  # 1. lijst (gefilterd op datum), pagina's van 12
  $items = [System.Collections.Generic.List[object]]::new()
  $guid = $script:MpGuid
  $page = 1
  $retried = $false
  while ($page -le 10) {
    $html = $null
    try { $html = Get-MpListPage $page $From $To $guid }
    catch { Write-SourceLog "MartiniPlaza: lijstpagina $page mislukt: $($_.Exception.Message)" }
    $got = @()
    if ($html) { $got = @(Read-MpListItems $html) }
    if ($page -eq 1 -and $got.Count -eq 0 -and -not $retried) {
      # agendablok-id kan veranderd zijn: opnieuw uit de agendapagina lezen
      $retried = $true
      $agenda = Invoke-Fetch -Url "$($script:MpBase)/nl/agenda"
      $gm = [regex]::Match($agenda, '[?&]guid=([0-9a-fA-F-]{36})')
      if ($gm.Success -and $gm.Groups[1].Value -ne $guid) { $guid = $gm.Groups[1].Value; Write-SourceLog "MartiniPlaza: nieuw agendablok-id $guid"; continue }
      if (@(Read-MpListItems $agenda).Count -eq 0) { throw 'MartiniPlaza: agenda niet leesbaar (geen event-items gevonden)' }
      break
    }
    foreach ($g in $got) { $items.Add($g) }
    if ($got.Count -lt 12) { break }
    $page++
  }
  Write-SourceLog "MartiniPlaza: $($items.Count) voorstellingen in de gefilterde agenda"

  # 2. per productie de detailpagina (beschikbaarheid per voorstelling)
  $details = @{}
  $ticketPages = @{}
  $seen = @{}
  foreach ($it in $items) {
    try {
      if ($seen.ContainsKey($it.ProgramId)) { continue }
      $seen[$it.ProgramId] = $true
      if ($it.Title -match '^\s*Donar\b' -or ($it.Url -match '/donar-')) { continue }

      $start = $null
      if ($it.When) {
        $wm = [regex]::Match($it.When, '(\d{1,2})-(\d{1,2})-(\d{4})(?:\s*/\s*(\d{1,2}):(\d{2}))?')
        if ($wm.Success) {
          $start = New-Object DateTime([int]$wm.Groups[3].Value, [int]$wm.Groups[2].Value, [int]$wm.Groups[1].Value)
          if ($wm.Groups[4].Success) { $start = $start.AddHours([int]$wm.Groups[4].Value).AddMinutes([int]$wm.Groups[5].Value) }
        }
      }
      if (-not $start) { $start = ConvertFrom-DutchDate $it.DayText }
      if (-not $start) { Write-SourceLog "MartiniPlaza: geen datum voor $($it.Title)"; continue }
      if ($start.Date -lt $From.Date -or $start -ge $To) { continue }

      if (-not $details.ContainsKey($it.Url)) {
        try { $details[$it.Url] = Get-MpDetail $it.Url } catch { Write-SourceLog "MartiniPlaza: detail mislukt ($($it.Url)): $($_.Exception.Message)"; $details[$it.Url] = $null }
      }
      $det = $details[$it.Url]
      $blk = $null
      if ($det -and $det.Blocks.ContainsKey($it.ProgramId)) { $blk = $det.Blocks[$it.ProgramId] }

      if ($start.TimeOfDay.TotalMinutes -eq 0 -and $blk -and $blk.Time) {
        $tt = Get-TimeFromText $blk.Time
        if ($tt) { $start = $start.Date.Add($tt) }
      }

      $title = $it.Title
      $forceSoldout = $false
      if ($title -match '(?i)\(\s*uitverkocht\s*\)') { $forceSoldout = $true; $title = ($title -replace '(?i)\s*\(\s*uitverkocht\s*\)', '').Trim() }

      $avail = $null; $note = $null; $ticketUrl = $null; $dayPrice = $null
      if ($blk) {
        $avail = Get-MpAvailability $blk.Button $blk.Text
        $ticketUrl = $blk.Href
        if ($avail -eq 'soldout' -and $blk.Button -match '(?i)wachtlijst') { $note = 'Uitverkocht (wachtlijst)' }
      }
      elseif ($det -and $det.GenericLink) {
        $ticketUrl = $det.GenericLink
        $note = 'Tickets en tijden via aparte pagina'
        if ($det.GenericLink -match '^https://www\.martiniplaza\.nl/') {
          if (-not $ticketPages.ContainsKey($det.GenericLink)) {
            try { $ticketPages[$det.GenericLink] = ConvertTo-PlainText (Invoke-Fetch -Url $det.GenericLink) }
            catch { Write-SourceLog "MartiniPlaza: ticketpagina mislukt ($($det.GenericLink)): $($_.Exception.Message)"; $ticketPages[$det.GenericLink] = '' }
          }
          $day = Get-MpDayTicketInfo $ticketPages[$det.GenericLink] $start
          if ($day) { $avail = $day.Availability; $note = $day.Note; $dayPrice = $day.Price }
        }
      }
      if ($forceSoldout) { $avail = 'soldout'; if (-not $note) { $note = 'Uitverkocht' } }
      if (-not $avail) { $avail = 'unknown' }

      $price = $dayPrice
      if (-not $price -and $blk -and $blk.Price) { $n = ConvertTo-Number $blk.Price; if ($null -ne $n -and $n -gt 0) { $price = 'v.a. ' + (Format-Price $n) } }
      if (-not $price -and $it.PriceFrom) { $n = ConvertTo-Number $it.PriceFrom; if ($null -ne $n -and $n -gt 0) { $price = 'v.a. ' + (Format-Price $n) } }

      $allDay = ($start.TimeOfDay.TotalMinutes -eq 0)
      $cat = Get-MpCategory $it.Labels $title
      $ev = @{
        Title = $title; Start = $start; Venue = $script:MpVenue; Address = $script:MpAddress
        Category = $cat[0]; Availability = $avail; Url = $it.Url
      }
      if ($allDay) { $ev.AllDay = $true }
      if ($cat[1]) { $ev.Subcategory = $cat[1] }
      if ($price) { $ev.Price = $price }
      if ($note) { $ev.AvailabilityNote = $note }
      if ($ticketUrl -and $ticketUrl -ne $it.Url) { $ev.TicketUrl = $ticketUrl }
      if ($it.Image) { $ev.Image = $it.Image }
      if ($det -and $det.Intro) { $ev.Description = $det.Intro }
      New-Event @ev
    }
    catch { Write-SourceLog "MartiniPlaza: fout bij '$($it.Title)': $($_.Exception.Message)" }
  }
}
