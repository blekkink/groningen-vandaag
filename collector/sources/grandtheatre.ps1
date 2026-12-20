# sources/grandtheatre.ps1 - Grand Theatre Groningen (Grote Markt 35).
# Werkwijze:
#   1. https://www.grandtheatregroningen.nl/nl/programma (server-side HTML, Kirby): per productie een <li class="event-container">
#      met titel/subtitel, korte tekst, tags, afbeelding en per speeldatum een "Tickets"-knop naar Ticketworks
#      (.../mtTicket/performance/<id>).
#   2. Ticketworks-programma https://tickets.grandtheatregroningen.nl/mtTicket/program (server-side HTML):
#      per voorstelling (data-id) een "Bestellen"-knop of een label ("Uitverkocht", ...). Dat is de beschikbaarheid.
#      Staat een voorstelling niet op die pagina, dan wordt de Ticketworks-bestelpagina zelf bekeken.
#   3. Detailpagina per productie in het bereik: prijzen, zaal, duur.
$Source = @{ Id = 'grandtheatre'; Name = 'Grand Theatre Groningen'; Url = 'https://www.grandtheatregroningen.nl/nl/programma'; Priority = 10 }

$script:GtVenue = 'Grand Theatre'
$script:GtAddress = 'Grote Markt 35'
$script:GtTicketBase = 'https://tickets.grandtheatregroningen.nl'

function Get-GtCategory([string[]]$Tags, [string]$Text) {
  # @(categorie, subcategorie) op basis van tags en tekst.
  $tg = ($Tags -join ' | ').ToLowerInvariant()
  $t = $Text.ToLowerInvariant()
  if ($tg -match 'kindervoorstelling|kinderactiviteit|kinderprogramma|jeugd') { return @('familie', 'Jeugdtheater') }
  if ($tg -match 'workshop' -or $t -match '\bworkshop') { return @('workshop', 'Workshop') }
  if ($t -match 'filmclub|\bfilm\b|screening') { return @('film', 'Filmclub') }
  if ($tg -match 'music and concerts' -or $t -match '\bconcert|\bmuziek|\bband\b|\bdj\b') { return @('muziek', 'Concert') }
  if ($t -match '\blezing|\bgesprek|\btalk\b|\bsalon|\bdebat') { return @('lezing', 'Talk') }
  if ($t -match 'dansvoorstelling|\bdans|choreogra|\bdansers') { return @('theater', 'Dans') }
  if ($tg -match 'woordkunst' -or $t -match 'spoken word|po.zie') { return @('theater', 'Woordkunst') }
  if ($t -match '\(wip\)|toonmoment|work in progress|try-?out') { return @('theater', 'Work in progress') }
  if ($t -match '\bperformance') { return @('theater', 'Performance') }
  return @('theater', 'Theater')
}

function Get-GtTicketPageAvailability([string]$Html) {
  # Ticketworks-bestelpagina: plus-knoppen per prijs = te koop; anders tekst ("uitverkocht", ...).
  if (-not $Html) { return $null }
  $area = $Html
  $i = $Html.IndexOf('id="reservationPerformance"')
  if ($i -ge 0) { $area = $Html.Substring($i) }
  if ($area -match 'btn-lg plus"' -or $area -match 'choose-tickets-rank-price') { return 'available' }
  $txt = ConvertTo-PlainText $area
  $a = Get-AvailabilityFromText $txt
  if ($a -and $a -ne 'available') { return $a }
  return $null
}

function Get-GtProgram {
  # Ticketworks-programma -> hashtable id -> @{ Start; Title; Hall; Availability; Note; EventType }
  $map = @{}
  $html = Invoke-Fetch -Url "$($script:GtTicketBase)/mtTicket/program"
  foreach ($m in [regex]::Matches($html, '<div class=''mtPerformance mtProgramPerformance''([^>]*)>(.*?)</div>', 'Singleline')) {
    try {
      $tag = '<div ' + $m.Groups[1].Value + '>'
      $body = $m.Groups[2].Value
      $id = Get-Attr $tag 'data-id'
      if (-not $id) { continue }
      $dateText = Get-CleanText ([regex]::Match($body, '<span class=''date''>(.*?)</span>', 'Singleline').Groups[1].Value)
      $start = ConvertFrom-DutchDate $dateText
      $hall = Get-CleanText ([regex]::Match($body, '<span class=''location''>(.*?)</span>', 'Singleline').Groups[1].Value)
      $label = Get-CleanText ([regex]::Match($body, '<span class=''label[^'']*''>(.*?)</span>', 'Singleline').Groups[1].Value)
      $order = [regex]::Match($body, '<span class=''order''>(.*?)</span>', 'Singleline').Groups[1].Value
      $avail = $null; $note = $null
      if ($order -match '(?i)bestellen|order|reserveren') { $avail = 'available' }
      elseif ($label) {
        $avail = Get-AvailabilityFromText $label
        if (-not $avail) { $avail = 'unknown' }
        $note = $label
      }
      $map[$id] = @{
        Start = $start; Title = Get-CleanText ([regex]::Match($body, '<h3>(.*?)</h3>', 'Singleline').Groups[1].Value)
        Hall = $hall; Availability = $avail; Note = $note; EventType = [string](Get-Attr $tag 'data-eventtype')
      }
    }
    catch { Write-SourceLog "GT: Ticketworks-item overgeslagen: $($_.Exception.Message)" }
  }
  Write-SourceLog "GT: $($map.Count) voorstellingen op het Ticketworks-programma"
  return $map
}

function Get-GtDetailInfo([string]$Url) {
  # Prijzen, zaal en duur van de detailpagina.
  $r = @{ Price = $null; Hall = $null; Minutes = $null }
  $html = Invoke-Fetch -Url $Url
  $info = [regex]::Match($html, '<li class="event-item-4 text">(.*?)</li>\s*</ul>', 'Singleline').Groups[1].Value
  if (-not $info) { $info = $html }
  $pm = [regex]::Match($info, 'Prijzen.*?</figcaption>', 'Singleline')
  if ($pm.Success) {
    $nums = @([regex]::Matches($pm.Value, '(?:\p{Sc}|EUR|&euro;)\s*(\d+(?:[.,]\d{1,2})?)') | ForEach-Object { ConvertTo-Number $_.Groups[1].Value } | Where-Object { $null -ne $_ })
    if ($nums.Count) {
      $min = ($nums | Measure-Object -Minimum).Minimum; $max = ($nums | Measure-Object -Maximum).Maximum
      $r.Price = if ($max -le 0) { 'Gratis' } else { Format-Price $min $max }
    }
    elseif ($pm.Value -match '(?i)gratis|vrije toegang|free') { $r.Price = 'Gratis' }
  }
  $lm = [regex]::Match($info, 'Locatie\s*</div>\s*(.*?)</figcaption>', 'Singleline')
  if ($lm.Success) { $r.Hall = Get-CleanText $lm.Groups[1].Value }
  $dm = [regex]::Match($info, 'Duur.*?(\d{2,3})\s*min', 'Singleline')
  if ($dm.Success) { $r.Minutes = [int]$dm.Groups[1].Value }
  return $r
}

function Get-SourceEvents {
  param([datetime]$From, [datetime]$To)

  $html = Invoke-Fetch -Url $Source.Url
  $starts = [regex]::Matches($html, '<li class="event-container[^"]*">')
  if ($starts.Count -eq 0) { throw 'Grand Theatre: geen <li class="event-container"> gevonden op de programmapagina (layout gewijzigd?)' }

  # 1. programma-lijst lezen: productie + speeldata
  $perfs = [System.Collections.Generic.List[object]]::new()
  for ($k = 0; $k -lt $starts.Count; $k++) {
    try {
      $s = $starts[$k].Index
      $e = if ($k + 1 -lt $starts.Count) { $starts[$k + 1].Index } else { $html.IndexOf('</main>', $s) }
      if ($e -le $s) { $e = $html.Length }
      $block = $html.Substring($s, $e - $s)
      $url = Resolve-Url $Source.Url ([regex]::Match($block, '<a href="([^"]+)" class="overlay-link"').Groups[1].Value)
      $h1 = [regex]::Match($block, '<li class="event-item-2">.*?<h1>(.*?)</h1>', 'Singleline').Groups[1].Value
      $main = Get-CleanText ([regex]::Replace($h1, '<span class="mc-text">.*?</span>', '', 'Singleline'))
      $sub = Get-CleanText ([regex]::Match($h1, '<span class="mc-text">(.*?)</span>', 'Singleline').Groups[1].Value)
      if (-not $main) { continue }
      $title = if ($sub) { "$main - $sub" } else { $main }
      $tagline = Get-CleanText ([regex]::Match($block, '<p class="mobile">(.*?)</p>', 'Singleline').Groups[1].Value)
      $tags = @([regex]::Matches($block, '<a class="labels mc-label"[^>]*>([^<]*)</a>') | ForEach-Object { Get-CleanText $_.Groups[1].Value })
      $img = [regex]::Match($block, 'background-image:url\(([^)]+)\)').Groups[1].Value.Trim('''', '"', ' ')
      foreach ($pt in [regex]::Matches($block, '<ul class="playtime order">(.*?)</ul>', 'Singleline')) {
        $p = $pt.Groups[1].Value
        $h1s = @([regex]::Matches($p, '<h1>(.*?)</h1>', 'Singleline') | ForEach-Object { Get-CleanText $_.Groups[1].Value })
        $start = ConvertFrom-DutchDate (($h1s -join ' ') -replace '/', ' ')
        $note = Get-CleanText ([regex]::Match($p, '<h6>(.*?)</h6>', 'Singleline').Groups[1].Value)
        $tm = [regex]::Match($p, 'href="([^"]*mtTicket/performance/\s*(\d+)[^"]*)"')
        $btn = Get-CleanText ([regex]::Match($p, '<span class="ticket-button[^"]*">(.*?)</span>', 'Singleline').Groups[1].Value)
        $perfs.Add([pscustomobject]@{
            Title = $title; Url = $url; Tagline = $tagline; Tags = $tags; Image = $img; Start = $start; Note = $note
            PerfId = $(if ($tm.Success) { $tm.Groups[2].Value } else { $null }); Button = $btn; Text = (ConvertTo-PlainText $p)
          })
      }
    }
    catch { Write-SourceLog "GT: productie overgeslagen: $($_.Exception.Message)" }
  }
  Write-SourceLog "GT: $($perfs.Count) speeldata op de programmapagina"

  # 2. Ticketworks-programma (beschikbaarheid per voorstelling)
  $tw = @{}
  try { $tw = Get-GtProgram } catch { Write-SourceLog "GT: Ticketworks-programma niet leesbaar: $($_.Exception.Message)" }

  $details = @{}
  $seenIds = @{}
  foreach ($pf in $perfs) {
    try {
      $twi = $null
      if ($pf.PerfId -and $tw.ContainsKey($pf.PerfId)) { $twi = $tw[$pf.PerfId]; $seenIds[$pf.PerfId] = $true }
      $start = $pf.Start
      if ($twi -and $twi.Start) {
        if ($start -and $twi.Start.Date -eq $start.Date -and $twi.Start -ne $start) { Write-SourceLog "GT: tijdverschil site/Ticketworks voor $($pf.Title): $start vs $($twi.Start); Ticketworks aangehouden" }
        $start = $twi.Start
      }
      if (-not $start) { continue }
      if ($start -lt $From -or $start -ge $To) { continue }

      $avail = $null; $note = $null; $hall = $null
      $ticketUrl = if ($pf.PerfId) { "$($script:GtTicketBase)/mtTicket/performance/$($pf.PerfId)" } else { $null }
      if ($twi) { $avail = $twi.Availability; $note = $twi.Note; $hall = $twi.Hall }
      if (-not $avail -and $pf.PerfId) {
        try { $avail = Get-GtTicketPageAvailability (Invoke-Fetch -Url $ticketUrl) }
        catch { Write-SourceLog "GT: bestelpagina niet leesbaar ($ticketUrl): $($_.Exception.Message)" }
      }
      if (-not $avail) { $avail = Get-AvailabilityFromText ($pf.Button + ' ' + $pf.Text) }
      if (-not $avail) { $avail = 'unknown' }

      $info = $null
      if ($pf.Url) {
        if (-not $details.ContainsKey($pf.Url)) {
          try { $details[$pf.Url] = Get-GtDetailInfo $pf.Url } catch { Write-SourceLog "GT: detailpagina mislukt ($($pf.Url)): $($_.Exception.Message)"; $details[$pf.Url] = $null }
        }
        $info = $details[$pf.Url]
      }
      if (-not $hall -and $info) { $hall = $info.Hall }

      $cat = Get-GtCategory $pf.Tags ($pf.Title + ' ' + $pf.Tagline + ' ' + $pf.Note)
      $desc = $pf.Tagline
      if ($pf.Note -match '(?i)wip') { $desc = (('Work in progress. ' + $desc).Trim()) }
      if ($hall) { $desc = ((($desc + ' (' + $hall + ')').Trim())) }
      $ev = @{
        Title = $pf.Title; Start = $start; Venue = $script:GtVenue; Address = $script:GtAddress
        Category = $cat[0]; Subcategory = $cat[1]; Availability = $avail
      }
      if ($pf.Url) { $ev.Url = $pf.Url }
      if ($ticketUrl) { $ev.TicketUrl = $ticketUrl }
      if ($note) { $ev.AvailabilityNote = $note }
      if ($info -and $info.Price) { $ev.Price = $info.Price }
      if ($info -and $info.Minutes) { $ev.End = $start.AddMinutes($info.Minutes) }
      if ($pf.Image) { $ev.Image = $pf.Image }
      if ($desc) { $ev.Description = $desc }
      New-Event @ev
    }
    catch { Write-SourceLog "GT: fout bij '$($pf.Title)': $($_.Exception.Message)" }
  }

  # 3. voorstellingen die alleen in Ticketworks staan (reguliere programmering)
  foreach ($id in @($tw.Keys)) {
    try {
      if ($seenIds.ContainsKey($id)) { continue }
      $t = $tw[$id]
      if ($t.EventType -and $t.EventType -ne 'Programmering') { continue }
      if (-not $t.Start -or $t.Start -lt $From -or $t.Start -ge $To) { continue }
      if (-not $t.Title -or $t.Title -match '(?i)cadeau|voucher|arrangement') { continue }
      $avail = if ($t.Availability) { $t.Availability } else { 'unknown' }
      $cat = Get-GtCategory @() $t.Title
      $ev = @{
        Title = $t.Title; Start = $t.Start; Venue = $script:GtVenue; Address = $script:GtAddress; Category = $cat[0]; Subcategory = $cat[1]
        Availability = $avail; TicketUrl = "$($script:GtTicketBase)/mtTicket/performance/$id"
      }
      if ($t.Note) { $ev.AvailabilityNote = $t.Note }
      if ($t.Hall) { $ev.Description = "Zaal: $($t.Hall)" }
      New-Event @ev
    }
    catch { Write-SourceLog "GT: Ticketworks-voorstelling $id overgeslagen: $($_.Exception.Message)" }
  }
}
