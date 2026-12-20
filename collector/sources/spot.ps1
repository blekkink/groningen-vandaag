# sources/spot.ps1 - SPOT Groningen (De Oosterpoort + Stadsschouwburg + externe locaties).
# Werkwijze:
#   1. https://www.spotgroningen.nl/programma/ (server-side HTML): een <article class="program__item"> per voorstelling
#      met data-location/-genres/-subgenres, <time datetime>, titel/subtitel, korte tekst en een statuslabel
#      ("Uitverkocht", "Laatste kaarten", "Geannuleerd"). De JSON-LD op deze pagina is kapot (sjabloontekst): genegeerd.
#   2. Per voorstelling in het bereik: detailpagina (Ticketworks-id, JSON-LD met prijzen, tijdschema met zaal/einde)
#      + de live beschikbaarheids-webservice die de site zelf gebruikt: /webservice/availability/?id=<ticketworks-id>
#      (ticket_status O/S/C/H, ticket_onsale, sale_start/sale_end, sale_type, percentage_taken, pricing).
#   Beschikbaarheid: webservice (live) > statuslabel in de lijst > JSON-LD offers van de detailpagina > unknown.
$Source = @{ Id = 'spot'; Name = 'SPOT Groningen (De Oosterpoort / Stadsschouwburg)'; Url = 'https://www.spotgroningen.nl/programma/'; Priority = 10 }

$script:SpotMaxDetails = 55   # max. aantal voorstellingen waarvoor detailpagina + webservice worden opgehaald (2 requests per stuk)

$script:SpotVenues = @{
  'oosterpoort'         = @('De Oosterpoort', 'Trompsingel 27')
  'stadsschouwburg'     = @('Stadsschouwburg', 'Turfsingel 86')
  'machinefabriek'      = @('Machinefabriek', $null)
  'lutherse-kerk'       = @('Lutherse Kerk', 'Haddingestraat 23')
  'a-theater'           = @('A-Theater', $null)
  'usva'                = @('USVA', 'Munnekeholm 10')
  'stadspark-groningen' = @('Stadspark', $null)
  'martiniplaza'        = @('MartiniPlaza', 'Leonard Springerlaan 2')
  'europapark'          = @('Europapark', $null)
}

$script:SpotSubLabels = @{
  'ballet' = 'Ballet'; 'blues' = 'Blues'; 'circus-beeldend' = 'Circus'; 'cross-over' = 'Cross-over'; 'jeugd-dans' = 'Jeugddans'
  'dans-dance' = 'Dance'; 'hiphop' = 'Hiphop'; 'indie' = 'Indie'; 'jazz' = 'Jazz'; 'kamermuziek' = 'Kamermuziek'
  'jeugd-klassiek' = 'Klassiek'; 'kleinkunst' = 'Kleinkunst'; 'koren' = 'Koor'; 'metal-heavy' = 'Metal'; 'moderne-dans' = 'Moderne dans'
  'jeugd-muziek' = 'Jeugdmuziek'; 'muziektheater' = 'Muziektheater'; 'neoklassiek' = 'Neoklassiek'; 'opera' = 'Opera'
  'orkesten-ensembles' = 'Orkest'; 'pop-rock' = 'Pop/rock'; 'roots-americana' = 'Roots/americana'; 'stand-up' = 'Stand-up'
  'theatercollege' = 'Theatercollege'; 'jeugd-toneel' = 'Jeugdtheater'
}

function Test-SpotTrue($Value) {
  if ($null -eq $Value) { return $false }
  return ($Value -eq $true -or "$Value" -eq '1' -or "$Value" -eq 'True')
}

function Get-SpotCategory([string]$Genres, [string]$Subgenres, [string]$Text) {
  # Geeft @(categorie, subcategorie) op basis van de SPOT-genres.
  $g = @($Genres -split ',' | Where-Object { $_ })
  $s = @($Subgenres -split ',' | Where-Object { $_ })
  $sub = $null
  foreach ($x in $s) { if ($script:SpotSubLabels.ContainsKey($x)) { $sub = $script:SpotSubLabels[$x]; break } }
  if ($Text -match '(?i)clubnacht|\bparty\b|dansfeest|\bdj\b') { if (-not $sub) { $sub = 'Clubnacht' }; return @('uitgaan', $sub) }
  if ($g -contains 'familie') { if (-not $sub) { $sub = 'Familievoorstelling' }; return @('familie', $sub) }
  if ($s -contains 'theatercollege') { return @('lezing', 'Theatercollege') }
  if ($g -contains 'cabaret') {
    if ($sub -ne 'Stand-up' -and $sub -ne 'Kleinkunst') { $sub = 'Cabaret' }
    return @('comedy', $sub)
  }
  if ($s -contains 'opera') { return @('theater', 'Opera') }
  if ($g -contains 'dans') { if (-not $sub) { $sub = 'Dans' }; return @('theater', $sub) }
  if ($g -contains 'theater') {
    if (-not $sub) { $sub = if ($g -contains 'entertainment') { 'Show' } else { 'Theater' } }
    return @('theater', $sub)
  }
  if ($g -contains 'klassiek' -or $g -contains 'wereldklasse') { if (-not $sub) { $sub = 'Klassiek' }; return @('muziek', $sub) }
  if ($g -contains 'muziek') { if (-not $sub) { $sub = 'Concert' }; return @('muziek', $sub) }
  if ($g -contains 'entertainment') { return @('theater', 'Show') }
  return @('overig', $sub)
}

function Get-SpotAddress([string]$LocationText) {
  # "SPOT/De Oosterpoort, Kleine zaal / Trompsingel 27, 9724 DA Groningen" -> "Trompsingel 27"
  if (-not $LocationText) { return $null }
  $m = [regex]::Match($LocationText, '([A-Z][A-Za-z.''\- ]*[a-z]\.?\s\d+[a-zA-Z]?(?:-\d+)?)\s*,\s*\d{4}\s?[A-Z]{2}\b')
  if ($m.Success) { return $m.Groups[1].Value.Trim() }
  $m = [regex]::Match($LocationText, '(?:/|,)\s*([A-Z][A-Za-z.''\- ]*[a-z]\.?\s\d+[a-zA-Z]?)\s*$')
  if ($m.Success) { return $m.Groups[1].Value.Trim() }
  return $null
}

function Get-SpotVenueFromText([string]$LocationText) {
  # "SPOT/De Oosterpoort, Kleine zaal / Trompsingel 27" -> "De Oosterpoort"
  if (-not $LocationText) { return $null }
  $v = ($LocationText -split '\s/\s|,')[0]
  $v = ($v -replace '^\s*SPOT\s*/\s*', '').Trim()
  if ($v -match '^\d|^\s*$') { return $null }
  return $v
}

function Get-SpotWsAvailability($Ws, [string]$CustomStart) {
  # Bootst de logica van spot.ticketworks in de site-JS na. Geeft @{ Availability; Note } of $null.
  if ($null -eq $Ws) { return $null }
  $status = [string](Get-Prop $Ws 'ticket_status')
  if (-not $status) { return $null }
  $now = ConvertTo-Number (Get-Prop $Ws 'now')
  $onsale = Test-SpotTrue (Get-Prop $Ws 'ticket_onsale')
  $saleStart = Test-SpotTrue (Get-Prop $Ws 'sale_start')
  $saleEnd = Test-SpotTrue (Get-Prop $Ws 'sale_end')
  $saleType = [string](Get-Prop $Ws 'sale_type')
  $taken = ConvertTo-Number (Get-Prop $Ws 'percentage_taken')
  if ($CustomStart -and $now -and ([double]$now -lt [double]$CustomStart)) {
    return @{ Availability = 'unknown'; Note = 'Kaartverkoop nog niet gestart' }
  }
  if ($saleType -eq 'presale' -or $saleType -eq 'restricted') {
    return @{ Availability = 'unknown'; Note = ('Vrije verkoop start ' + [string](Get-Prop $Ws 'sale_public_date')).Trim() }
  }
  switch ($status) {
    'O' {
      if ($onsale -and $saleStart) {
        if ($null -ne $taken -and $taken -ge 95) { return @{ Availability = 'limited'; Note = 'Laatste kaarten' } }
        return @{ Availability = 'available'; Note = $null }
      }
      if ($saleStart) { return @{ Availability = 'soldout'; Note = 'Uitverkocht (wachtlijst)' } }
      return @{ Availability = 'unknown'; Note = ('Verkoop start ' + [string](Get-Prop $Ws 'sale_start_datetime')).Trim() }
    }
    'C' { return @{ Availability = 'cancelled'; Note = 'Geannuleerd' } }
    'H' { return @{ Availability = 'soldout'; Note = 'Niet beschikbaar' } }
    'S' {
      if ($saleStart -and $saleEnd) { return @{ Availability = 'soldout'; Note = 'Verkoop gesloten' } }
      return @{ Availability = 'soldout'; Note = 'Uitverkocht' }
    }
  }
  return $null
}

function Get-SpotWsPrice($Ws) {
  # Prijsrange uit pricing[]: alleen beschikbare rangen (als die er zijn), standaardprijstype.
  $ranks = @(Get-Prop $Ws 'pricing')
  if ($ranks.Count -eq 0) { return $null }
  $avail = @($ranks | Where-Object { Test-SpotTrue (Get-Prop $_ 'available') })
  if ($avail.Count -gt 0) { $ranks = $avail }
  $prices = New-Object System.Collections.Generic.List[double]
  foreach ($r in $ranks) {
    $pr = Get-Prop $r 'prices'
    if ($null -eq $pr) { continue }
    $types = if ($pr -is [System.Collections.IDictionary]) { @($pr.Values) } else { @($pr.PSObject.Properties | ForEach-Object { $_.Value }) }
    $defaults = @($types | Where-Object { Test-SpotTrue (Get-Prop $_ 'default') })
    if ($defaults.Count -eq 0) { $defaults = $types }
    foreach ($t in $defaults) {
      $n = ConvertTo-Number (Get-Prop $t 'price')
      if ($null -ne $n) { $prices.Add($n) }
    }
  }
  if ($prices.Count -eq 0) { return $null }
  $min = ($prices | Measure-Object -Minimum).Minimum
  $max = ($prices | Measure-Object -Maximum).Maximum
  if ($max -le 0) { return 'Gratis' }
  return Format-Price $min $max
}

function Get-SourceEvents {
  param([datetime]$From, [datetime]$To)

  $html = Invoke-Fetch -Url $Source.Url
  $arts = [regex]::Matches($html, '<article class="(program__item[^"]*)"([^>]*)>(.*?)</article>', 'Singleline')
  if ($arts.Count -eq 0) { throw 'SPOT: geen <article class="program__item"> gevonden op de programmapagina (layout gewijzigd?)' }
  Write-SourceLog "SPOT: $($arts.Count) voorstellingen in de lijst"

  # 1. lijst lezen
  $items = [System.Collections.Generic.List[object]]::new()
  foreach ($a in $arts) {
    try {
      $tag = '<article ' + $a.Groups[2].Value + '>'
      $body = $a.Groups[3].Value
      $dt = [regex]::Match($body, '<time datetime="([^"]+)"').Groups[1].Value
      $start = ConvertFrom-IsoDate $dt
      if (-not $start) { $unix = Get-Attr $tag 'data-datetime'; if ($unix) { $start = ConvertFrom-UnixTime ([double]$unix) } }
      if (-not $start) { continue }
      if ($start -lt $From -or $start -ge $To) { continue }
      $h3 = [regex]::Match($body, '<h3>(.*?)</h3>', 'Singleline').Groups[1].Value
      $main = Get-CleanText ([regex]::Replace($h3, '<span>.*?</span>', '', 'Singleline'))
      $sub = Get-CleanText ([regex]::Match($h3, '<span>(.*?)</span>', 'Singleline').Groups[1].Value)
      if (-not $main) { continue }
      $title = $main
      if ($sub) { if ($sub -match '^[+(]') { $title = "$main $sub" } else { $title = "$main - $sub" } }
      if ($title -match '(?i)abonnement|cadeaubon|cadeaukaart|passe-partout') { continue }
      $items.Add([pscustomobject]@{
          Title     = $title
          Start     = $start
          Url       = Resolve-Url $Source.Url (Get-Attr ([regex]::Match($body, '<a\b[^>]*>').Value) 'href')
          Location  = [string](Get-Attr $tag 'data-location')
          Genres    = [string](Get-Attr $tag 'data-genres')
          Subgenres = [string](Get-Attr $tag 'data-subgenres')
          Tagline   = Get-CleanText ([regex]::Match($body, '<p>(.*?)</p>', 'Singleline').Groups[1].Value)
          Label     = Get-CleanText ([regex]::Match($body, '<span class="program__status[^"]*">(.*?)</span>', 'Singleline').Groups[1].Value)
          Image     = Get-Attr ([regex]::Match($body, '<img\b[^>]*>').Value) 'src'
          Festival  = ($a.Groups[1].Value -match 'is-festival')
        })
    }
    catch { Write-SourceLog "SPOT: lijstitem overgeslagen: $($_.Exception.Message)" }
  }
  Write-SourceLog "SPOT: $($items.Count) voorstellingen in het bereik"

  # 2. per voorstelling: detailpagina + live webservice
  $n = 0
  foreach ($it in ($items | Sort-Object Start)) {
    try {
      $n++
      $labelAvail = Get-AvailabilityFromText $it.Label     # Uitverkocht / Laatste kaarten / Geannuleerd (overige labels geven $null)
      $avail = $null; $note = $null; $price = $null; $ticketUrl = $null; $address = $null; $end = $null
      $image = $it.Image; $locText = $null; $ldAvail = $null

      if ($n -le $script:SpotMaxDetails -and $it.Url) {
        $detail = Invoke-Fetch -Url $it.Url
        $twId = [regex]::Match($detail, 'data-ticketworks-id="(\d+)"').Groups[1].Value
        $twIds = @([regex]::Matches($detail, 'data-ticketworks-id="(\d+)"') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)
        $twBase = [regex]::Match($detail, 'data-ticketworks-url="([^"]+)"').Groups[1].Value
        if (-not $twBase) { $twBase = 'https://tickets.spotgroningen.nl' }
        $customStart = [regex]::Match($detail, 'data-ticketworks-custom-start="(\d+)"').Groups[1].Value

        $ld = @(Get-JsonLdEvents $detail) | Select-Object -First 1
        if ($ld) {
          $ldAvail = Get-SchemaAvailability $ld
          $price = Get-SchemaPrice $ld
          $img = Get-SchemaImage $ld
          if ($img) { $image = $img }
          $addr = Get-Prop (Get-Prop $ld 'location') 'address'
          if ($addr -is [string]) { $locText = $addr }
        }
        $tt = [regex]::Match($detail, '<ul class="event__timetable[^"]*"[^>]*lang="nl"[^>]*>(.*?)</ul>', 'Singleline').Groups[1].Value
        $ttLoc = Get-CleanText ([regex]::Match($tt, '<li class="has-location">(.*?)</li>', 'Singleline').Groups[1].Value)
        if ($ttLoc) { $locText = $ttLoc }
        $em = [regex]::Match($tt, '(\d{1,2})[:.](\d{2})\s*uur:\s*einde')
        if ($em.Success) {
          $end = $it.Start.Date.AddHours([int]$em.Groups[1].Value).AddMinutes([int]$em.Groups[2].Value)
          if ($end -le $it.Start) { $end = $end.AddDays(1) }
        }

        if ($twId -and ($twIds.Count -eq 1 -or -not $it.Festival)) {
          $ticketUrl = "$twBase/mtTicket/performance?id=$twId"
          $ws = $null
          try { $ws = Invoke-FetchJson -Url "https://www.spotgroningen.nl/webservice/availability/?id=$twId" -Headers @{ 'X-Requested-With' = 'XMLHttpRequest' } }
          catch { Write-SourceLog "SPOT: webservice mislukt voor $($it.Title): $($_.Exception.Message)" }
          if ($ws) {
            $r = Get-SpotWsAvailability $ws $customStart
            if ($r) { $avail = $r.Availability; $note = $r.Note }
            $wp = Get-SpotWsPrice $ws
            if ($wp) { $price = $wp }
            $wl = [string](Get-Prop $ws 'location')
            if ($wl) { $locText = $wl }
          }
        }
        else {
          $cta = [regex]::Match($detail, '<a href="([^"]+)" class="event__cta"')
          if ($cta.Success) { $ticketUrl = Resolve-Url $it.Url $cta.Groups[1].Value }
          if (-not $labelAvail -and -not $ldAvail) { $note = 'Kaartverkoop via externe site' }
        }
      }

      # combineren: live webservice > lijstlabel > JSON-LD
      if ($avail -eq 'available' -and $labelAvail -eq 'limited') { $avail = 'limited'; $note = 'Laatste kaarten' }
      if (-not $avail) { $avail = $labelAvail; if ($avail -eq 'limited') { $note = 'Laatste kaarten' } }
      if (-not $avail) { $avail = $ldAvail }
      if (-not $avail) { $avail = 'unknown' }

      $venue = $null
      if ($script:SpotVenues.ContainsKey($it.Location)) {
        $venue = $script:SpotVenues[$it.Location][0]
        $address = $script:SpotVenues[$it.Location][1]
      }
      if (-not $venue) { $venue = Get-SpotVenueFromText $locText }
      if (-not $venue) { $venue = 'SPOT Groningen' }
      $parsedAddr = Get-SpotAddress $locText
      if ($parsedAddr) { $address = $parsedAddr }

      $cat = Get-SpotCategory $it.Genres $it.Subgenres ($it.Title + ' ' + $it.Tagline)
      $ev = @{
        Title = $it.Title; Start = $it.Start; Venue = $venue; Category = $cat[0]
        Availability = $avail; Url = $it.Url
      }
      if ($end) { $ev.End = $end }
      if ($address) { $ev.Address = $address }
      if ($cat[1]) { $ev.Subcategory = $cat[1] }
      if ($price) { $ev.Price = $price }
      if ($note) { $ev.AvailabilityNote = $note }
      if ($ticketUrl -and $ticketUrl -ne $it.Url) { $ev.TicketUrl = $ticketUrl }
      if ($image) { $ev.Image = $image }
      if ($it.Tagline) { $ev.Description = $it.Tagline }
      New-Event @ev
    }
    catch { Write-SourceLog "SPOT: fout bij '$($it.Title)': $($_.Exception.Message)" }
  }
}
