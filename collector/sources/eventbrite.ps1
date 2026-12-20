# sources/eventbrite.ps1 - Eventbrite-evenementen in de stad Groningen (incl. Haren, Hoogkerk, Ten Boer).
# Lijst: de zoekpagina /d/netherlands--groningen/all-events/ met start_date/end_date en een kaartvak (bbox)
# rond de gemeente; de gegevens staan in window.__SERVER_DATA__ (search_data.events.results).
# Alleen fysieke evenementen met een postcode in de gemeente Groningen; online, zakelijk
# (Eventbrite-categorie Business) en spam/MLM-achtige titels vallen af.
# Beschikbaarheid: per evenement de Eventbrite-pagina (JSON-LD offers.availability en eventStatus,
# plus "salesStatus" uit de paginadata); "fewTickets" in de lijst = limited. Zonder uitsluitsel: unknown.
$Source = @{ Id = 'eventbrite'; Name = 'Eventbrite'; Url = 'https://www.eventbrite.nl/d/netherlands--groningen/all-events/'; Priority = 5 }

$script:EbBbox = '6.45%2C53.13%2C6.72%2C53.29'
$script:EbSpamRx = '(?i)\b(webinar|online|forex|crypto|bitcoin|trading|beleggen|investeren|passive income|passief inkomen|wealth|rijk worden|financial freedom|financiele vrijheid|mlm|network marketing|business opportunity|dropshipping|real estate|vastgoed|sales training|millionaire|miljonair|speed ?dating|singles)\b'

function Test-EbPostcode([string]$Postcode) {
  $m = [regex]::Match("$Postcode", '^\s*(\d{4})')
  if (-not $m.Success) { return $false }
  $n = [int]$m.Groups[1].Value
  return (($n -ge 9711 -and $n -le 9756) -or $n -eq 9479 -or ($n -ge 9791 -and $n -le 9798))
}

function Get-EbCategory($Ev, [string]$Title) {
  # Eventbrite-formats: 1 congres, 2 lezing, 3 beurs, 4 conventie, 5 festival, 6 concert/voorstelling, 7 vertoning,
  # 8 diner/gala, 9 cursus/workshop, 10 netwerken, 11 feest, 13 toernooi, 14 spel/wedstrijd, 15 race, 16 tour, 17 attractie
  $tags = @(Get-Prop $Ev 'tags' | ForEach-Object { [string](Get-Prop $_ 'tag') })
  $fmt = @($tags | Where-Object { $_ -like 'EventbriteFormat/*' } | ForEach-Object { $_.Split('/')[1] })
  $cat = @($tags | Where-Object { $_ -like 'EventbriteCategory/*' } | ForEach-Object { $_.Split('/')[1] })
  if ($cat -contains '114') { if ($fmt -contains '6') { return 'muziek' } else { return 'overig' } }
  if ($fmt -contains '11') { return 'uitgaan' }
  if ($tags -contains 'EventbriteSubCategory/5010') { return 'comedy' }
  if ($cat -contains '103') { return 'muziek' }
  if ($cat -contains '104' -or $fmt -contains '7') { return 'film' }
  $byFormat = @{ '1' = 'lezing'; '2' = 'lezing'; '3' = 'evenement'; '4' = 'evenement'; '5' = 'evenement'; '6' = 'theater'; '9' = 'workshop'; '13' = 'sport'; '14' = 'actief'; '15' = 'sport'; '16' = 'actief'; '17' = 'evenement' }
  $byCat = @{ '102' = 'lezing'; '105' = 'theater'; '107' = 'actief'; '108' = 'sport'; '109' = 'actief'; '110' = 'evenement'; '112' = 'lezing'; '115' = 'familie'; '116' = 'evenement'; '117' = 'workshop'; '119' = 'workshop' }
  foreach ($f in $fmt) { if ($byFormat.ContainsKey($f)) { return $byFormat[$f] } }
  foreach ($c in $cat) { if ($byCat.ContainsKey($c)) { return $byCat[$c] } }
  if ($Title -match '(?i)run club|hardloop|\byoga\b|wandel|fiets|\brun\b') { return 'actief' }
  return 'overig'
}

function Get-EbDate([string]$Date, [string]$Time) {
  if (-not $Date) { return $null }
  $t = if ($Time -match '^\d{1,2}:\d{2}') { $Time } else { '00:00' }
  return ConvertFrom-IsoDate ("{0}T{1}:00" -f $Date, $t.Substring(0, 5))
}

function Get-EbPageStatus([string]$Url, [datetime]$Start) {
  # Beschikbaarheid van de Eventbrite-pagina: JSON-LD (offers/eventStatus) en salesStatus.
  $r = [pscustomobject]@{ Avail = $null; Note = $null; Price = $null; Desc = $null }
  $html = Invoke-Fetch -Url $Url -AllowHttpError
  if ($script:LastStatus -ge 400 -or -not $html) { Write-SourceLog "eventpagina HTTP $($script:LastStatus): $Url"; return $r }
  $evs = @(Get-JsonLdEvents $html)
  $e = $null
  foreach ($x in $evs) {
    $s = ConvertFrom-IsoDate ([string](Get-Prop $x 'startDate'))
    if ($s -and [math]::Abs(($s - $Start).TotalMinutes) -le 5) { $e = $x; break }
  }
  if (-not $e -and $evs.Count -eq 1) { $e = $evs[0] }
  if ($e) {
    $r.Avail = Get-SchemaAvailability $e
    $r.Price = Get-SchemaPrice $e
    if (-not $r.Price) {
      $of = @(Get-Prop $e 'offers')[0]
      $lo = ConvertTo-Number ([string](Get-Prop $of 'lowPrice')); $hi = ConvertTo-Number ([string](Get-Prop $of 'highPrice'))
      if ($null -ne $lo -and $lo -eq 0 -and ($null -eq $hi -or $hi -eq 0)) { $r.Price = 'Gratis' }
    }
    $r.Desc = [string](Get-Prop $e 'description')
  }
  $sm = [regex]::Match($html, '"salesStatus"\s*:\s*"([a-z_]+)"')
  if ($sm.Success) {
    switch ($sm.Groups[1].Value) {
      'sold_out' { $r.Avail = 'soldout' }
      'sales_ended' { if ($r.Avail -ne 'cancelled') { $r.Avail = $null; $r.Note = 'Online verkoop gesloten' } }
      'not_yet_on_sale' { if ($r.Avail -ne 'cancelled') { $r.Avail = $null; $r.Note = 'Verkoop nog niet gestart' } }
    }
  }
  return $r
}

function Get-SourceEvents {
  param([datetime]$From, [datetime]$To)
  $last = $To.AddDays(-1)
  $items = [System.Collections.Generic.List[object]]::new()
  $seen = @{}
  $pages = 1
  for ($page = 1; $page -le $pages -and $page -le 5; $page++) {
    $url = 'https://www.eventbrite.nl/d/netherlands--groningen/all-events/?page={0}&start_date={1}&end_date={2}&bbox={3}' -f $page, $From.ToString('yyyy-MM-dd'), $last.ToString('yyyy-MM-dd'), $script:EbBbox
    $html = Invoke-Fetch -Url $url
    $sd = Get-JsonAfter $html 'window.__SERVER_DATA__ ='
    $evData = Get-PropPath $sd 'search_data.events'
    if (-not $evData) {
      if ($page -eq 1) { throw "Eventbrite: geen zoekresultaten in de pagina (structuur veranderd of geblokkeerd?) $url" }
      break
    }
    $pc = Get-PropPath $evData 'pagination.page_count'
    if ($page -eq 1 -and $pc) { $pages = [int]$pc }
    foreach ($ev in @(Get-Prop $evData 'results')) {
      $id = [string](Get-Prop $ev 'id')
      if (-not $id -or $seen.ContainsKey($id)) { continue }
      $seen[$id] = $true
      $items.Add($ev)
    }
  }
  Write-SourceLog ("lijst: {0} evenementen in het kaartvak" -f $items.Count)

  foreach ($ev in $items) {
    $title = (Get-CleanText ([string](Get-Prop $ev 'name'))) -replace '^(?i)(gratis|free)\s*[|:-]\s*', ''
    try {
      if ((Get-Prop $ev 'is_online_event') -eq $true) { continue }
      $addr = Get-PropPath $ev 'primary_venue.address'
      $pc = [string](Get-Prop $addr 'postal_code')
      if (-not (Test-EbPostcode $pc)) { Write-SourceLog "buiten de stad ($pc $([string](Get-Prop $addr 'city'))): $title"; continue }
      $tags = @(Get-Prop $ev 'tags' | ForEach-Object { [string](Get-Prop $_ 'tag') })
      if ($tags -contains 'EventbriteCategory/101' -or $title -match $script:EbSpamRx) { Write-SourceLog "overgeslagen (zakelijk/spam): $title"; continue }
      $start = Get-EbDate ([string](Get-Prop $ev 'start_date')) ([string](Get-Prop $ev 'start_time'))
      if (-not $start) { continue }
      $end = Get-EbDate ([string](Get-Prop $ev 'end_date')) ([string](Get-Prop $ev 'end_time'))
      $noTime = -not ([string](Get-Prop $ev 'start_time'))
      $endCheck = if ($end) { $end } else { $start.Date.AddDays(1) }
      if ($start -ge $To -or $endCheck -lt $From) { continue }
      $url = [string](Get-Prop $ev 'url')

      $avail = 'unknown'; $note = $null; $price = $null; $desc = [string](Get-Prop $ev 'summary')
      if ((Get-Prop $ev 'is_cancelled') -eq $true) { $avail = 'cancelled' }
      else {
        $st = Get-EbPageStatus $url $start
        if ($st.Avail) { $avail = $st.Avail }
        if ($st.Note) { $note = $st.Note }
        if ($st.Price) { $price = $st.Price }
        if (-not $desc -and $st.Desc) { $desc = $st.Desc }
        $urg = @(Get-PropPath $ev 'urgency_signals.messages')
        if ($avail -eq 'available' -and $urg -contains 'fewTickets') { $avail = 'limited'; $note = 'Nog maar enkele tickets (Eventbrite)' }
        if ($avail -eq 'unknown' -and -not $note) { $note = 'Beschikbaarheid niet gecontroleerd' }
      }
      $venue = Get-CleanText ([string](Get-PropPath $ev 'primary_venue.name'))
      $street = Get-CleanText ([string](Get-Prop $addr 'address_1'))
      $city = Get-CleanText ([string](Get-Prop $addr 'city'))
      $address = (@($street, (("$pc $city").Trim())) | Where-Object { $_ }) -join ', '
      if (-not $venue) { $venue = $street }
      $img = [string](Get-PropPath $ev 'image.url')
      $p = @{
        Title = $title; Start = $start; Venue = $venue; Address = $address; Category = (Get-EbCategory $ev $title)
        Availability = $avail; Url = $url; TicketUrl = $url
      }
      if ($noTime) { $p.AllDay = $true } elseif ($end -and $end -gt $start) { $p.End = $end }
      if ($note) { $p.AvailabilityNote = $note }
      if ($price) { $p.Price = $price }
      if ($img) { $p.Image = $img }
      if ($desc) { $p.Description = (Get-ShortText (ConvertTo-PlainText $desc) 260) }
      $subName = @(Get-Prop $ev 'tags' | Where-Object { [string](Get-Prop $_ 'prefix') -eq 'EventbriteCategory' } | ForEach-Object { $loc = Get-PropPath $_ 'localized.display_name'; if ($loc) { $loc } else { Get-Prop $_ 'display_name' } })
      if ($subName.Count) { $p.Subcategory = [string]$subName[0] }
      New-Event @p
    }
    catch { Write-SourceLog "FOUT bij ${title}: $($_.Exception.Message)" }
  }
}
