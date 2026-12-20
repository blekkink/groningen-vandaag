# sources/fcgroningen.ps1 - FC Groningen: thuiswedstrijden in de Euroborg.
# Programma: HTML-lijst op fcgroningen.nl/fc-groningen-1/wedstrijden/ (alle wedstrijden; datum zonder jaar,
#   aftrap of 'N.T.B.'). Thuis = thuisploeg 'FC Groningen'. Wedstrijden zonder aftrap worden overgeslagen.
# Beschikbaarheid: de Tymes4-ticketshop (tickets.fcgroningen.nl) via zijn eigen API met een ANONIEM token,
#   dus precies wat een willekeurige bezoeker zonder account ziet:
#   - GET  /v2/Account/ensure-valid-token  -> anoniem JWT (kanaal 'Ticketshop Regulier')
#   - GET  /v2/Event                       -> per wedstrijd HasTicketsAvailable, CurrentlyOnSaleForUser,
#                                             HasSoldOut, kaartenmarkt, knoptekst ('UITVERKOCHT'), deeplink
#   - POST /v2/Venue/venue                 -> vrije plaatsen per vak + basisprijs (alleen voor wedstrijden in het venster)
#   Aanvulling: /kaartverkoopinformatie/ (tabel: vrije verkoop vanaf <datum>, of alleen voor (S)CC-houders).
#   Te koop voor anoniem + plaatsen vrij -> available (limited onder 250 plaatsen); alleen leden/clubcard -> soldout
#   (of unknown als de vrije verkoop nog voor de aftrap begint); uitverkocht -> soldout.
$Source = @{ Id = 'fcgroningen'; Name = 'FC Groningen'; Url = 'https://www.fcgroningen.nl/fc-groningen-1/wedstrijden/'; Priority = 10 }

$script:FcgApi = 'https://fcgroningen.api.tymes4-infra.com'
$script:FcgShop = 'https://tickets.fcgroningen.nl'
$script:FcgVenue = 'Euroborg'
$script:FcgAddress = 'Boumaboulevard 41, Groningen'
$script:FcgNL = [Globalization.CultureInfo]::GetCultureInfo('nl-NL')

function Get-FcgClassText([string]$Html, [string]$Class) {
  # Tekst van het eerste <div class="$Class ..."> ... </div> (zonder geneste divs).
  $m = [regex]::Match($Html, 'class="' + [regex]::Escape($Class) + '(?:\s[^"]*)?"[^>]*>(.*?)</div>', 'Singleline')
  if ($m.Success) { return (Get-CleanText $m.Groups[1].Value) }
  return ''
}

function Get-FcgCompetition([string]$Text) {
  if ($Text -match 'Eredivisie') { return 'Eredivisie' }
  if ($Text -match 'beker|KNVB') { return 'KNVB Beker' }
  if ($Text -match 'Keuken Kampioen|Eerste Divisie') { return 'Eerste Divisie' }
  if ($Text -match 'oefen|friendly') { return 'Oefenwedstrijd' }
  if ($Text) { return ($Text -replace '\s*\d{4}\s*[-/]\s*\d{4}\s*$', '').Trim() }
  return 'Voetbal'
}

function Format-FcgWhen([datetime]$Date) {
  return $Date.ToString('ddd d MMM HH:mm', $script:FcgNL)
}

function Get-FcgSchedule([string]$Html) {
  # Wedstrijdkaarten van de programmapagina.
  $parts = [regex]::Split($Html, 'class="matches__overview__item"')
  for ($i = 1; $i -lt $parts.Count; $i++) {
    $p = $parts[$i]
    try {
      $homeTeam = Get-FcgClassText $p 'matches__overview__match-left'
      $awayTeam = Get-FcgClassText $p 'matches__overview__match-right'
      $timeText = Get-FcgClassText $p 'matches__overview__match-time'
      $dateText = Get-FcgClassText $p 'matches__overview__match-date'
      if (-not $homeTeam -or -not $awayTeam -or -not $dateText) { continue }
      $hasTime = $timeText -match '^\d{1,2}[:.]\d{2}$'
      $dt = if ($hasTime) { ConvertFrom-DutchDate ($dateText + ' ' + $timeText) } else { ConvertFrom-DutchDate $dateText }
      if (-not $dt) { Write-SourceLog "Datum niet leesbaar: '$dateText $timeText' ($homeTeam - $awayTeam)"; continue }
      $um = [regex]::Match($p, 'href="(https?://www\.fcgroningen\.nl/wedstrijd/[^"]+)"')
      $lm = [regex]::Match($p, 'matches__overview__match-logo left">\s*<img[^>]*?\ssrc="([^"]+)"', 'Singleline')
      $rm = [regex]::Match($p, 'matches__overview__match-logo right">\s*<img[^>]*?\ssrc="([^"]+)"', 'Singleline')
      [pscustomobject]@{
        Home        = $homeTeam
        Away        = $awayTeam
        Competition = Get-FcgClassText $p 'matches__overview__category'
        Location    = Get-FcgClassText $p 'matches__overview__location'
        Start       = $dt
        HasTime     = $hasTime
        Url         = $(if ($um.Success) { $um.Groups[1].Value } else { $null })
        HomeLogo    = $(if ($lm.Success) { $lm.Groups[1].Value } else { $null })
        AwayLogo    = $(if ($rm.Success) { $rm.Groups[1].Value } else { $null })
      }
    }
    catch { Write-SourceLog "Wedstrijdkaart overgeslagen: $($_.Exception.Message)" }
  }
}

function Get-FcgShopStart($Ev) {
  # Aftrap uit een Tymes4-event (EventStartDateTimeOffset is soms 0001-01-01; EventStartDateTime is UTC).
  $o = [string](Get-Prop $Ev 'EventStartDateTimeOffset')
  if ($o -and $o -notmatch '^0001') { $d = ConvertFrom-IsoDate $o; if ($d) { return $d } }
  $u = [string](Get-Prop $Ev 'EventStartDateTime')
  if ($u) {
    if ($u -notmatch '(Z|[+-]\d{2}:?\d{2})$') { $u = $u + 'Z' }
    return ConvertFrom-IsoDate $u
  }
  return $null
}

function Get-FcgShop {
  # Anoniem token + alle evenementen in de ticketshop. Geeft @{ Events; Headers } of $null.
  try {
    $hdr = @{ 'Origin' = $script:FcgShop; 'Referer' = $script:FcgShop + '/' }
    $tok = Invoke-FetchJson -Url ($script:FcgApi + '/v2/Account/ensure-valid-token') -Headers $hdr
    $jwt = [string](Get-Prop $tok 'Token')
    if (-not $jwt) { throw 'geen anoniem token ontvangen' }
    $hdr['Authorization'] = 'Bearer ' + $jwt
    $data = Invoke-FetchJson -Url ($script:FcgApi + '/v2/Event') -Headers $hdr
    $cands = [System.Collections.Generic.List[object]]::new()
    $hi = Get-Prop $data 'HeaderItem'
    if ($null -ne $hi) { $cands.Add($hi) }
    foreach ($tab in @(Get-Prop $data 'TabItems')) {
      foreach ($it in @(Get-Prop $tab 'Items')) { if ($null -ne $it) { $cands.Add($it) } }
    }
    $byId = @{}
    foreach ($c in $cands) {
      $id = [string](Get-Prop $c 'EventId')
      if (-not $id) { continue }
      $cat = [string](Get-Prop $c 'CategoryTranslationCode')
      $homeName = [string](Get-Prop $c 'NameHomeTeam')
      $isHome = ($cat -match 'MATCHHOME') -or (($homeName -match 'Groningen') -and ($cat -notmatch 'TRANSPORT|PARK|AWAY|MEMBER'))
      if (-not $isHome) { continue }
      if (-not $byId.ContainsKey($id) -or $cat -match 'MATCHHOME') { $byId[$id] = $c }
    }
    Write-SourceLog ("Ticketshop: {0} thuiswedstrijd(en) zichtbaar" -f $byId.Count)
    return @{ Events = @($byId.Values); Headers = $hdr }
  }
  catch {
    Write-SourceLog "Ticketshop niet bereikbaar: $($_.Exception.Message)"
    return $null
  }
}

function Get-FcgSeats($EventId, [hashtable]$Headers) {
  # Vrije plaatsen en prijzen voor een wedstrijd. Geeft $null als het niet lukt.
  try {
    $body = '{"PassePartoutId":null,"EventIds":[' + $EventId + ']}'
    $v = Invoke-FetchJson -Url ($script:FcgApi + '/v2/Venue/venue') -Method POST -Body $body -Headers $Headers
    $priceById = @{}
    foreach ($f in @(Get-PropPath $v 'Filters.EventPlacementFilters')) {
      $bp = ConvertTo-Number (Get-Prop $f 'BasePrice')
      if ($null -ne $bp -and $bp -gt 0) { $priceById[[string](Get-Prop $f 'EventPlacementId')] = $bp }
    }
    $seats = 0; $sections = 0; $all = 0
    $prices = New-Object System.Collections.Generic.List[double]
    foreach ($s in @(Get-Prop $v 'Sections')) {
      if ($null -eq $s) { continue }
      $all++
      if ((Get-Prop $s 'HasTicketsAvailable') -ne $true) { continue }
      $n = Get-Prop $s 'AvailableSeats'
      if ($null -ne $n) { $seats += [int]$n }
      $sections++
      $plId = [string](Get-Prop $s 'EventPlacementId')
      if ($priceById.ContainsKey($plId)) { $prices.Add($priceById[$plId]) }
      else {
        $pr = ConvertTo-Number (Get-Prop $s 'Price')
        if ($null -ne $pr -and $pr -gt 0) { $prices.Add($pr) }
      }
    }
    if ($all -eq 0) { return $null }
    $price = $null
    if ($prices.Count) {
      $min = ($prices | Measure-Object -Minimum).Minimum
      $max = ($prices | Measure-Object -Maximum).Maximum
      $price = Format-Price $min $max
    }
    Write-SourceLog ("Event {0}: {1} vrije plaatsen in {2} vakken" -f $EventId, $seats, $sections)
    return [pscustomobject]@{ Seats = $seats; Sections = $sections; Price = $price }
  }
  catch {
    Write-SourceLog "Plaatsen voor event $EventId niet gelezen: $($_.Exception.Message)"
    return $null
  }
}

function Get-FcgSaleInfo {
  # Tabel 'Thuiswedstrijden' van /kaartverkoopinformatie/, per datum (yyyy-MM-dd).
  $map = @{}
  try {
    $html = Invoke-Fetch -Url 'https://www.fcgroningen.nl/kaartverkoopinformatie/'
    $t = [regex]::Match($html, '<table.*?</table>', 'Singleline')
    if (-not $t.Success) { Write-SourceLog 'Kaartverkoopinformatie: geen tabel'; return $map }
    foreach ($r in [regex]::Matches($t.Value, '<tr.*?</tr>', 'Singleline')) {
      $cells = @([regex]::Matches($r.Value, '<t[dh][^>]*>(.*?)</t[dh]>', 'Singleline') | ForEach-Object { Get-CleanText $_.Groups[1].Value })
      if ($cells.Count -lt 7 -or $cells[0] -notmatch '\d{1,2}-\d{1,2}-\d{4}') { continue }
      $d = ConvertFrom-DutchDate $cells[0]
      if (-not $d) { continue }
      $map[$d.ToString('yyyy-MM-dd')] = [pscustomobject]@{
        Opponent     = $cells[1]
        Presale      = $cells[2]
        Regular      = $cells[5]
        RegularStart = (ConvertFrom-DutchDate $cells[6])
      }
    }
    Write-SourceLog ("Kaartverkoopinformatie: {0} thuiswedstrijden" -f $map.Count)
  }
  catch { Write-SourceLog "Kaartverkoopinformatie niet gelezen: $($_.Exception.Message)" }
  return $map
}

function Get-FcgVerdictFromInfo($Info, [datetime]$Kickoff, [string]$Fallback) {
  # Beschikbaarheid uit de kaartverkooptabel als de shop (nog) niets voor anonieme kopers heeft.
  $now = Get-NowNL
  if ($Info) {
    $reg = [string]$Info.Regular
    if ($reg -match 'Vrije verkoop' -and $Info.RegularStart) {
      if ($Info.RegularStart -gt $now -and $Info.RegularStart -lt $Kickoff) {
        return @{ A = 'unknown'; Note = ('Vrije verkoop vanaf ' + (Format-FcgWhen $Info.RegularStart)) }
      }
      return @{ A = 'unknown'; Note = 'Vrije verkoop volgens FC Groningen; check de ticketshop' }
    }
    if ($reg -match 'CC-houder|seizoen|clubcard|lid' -or $reg -match '^\s*-\s*$') {
      return @{ A = 'soldout'; Note = 'Geen vrije verkoop: alleen voor (seizoen)clubcardhouders' }
    }
    if ($reg -match 'NTB|N\.T\.B') { return @{ A = 'unknown'; Note = 'Kaartverkoop nog niet bekend' } }
  }
  if ($Fallback -eq 'members') {
    if ($Kickoff -lt $now.AddDays(2)) { return @{ A = 'soldout'; Note = 'Alleen te koop voor (seizoen)clubcardhouders' } }
    return @{ A = 'unknown'; Note = 'Nu alleen voor (seizoen)clubcardhouders; vrije verkoop onbekend' }
  }
  return @{ A = 'unknown'; Note = 'Kaartverkoop nog niet gestart of niet gevonden in de ticketshop' }
}

function Get-FcgVerdict($Ev, $Seats, $Info, [datetime]$Kickoff) {
  if ($null -eq $Ev) { return (Get-FcgVerdictFromInfo $Info $Kickoff '') }
  $btn = [string](Get-PropPath $Ev 'ButtonData.TranslationCode')
  $avail = (Get-Prop $Ev 'HasTicketsAvailable') -eq $true
  $forUser = (Get-Prop $Ev 'CurrentlyOnSaleForUser') -eq $true
  $sold = ((Get-Prop $Ev 'HasSoldOut') -eq $true) -or ($btn -match 'UITVERKOCHT|SOLD.?OUT')
  $market = (Get-Prop $Ev 'HasMarketplaceTicketsAvailable') -eq $true
  $future = (Get-Prop $Ev 'HasPossibleTicketsInFuture') -eq $true
  $marketNote = 'Reguliere verkoop uitverkocht; nog kaarten via de kaartenmarkt (doorverkoop)'
  if ($avail -and $forUser -and -not $sold) {
    if ($Seats) {
      if ($Seats.Seats -le 0) {
        if ($market) { return @{ A = 'limited'; Note = $marketNote } }
        return @{ A = 'soldout'; Note = 'Geen losse plaatsen meer' }
      }
      if ($Seats.Seats -lt 250) { return @{ A = 'limited'; Note = ('Nog ongeveer {0} plaatsen' -f $Seats.Seats) } }
      return @{ A = 'available'; Note = ('Vrije verkoop, nog {0} plaatsen' -f $Seats.Seats) }
    }
    return @{ A = 'available'; Note = 'Vrije verkoop' }
  }
  if ($market) { return @{ A = 'limited'; Note = $marketNote } }
  if ($sold) { return @{ A = 'soldout'; Note = 'Uitverkocht' } }
  if ($avail) { return (Get-FcgVerdictFromInfo $Info $Kickoff 'members') }
  if ($future) {
    $v = Get-FcgVerdictFromInfo $Info $Kickoff ''
    if ($v.A -eq 'unknown') { return $v }
    return @{ A = 'unknown'; Note = 'Kaartverkoop nog niet gestart' }
  }
  if ($btn) { return @{ A = 'soldout'; Note = ('Niet te koop (' + $btn + ')') } }
  return @{ A = 'soldout'; Note = 'Geen kaarten te koop' }
}

function Get-SourceEvents {
  param([datetime]$From, [datetime]$To)

  $html = Invoke-Fetch -Url $Source.Url
  $schedule = @(Get-FcgSchedule $html)
  if ($schedule.Count -eq 0) { throw 'Programma van FC Groningen niet gevonden of niet leesbaar (geen wedstrijdkaarten)' }
  $homeGames = @($schedule | Where-Object { $_.Home -match '^\s*FC Groningen\s*$' })
  Write-SourceLog ("Programma: {0} wedstrijden, {1} thuis" -f $schedule.Count, $homeGames.Count)

  $inWindow = [System.Collections.Generic.List[object]]::new()
  foreach ($g in $homeGames) {
    if (-not $g.HasTime) {
      if ($g.Start -ge $From.Date -and $g.Start -lt $To) { Write-SourceLog "Aftrap nog niet bekend, overgeslagen: $($g.Home) - $($g.Away) ($($g.Start.ToString('yyyy-MM-dd')))" }
      continue
    }
    if (Test-InRange -Start $g.Start -End $g.Start.AddHours(2) -From $From -To $To) { $inWindow.Add($g) }
  }

  $shop = Get-FcgShop
  $shopEvents = @()
  if ($shop) { $shopEvents = @($shop.Events) }

  # Tymes4-thuiswedstrijden die niet in het programma staan (bijv. bekerduel) ook meenemen.
  foreach ($ev in $shopEvents) {
    $st = Get-FcgShopStart $ev
    if (-not $st) { continue }
    $match = @($homeGames | Where-Object { $_.Start.Date -eq $st.Date })
    if ($match.Count -eq 0 -and (Test-InRange -Start $st -End $st.AddHours(2) -From $From -To $To)) {
      $name = [string](Get-Prop $ev 'Name')
      $away = [string](Get-Prop $ev 'NameAwayTeam')
      if (-not $away) { $away = ($name -replace '^.*?\s-\s', '') }
      $inWindow.Add([pscustomobject]@{
          Home = 'FC Groningen'; Away = $away; Competition = [string](Get-Prop $ev 'EventTypeName'); Location = $script:FcgVenue
          Start = $st; HasTime = $true; Url = $null; HomeLogo = $null; AwayLogo = [string](Get-Prop $ev 'AwayImageUrl')
        })
    }
  }

  if ($inWindow.Count -eq 0) {
    Write-SourceLog 'Geen thuiswedstrijden in dit venster (normaal in een uitweek of winterstop)'
    return
  }

  $info = Get-FcgSaleInfo

  foreach ($g in $inWindow) {
    try {
      $ev = $null
      foreach ($e in $shopEvents) {
        $st = Get-FcgShopStart $e
        if ($st -and $st.Date -eq $g.Start.Date) { $ev = $e; break }
      }
      $seats = $null
      if ($ev -and $shop -and (Get-Prop $ev 'HasTicketsAvailable') -eq $true -and (Get-Prop $ev 'CurrentlyOnSaleForUser') -eq $true) {
        $seats = Get-FcgSeats ([string](Get-Prop $ev 'EventId')) $shop.Headers
      }
      $key = $g.Start.ToString('yyyy-MM-dd')
      $inf = if ($info.ContainsKey($key)) { $info[$key] } else { $null }
      $verdict = Get-FcgVerdict $ev $seats $inf $g.Start

      $ticketUrl = $script:FcgShop + '/'
      if ($ev) {
        $dl = [string](Get-Prop $ev 'DeepLinkRoute')
        if ($dl) { $ticketUrl = Resolve-Url ($script:FcgShop + '/') $dl }
      }
      $comp = Get-FcgCompetition $g.Competition
      $title = 'FC Groningen - ' + $g.Away
      $img = $g.AwayLogo
      if (-not $img -and $ev) { $img = [string](Get-Prop $ev 'AwayImageUrl') }
      $desc = ('{0}: FC Groningen ontvangt {1} in de Euroborg. Aftrap {2}.' -f $(if ($g.Competition) { $g.Competition } else { $comp }), $g.Away, $g.Start.ToString('HH:mm'))
      $price = if ($seats -and $seats.Price) { $seats.Price } else { $null }
      $url = if ($g.Url) { $g.Url } else { $Source.Url }

      New-Event -Title $title -Start $g.Start -End $g.Start.AddHours(2) -Venue $script:FcgVenue -Address $script:FcgAddress `
        -Category 'sport' -Subcategory $comp -Price $price -Availability $verdict.A -AvailabilityNote $verdict.Note `
        -Url $url -TicketUrl $ticketUrl -Image $img -Description $desc
    }
    catch { Write-SourceLog "Wedstrijd overgeslagen ($($g.Home) - $($g.Away)): $($_.Exception.Message)" }
  }
}
