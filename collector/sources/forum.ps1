# sources/forum.ps1 - Forum Groningen (Nieuwe Markt 1): films van het filmtheater + talks, evenementen, kids,
#   exposities en Storyworld. Bron: de agenda https://forum.nl/nl/agenda?start=<jjjjmmdd-jjjjmmdd>&locatie=forum-groningen
#   (50 regels per pagina, &p=N). Elke regel = een voorstelling met datum, tijd, prijs en knop:
#     "Tickets" (link naar tickets.forum.nl) -> available, knop met class btn-sold-out / "Uitverkocht" -> soldout,
#     "Aanmelden" -> available, "Meer info" + Gratis -> walkin. Regels zonder tijd ("Premiere") worden overgeslagen.
#   Omschrijving + zaal per titel via de preview-popup van de site (POST /nl/mvc/events/preview), binnen budget.
#   Films: een event per film per dag met sessies. Exposities/museum: doorlopend (AllDay) met openingstijden.
#   Spreekuren en basisvaardigheden (digitale hulp e.d.) worden overgeslagen: dat zijn geen uitjes.
#   Activiteiten in de wijkbibliotheken vallen buiten het filter locatie=forum-groningen.
$Source = @{ Id = 'forum'; Name = 'Forum Groningen'; Url = 'https://forum.nl/nl/agenda'; Priority = 10 }

$script:ForumBase = 'https://forum.nl'
$script:ForumVenue = 'Forum Groningen'
$script:ForumAddress = 'Nieuwe Markt 1, Groningen'
$script:ForumMaxRequests = 110
$script:ForumMaxPages = 15

function Get-ForumCleanUrl([string]$Url) {
  # De site plakt "?date=dd-mm-jjjj" achter links die al een query hebben; dat stuk eraf.
  if (-not $Url) { return $null }
  $u = $Url.Trim()
  if ($u.IndexOf('?') -ne $u.LastIndexOf('?')) { $u = $u -replace '\?date=\d{1,2}-\d{1,2}-\d{4}$', '' }
  return $u
}

function Get-ForumPrice([string]$Text) {
  if (-not $Text) { return $null }
  if ($Text -match '(?i)gratis|free') { return 'Gratis' }
  $n = ConvertTo-Number $Text
  if ($null -ne $n -and $n -gt 0) { return Format-Price $n }
  return $null
}

function Get-ForumCategory([string]$Type, [string[]]$Tags) {
  # Soort-tag van de agenda -> categorie van de app; $null = overslaan.
  $t = ([string]$Type).Trim().ToLowerInvariant()
  if ($t -match '^(film|kinderfilm|doc|docs|documentaire)$') { return 'film' }
  if ($t -match '^(expositie|tentoonstelling|museum)$') { return 'expo' }
  if ($t -match '^(spreekuur|basisvaardigheden)$') { return $null }
  if ($t -match '^(talk|talks|lezing|debat|literair|gesprek)') { return 'lezing' }
  if ($t -match '^(muziek|concert)') { return 'muziek' }
  if ($t -match '^(kids|familie|jeugd)') { return 'familie' }
  if ($t -match '^(cursus|workshop|masterclass)') { return 'workshop' }
  if ($t -match '^(comedy|cabaret)') { return 'comedy' }
  if ($t -match '^(theater|voorstelling|dans)') { return 'theater' }
  if ($t -match '^(feest|party|clubnacht)') { return 'uitgaan' }
  if (@($Tags | Where-Object { $_ -match '^(Tech|Smartlab|Maker)' }).Count) { return 'workshop' }
  return 'overig'
}

function Get-ForumRows([string]$Html) {
  # Alle agendaregels van een pagina als objecten.
  $parts = [regex]::Split($Html, '<div class="ticket-row')
  for ($k = 1; $k -lt $parts.Length; $k++) {
    $r = $parts[$k]
    $cut = $r.IndexOf('<div class="pagination')
    if ($cut -gt 0) { $r = $r.Substring(0, $cut) }
    $am = [regex]::Match($r, '<a\b[^>]*data-event-id[^>]*>')
    if (-not $am.Success) { continue }
    $a = $am.Value
    $href = Get-Attr $a 'href'
    $title = Get-CleanText (Get-Attr $a 'data-title')
    if (-not $title) { $title = Get-CleanText ([regex]::Match($r, '(?s)<h5[^>]*>(.*?)</h5>').Groups[1].Value) }
    $tags = @([regex]::Matches($r, '(?s)<span class="tag">(.*?)</span>') | ForEach-Object { Get-CleanText $_.Groups[1].Value } | Where-Object { $_ })
    $extra = @([regex]::Matches($r, '(?s)<span class="extra-info">(.*?)</span>') | ForEach-Object { Get-CleanText $_.Groups[1].Value } | Where-Object { $_ })
    $timeText = Get-CleanText ([regex]::Match($r, '(?s)<div class="time item">(.*?)</div>').Groups[1].Value)
    $priceText = Get-CleanText ([regex]::Match($r, '(?s)<div class="ticket item">(.*?)</div>').Groups[1].Value)
    $bm = [regex]::Match($r, '(?s)<button\b([^>]*)>(.*?)</button>')
    $btnTag = '<button ' + $bm.Groups[1].Value + '>'
    $img = Get-Attr ([regex]::Match($r, '<img\b[^>]*>').Value) 'src'
    $date = $null
    $dm = [regex]::Match(([string]$href + ' ' + [string](Get-Attr $btnTag 'data-href')), 'date=(\d{1,2})-(\d{1,2})-(\d{4})')
    if ($dm.Success) {
      try { $date = New-Object DateTime([int]$dm.Groups[3].Value, [int]$dm.Groups[2].Value, [int]$dm.Groups[1].Value) } catch { $date = $null }
    }
    [pscustomobject]@{
      EventId   = [string](Get-Attr $a 'data-event-id')
      ProgramId = [string](Get-Attr $a 'data-program-id')
      Title     = $title
      Href      = $href
      Url       = (Resolve-Url $script:ForumBase (([string]$href) -replace '\?.*$', ''))
      Type      = $(if ($tags.Count) { $tags[0] } else { '' })
      Tags      = $(if ($tags.Count -gt 1) { @($tags[1..($tags.Count - 1)]) } else { @() })
      Extra     = $extra
      TimeText  = $timeText
      Price     = (Get-ForumPrice $priceText)
      BtnHref   = (Get-ForumCleanUrl (Get-Attr $btnTag 'data-href'))
      BtnClass  = [string](Get-Attr $btnTag 'class')
      BtnLabel  = (Get-CleanText $bm.Groups[2].Value)
      Image     = $img
      Date      = $date
    }
  }
}

function Get-ForumAvailability($Row) {
  if ($Row.BtnClass -match 'sold-?out' -or $Row.BtnLabel -match '(?i)uitverkocht|sold ?out') { return 'soldout' }
  $t = Get-AvailabilityFromText ($Row.BtnLabel + ' ' + $Row.TimeText + ' ' + ($Row.Extra -join ' '))
  if ($t -eq 'cancelled' -or $t -eq 'soldout' -or $t -eq 'limited') { return $t }
  if ($Row.BtnLabel -match '(?i)^(tickets?|kaarten|bestel|koop|reserveer|boek)') { return 'available' }
  if ($Row.BtnLabel -match '(?i)aanmeld|inschrijv') { return 'available' }
  if ($Row.Price -eq 'Gratis') { return 'walkin' }
  return 'unknown'
}

function Get-ForumPreview([string]$EventId, [string]$ProgramId) {
  # Korte omschrijving en zaal uit de preview-popup van de agenda.
  $body = 'eventId={0}&programId={1}' -f $EventId, $ProgramId
  $h = Invoke-Fetch -Url ($script:ForumBase + '/nl/mvc/events/preview') -Method POST -Body $body `
    -ContentType 'application/x-www-form-urlencoded; charset=UTF-8' -Headers @{ 'X-Requested-With' = 'XMLHttpRequest' }
  return [pscustomobject]@{
    Text     = (Get-CleanText ([regex]::Match($h, '(?s)<div class="text">(.*?)</div>').Groups[1].Value))
    Location = (Get-CleanText ([regex]::Match($h, '(?s)<p class="location[^"]*">(.*?)</p>').Groups[1].Value))
  }
}

function Get-ForumTimes($Row) {
  # Start en eind (Nederlandse tijd) uit "15:00 - 17:40"; $null als er geen tijd staat.
  $m = [regex]::Match([string]$Row.TimeText, '(\d{1,2})[:.](\d{2})(?:\s*[-' + [char]0x2013 + ']\s*(\d{1,2})[:.](\d{2}))?')
  if (-not $m.Success -or $null -eq $Row.Date) { return $null }
  $start = $Row.Date.AddHours([int]$m.Groups[1].Value).AddMinutes([int]$m.Groups[2].Value)
  $end = $null
  if ($m.Groups[3].Success) {
    $end = $Row.Date.AddHours([int]$m.Groups[3].Value).AddMinutes([int]$m.Groups[4].Value)
    if ($end -le $start) { $end = $end.AddDays(1) }
  }
  return [pscustomobject]@{ Start = $start; End = $end }
}

function Get-SourceEvents {
  param([datetime]$From, [datetime]$To)
  $now = Get-NowNL
  $last = $To.AddDays(-1)
  if ($last -lt $From) { $last = $From }
  $listUrl = '{0}/nl/agenda?start={1}-{2}&locatie=forum-groningen' -f $script:ForumBase, $From.ToString('yyyyMMdd', $script:Inv), $last.ToString('yyyyMMdd', $script:Inv)

  # 1. Agenda ophalen (alle pagina's)
  $html = Invoke-Fetch -Url $listUrl
  if ($html -notmatch 'calendar-day|ticket-row') { throw 'Forum: agendapagina niet herkend (geen calendar-day/ticket-row)' }
  $rows = [System.Collections.Generic.List[object]]::new()
  foreach ($x in @(Get-ForumRows $html)) { $rows.Add($x) }
  $pages = 1
  foreach ($m in [regex]::Matches($html, 'title="Pagina (\d+)"')) { if ([int]$m.Groups[1].Value -gt $pages) { $pages = [int]$m.Groups[1].Value } }
  if ($pages -gt $script:ForumMaxPages) { Write-SourceLog "Let op: $pages pagina's, alleen de eerste $($script:ForumMaxPages) opgehaald" }
  for ($p = 2; $p -le [Math]::Min($pages, $script:ForumMaxPages); $p++) {
    try { foreach ($x in @(Get-ForumRows (Invoke-Fetch -Url ($listUrl + '&p=' + $p)))) { $rows.Add($x) } }
    catch { Write-SourceLog "FOUT agendapagina $p : $($_.Exception.Message)" }
  }
  Write-SourceLog ('{0} agendaregels op {1} pagina(s)' -f $rows.Count, $pages)

  # 2. Regels filteren en indelen
  $films = [ordered]@{}; $expos = [ordered]@{}; $others = [System.Collections.Generic.List[object]]::new()
  $order = New-Object System.Collections.Generic.List[string]
  $seenProg = @{}
  foreach ($r in $rows) {
    try {
      if ($r.ProgramId -eq '-1' -or -not $r.Title -or $null -eq $r.Date) { continue }
      if ($r.ProgramId) {
        if ($seenProg.ContainsKey($r.ProgramId)) { continue }   # zelfde voorstelling op twee pagina's
        $seenProg[$r.ProgramId] = $true
      }
      if ($r.Date -lt $From.Date -or $r.Date -ge $To) { continue }
      $cat = Get-ForumCategory $r.Type $r.Tags
      if (-not $cat) { continue }
      $tm = Get-ForumTimes $r
      if ($null -eq $tm) { Write-SourceLog "Geen tijd bij '$($r.Title)' ($($r.TimeText)), overgeslagen"; continue }
      $r | Add-Member -NotePropertyName Start -NotePropertyValue $tm.Start
      $r | Add-Member -NotePropertyName End -NotePropertyValue $tm.End
      $r | Add-Member -NotePropertyName Category -NotePropertyValue $cat
      $r | Add-Member -NotePropertyName Availability -NotePropertyValue (Get-ForumAvailability $r)
      $key = if ($r.EventId) { $r.EventId } else { $r.Title }
      if ($order -notcontains $key) { $order.Add($key) }
      if ($cat -eq 'film') {
        $fk = $key + '|' + $r.Date.ToString('yyyyMMdd', $script:Inv)
        if (-not $films.Contains($fk)) { $films[$fk] = [System.Collections.Generic.List[object]]::new() }
        $films[$fk].Add($r)
      }
      elseif ($cat -eq 'expo') {
        if (-not $expos.Contains($key)) { $expos[$key] = [System.Collections.Generic.List[object]]::new() }
        $expos[$key].Add($r)
      }
      else { $others.Add($r) }
    }
    catch { Write-SourceLog "FOUT regel '$($r.Title)': $($_.Exception.Message)" }
  }

  # 3. Omschrijvingen via de preview (per titel een keer, in agendavolgorde, binnen budget)
  $firstRow = @{}
  foreach ($r in $rows) { $k = if ($r.EventId) { $r.EventId } else { $r.Title }; if (-not $firstRow.ContainsKey($k) -and $r.ProgramId -and $r.ProgramId -ne '-1') { $firstRow[$k] = $r } }
  $previews = @{}
  foreach ($k in $order) {
    if ($script:FetchCount -ge $script:ForumMaxRequests) { Write-SourceLog 'Request-budget op: niet alle omschrijvingen opgehaald'; break }
    $fr = $firstRow[$k]
    if (-not $fr -or -not $fr.EventId) { continue }
    try { $previews[$k] = Get-ForumPreview $fr.EventId $fr.ProgramId }
    catch { Write-SourceLog "Preview $($fr.Title) mislukt: $($_.Exception.Message)" }
  }

  # 4a. Films: een event per film per dag, met sessies
  foreach ($fk in @($films.Keys)) {
    try {
      $g = @($films[$fk] | Sort-Object Start)
      $r0 = $g[0]
      $sess = @($g | Where-Object { $_.Start -ge $now })
      if (-not $sess.Count) { continue }
      $open = @($sess | Where-Object { $_.Availability -ne 'soldout' -and $_.Availability -ne 'cancelled' })
      if (@($sess | Where-Object { $_.Availability -eq 'available' -or $_.Availability -eq 'limited' -or $_.Availability -eq 'walkin' }).Count) { $avail = 'available' }
      elseif ($open.Count) { $avail = 'unknown' }
      elseif (@($sess | Where-Object { $_.Availability -eq 'cancelled' }).Count -eq $sess.Count) { $avail = 'cancelled' }
      else { $avail = 'soldout' }
      $first = if ($open.Count) { $open[0] } else { $sess[0] }
      $sessObjs = @(foreach ($s in $sess) {
          $ticket = if ($s.BtnHref -and $s.BtnHref -notmatch '/nl/agenda/') { $s.BtnHref } else { $null }
          New-Session -Start $s.Start -TicketUrl $ticket -Availability $s.Availability -Label (($s.Extra | Select-Object -Unique) -join ', ')
        })
      $prices = @($sess | ForEach-Object { ConvertTo-Number $_.Price } | Where-Object { $null -ne $_ -and $_ -gt 0 })
      $price = $null
      if ($prices.Count) { $price = Format-Price (($prices | Measure-Object -Minimum).Minimum) (($prices | Measure-Object -Maximum).Maximum) }
      $type = [string]$r0.Type
      $sub = @()
      if ($type -match '^(?i)kinderfilm') { $sub += 'Kinderfilm' } elseif ($type -match '^(?i)doc') { $sub += 'Documentaire' }
      $sub += @($r0.Tags | Where-Object { $_ -and $_ -notmatch '^(?i)(kinderfilm|film)$' })
      $k = if ($r0.EventId) { $r0.EventId } else { $r0.Title }
      $desc = $null
      if ($previews.ContainsKey($k)) { $desc = $previews[$k].Text }
      $ticketUrl = if ($first.BtnHref -and $first.BtnHref -notmatch '/nl/agenda/') { $first.BtnHref } else { $null }
      $note = $null
      if ($avail -eq 'soldout') { $note = 'Alle voorstellingen van deze dag zijn uitverkocht' }
      New-Event -Title $r0.Title -Start $first.Start -Venue $script:ForumVenue -Address $script:ForumAddress -Category 'film' `
        -Subcategory (($sub | Select-Object -Unique) -join ', ') -Price $price -Availability $avail -AvailabilityNote $note `
        -Url $r0.Url -TicketUrl $ticketUrl -Image $r0.Image -Description $desc -Sessions $sessObjs
    }
    catch { Write-SourceLog "FOUT film '$fk': $($_.Exception.Message)" }
  }

  # 4b. Exposities en Storyworld: doorlopend; aaneengesloten dagen met dezelfde openingstijden worden een event
  foreach ($k in @($expos.Keys)) {
    try {
      $days = @($expos[$k] | Sort-Object Date)
      $groups = [System.Collections.Generic.List[object]]::new()
      $cur = $null
      foreach ($d in $days) {
        $hours = '{0}-{1}' -f $d.Start.ToString('HH.mm', $script:Inv), $(if ($d.End) { $d.End.ToString('HH.mm', $script:Inv) } else { '' })
        $hours = $hours.TrimEnd('-')
        if ($cur -and $cur.Hours -eq $hours -and $d.Date -eq $cur.Last.AddDays(1)) { $cur.Last = $d.Date; $cur.Rows.Add($d); continue }
        if ($cur -and $d.Date -eq $cur.Last) { continue }
        $cur = [pscustomobject]@{ First = $d.Date; Last = $d.Date; Hours = $hours; Rows = ([System.Collections.Generic.List[object]]::new()) }
        $cur.Rows.Add($d)
        $groups.Add($cur)
      }
      foreach ($gr in $groups) {
        $r0 = $gr.Rows[0]
        $avs = @($gr.Rows | ForEach-Object { $_.Availability })
        $avail = if ($avs -contains 'available') { 'available' } elseif ($avs -contains 'walkin') { 'walkin' } elseif ($avs -contains 'limited') { 'limited' } elseif ($avs -contains 'unknown') { 'unknown' } else { $avs[0] }
        $desc = $null
        if ($previews.ContainsKey($k)) { $desc = $previews[$k].Text }
        $sub = if ($r0.Type -match '^(?i)museum') { 'Museum' } else { 'Expositie' }
        $ticketUrl = if ($r0.BtnHref -and $avail -ne 'walkin') { $r0.BtnHref -replace '\?date=.*$', '' } else { $null }
        New-Event -Title $r0.Title -Start $gr.First -End $gr.Last -AllDay -Hours $gr.Hours -Venue $script:ForumVenue `
          -Address $script:ForumAddress -Category 'expo' -Subcategory $sub -Price $r0.Price -Availability $avail `
          -Url $r0.Url -TicketUrl $ticketUrl -Image $r0.Image -Description $desc
      }
    }
    catch { Write-SourceLog "FOUT expositie '$k': $($_.Exception.Message)" }
  }

  # 4c. Overige activiteiten: een event per regel (dubbele titel+tijd samengevoegd)
  $seen = @{}
  foreach ($r in @($others | Sort-Object Start)) {
    try {
      $endCheck = if ($r.End) { $r.End } else { $r.Start.AddHours(1) }
      if ($endCheck -lt $now) { continue }
      $dk = $r.Title + '|' + $r.Start.ToString('yyyyMMddHHmm', $script:Inv)
      if ($seen.ContainsKey($dk)) { continue }
      $seen[$dk] = $true
      $k = if ($r.EventId) { $r.EventId } else { $r.Title }
      $desc = $null; $room = $null
      if ($previews.ContainsKey($k)) { $desc = $previews[$k].Text; $room = $previews[$k].Location }
      $avail = $r.Availability
      $note = $null
      if ($avail -eq 'walkin' -and $desc -match '(?i)aanmeld|inschrijv|reserveer|reserveren' -and $desc -notmatch '(?i)niet nodig|zonder aanmeld|vrije inloop|binnenlopen|inloop') {
        $avail = 'unknown'; $note = 'Gratis; mogelijk vooraf aanmelden, zie de site'
      }
      if ($r.BtnLabel -match '(?i)aanmeld|inschrijv') { $note = 'Vooraf aanmelden' }
      if ($avail -eq 'walkin' -and -not $note) { $note = 'Gratis, vrij binnenlopen' }
      $ticketUrl = $null
      if ($r.BtnHref -and $r.BtnHref -notmatch '/nl/agenda/') { $ticketUrl = $r.BtnHref }
      $sub = @($r.Type) + @($r.Tags) | Where-Object { $_ } | Select-Object -Unique
      $venue = $script:ForumVenue
      New-Event -Title $r.Title -Start $r.Start -End $r.End -Venue $venue -Address $script:ForumAddress -Category $r.Category `
        -Subcategory ($sub -join ', ') -Price $r.Price -Availability $avail -AvailabilityNote $note -Url $r.Url -TicketUrl $ticketUrl `
        -Image $r.Image -Description $desc
    }
    catch { Write-SourceLog "FOUT activiteit '$($r.Title)': $($_.Exception.Message)" }
  }
}
