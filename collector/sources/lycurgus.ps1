# sources/lycurgus.ps1 - Lycurgus Groningen (volleybal, eredivisie heren): thuiswedstrijden in het Alfa-college Sportcentrum.
# Programma: tabel op www.lycurgus.nl/wedstrijden/ (td data-label Datum/Competitie/Thuis/Tijd/Uit/Locatie/Ticket).
# Kaartverkoop: CM.com Ticketing-shop 'Lycurgus-Groningen' via de publieke API van die shop:
#   - GET api.ticketing.cm.com/seatedapi/v1.0/public/shop/Lycurgus-Groningen?depth=6  -> events (status, inSale,
#     startAt, venueId, prijzen per tickettype)
#   - GET .../public/shop/venue/<venueId>/status?scope[eventId]=<id>  (header X-TF-SHOPGUID = shop-id)
#     -> per vak AVAILABLE / SOLD_OUT. Alle vakken uitverkocht -> soldout; minder dan een kwart vrij -> limited.
$Source = @{ Id = 'lycurgus'; Name = 'Lycurgus Groningen'; Url = 'https://www.lycurgus.nl/wedstrijden/'; Priority = 10 }

$script:LycShopSlug = 'Lycurgus-Groningen'
$script:LycApi = 'https://api.ticketing.cm.com/seatedapi/v1.0/public/shop'
$script:LycVenue = 'Alfa-college Sportcentrum'
$script:LycAddress = 'Kardingeweg 48, 9735 AH Groningen'

function Get-LycProgram([string]$Html) {
  foreach ($r in [regex]::Matches($Html, '<tr>(.*?)</tr>', 'Singleline')) {
    try {
      $cells = @{}
      foreach ($c in [regex]::Matches($r.Groups[1].Value, '<td[^>]*data-label="([^"]+)"[^>]*>(.*?)</td>', 'Singleline')) {
        $cells[$c.Groups[1].Value] = $c.Groups[2].Value
      }
      if (-not $cells.ContainsKey('Datum') -or -not $cells.ContainsKey('Thuis')) { continue }
      $dateText = Get-CleanText $cells['Datum']
      $timeText = Get-CleanText $cells['Tijd']
      $hasTime = $timeText -match '^\d{1,2}[:.]\d{2}$'
      $start = if ($hasTime) { ConvertFrom-DutchDate ($dateText + ' ' + $timeText) } else { ConvertFrom-DutchDate $dateText }
      if (-not $start) { Write-SourceLog "Datum niet leesbaar: '$dateText $timeText'"; continue }
      $ticket = $null
      if ($cells.ContainsKey('Ticket')) { $ticket = Get-Attr $cells['Ticket'] 'href' }
      [pscustomobject]@{
        Start       = $start
        HasTime     = $hasTime
        Competition = Get-CleanText $cells['Competitie']
        Home        = Get-CleanText $cells['Thuis']
        Away        = Get-CleanText $cells['Uit']
        Location    = Get-CleanText $cells['Locatie']
        TicketUrl   = $ticket
      }
    }
    catch { Write-SourceLog "Rij overgeslagen: $($_.Exception.Message)" }
  }
}

function Get-LycShop {
  # Publieke shopgegevens van CM.com. Geeft @{ ShopId; Events } of $null.
  try {
    $shop = Invoke-FetchJson -Url ('{0}/{1}?depth=6&language=NL' -f $script:LycApi, $script:LycShopSlug)
    $shopId = [string](Get-Prop $shop 'id')
    $events = [System.Collections.Generic.List[object]]::new()
    foreach ($page in @(Get-Prop $shop 'shopPages')) {
      foreach ($se in @(Get-Prop $page 'shopEvents')) {
        $ev = Get-Prop $se 'event'
        if ($null -ne $ev) { $events.Add($ev) }
      }
    }
    Write-SourceLog ("CM.com-shop: {0} evenementen" -f $events.Count)
    return @{ ShopId = $shopId; Events = $events.ToArray() }
  }
  catch {
    Write-SourceLog "CM.com-shop niet gelezen: $($_.Exception.Message)"
    return $null
  }
}

function Get-LycPrice($Ev) {
  $prices = New-Object System.Collections.Generic.List[double]
  foreach ($tt in @(Get-Prop $Ev 'ticketTypes')) {
    foreach ($p in @(Get-Prop $tt 'prices')) {
      $n = ConvertTo-Number (Get-Prop $p 'price')
      if ($null -ne $n -and $n -gt 0) { $prices.Add($n) }
    }
  }
  if ($prices.Count -eq 0) { return $null }
  $min = ($prices | Measure-Object -Minimum).Minimum
  $max = ($prices | Measure-Object -Maximum).Maximum
  return Format-Price $min $max
}

function Get-LycSectionStatus([string]$ShopId, $Ev) {
  # Status per vak. Geeft @{ Total; Available; SoldOut } of $null.
  try {
    $venueId = [string](Get-Prop $Ev 'venueId')
    $eventId = [string](Get-Prop $Ev 'id')
    if (-not $venueId -or -not $eventId -or -not $ShopId) { return $null }
    $url = '{0}/venue/{1}/status?scope%5BeventId%5D={2}&language=NL' -f $script:LycApi, $venueId, $eventId
    $list = @(Invoke-FetchJson -Url $url -Headers @{ 'X-TF-SHOPGUID' = $ShopId })
    $total = 0; $availN = 0; $soldN = 0
    foreach ($s in $list) {
      if ($null -eq $s) { continue }
      $st = [string](Get-Prop $s 'status')
      if (-not $st) { continue }
      $total++
      if ($st -match 'SOLD|FULL') { $soldN++ }
      elseif ($st -match 'AVAILABLE|LIMITED|OPEN') { $availN++ }
    }
    Write-SourceLog ("Vakken {0}: {1} beschikbaar, {2} uitverkocht, {3} totaal" -f $eventId, $availN, $soldN, $total)
    return [pscustomobject]@{ Total = $total; Available = $availN; SoldOut = $soldN }
  }
  catch {
    Write-SourceLog "Vakstatus niet gelezen: $($_.Exception.Message)"
    return $null
  }
}

function Get-SourceEvents {
  param([datetime]$From, [datetime]$To)

  $html = Invoke-Fetch -Url $Source.Url
  $program = @(Get-LycProgram $html)
  if ($program.Count -eq 0) { throw 'Programma van Lycurgus niet gevonden of niet leesbaar (geen tabelrijen)' }
  $homeGames = @($program | Where-Object { $_.Home -match 'Lycurgus' })
  Write-SourceLog ("Programma: {0} wedstrijden, {1} thuis" -f $program.Count, $homeGames.Count)

  $inWindow = @($homeGames | Where-Object { Test-InRange -Start $_.Start -End $_.Start.AddHours(2) -From $From -To $To })
  if ($inWindow.Count -eq 0) {
    Write-SourceLog 'Geen thuiswedstrijden in dit venster'
    return
  }

  $shop = Get-LycShop
  foreach ($g in $inWindow) {
    try {
      $ev = $null
      if ($shop) {
        foreach ($e in $shop.Events) {
          $st = ConvertFrom-IsoDate ([string](Get-Prop $e 'startAt'))
          $nm = [string](Get-Prop $e 'name')
          if ($st -and $st.Date -eq $g.Start.Date -and ($nm -match 'Lycurgus' -or -not $nm)) { $ev = $e; break }
        }
      }
      $avail = 'unknown'; $note = $null; $price = $null
      $ticketUrl = $g.TicketUrl
      if (-not $ticketUrl) { $ticketUrl = 'https://shop.ticketing.cm.com/' + $script:LycShopSlug + '/' }
      if ($ev) {
        $ticketUrl = 'https://shop.ticketing.cm.com/{0}/events/{1}' -f $script:LycShopSlug, [string](Get-Prop $ev 'id')
        $price = Get-LycPrice $ev
        $status = [string](Get-Prop $ev 'status')
        $inSale = (Get-Prop $ev 'inSale') -eq $true
        if ($status -match 'CANCEL') { $avail = 'cancelled'; $note = 'Geannuleerd' }
        elseif ($status -match 'SOLD') { $avail = 'soldout'; $note = 'Uitverkocht' }
        elseif (-not $inSale) { $avail = 'unknown'; $note = 'Online verkoop gesloten; mogelijk kaarten aan de kassa' }
        else {
          $sec = Get-LycSectionStatus $shop.ShopId $ev
          if ($sec -and $sec.Total -gt 0) {
            if ($sec.Available -eq 0) { $avail = 'soldout'; $note = 'Alle vakken uitverkocht' }
            elseif ($sec.Available -lt [math]::Ceiling($sec.Total / 4)) { $avail = 'limited'; $note = ('Nog {0} van {1} vakken beschikbaar' -f $sec.Available, $sec.Total) }
            else { $avail = 'available'; $note = ('{0} van {1} vakken beschikbaar' -f $sec.Available, $sec.Total) }
          }
          else { $avail = 'available'; $note = 'In de verkoop bij CM.com' }
        }
      }
      elseif ($g.TicketUrl) { $avail = 'unknown'; $note = 'Wedstrijd niet gevonden in de ticketshop' }
      else { $avail = 'unknown'; $note = 'Nog geen kaartverkoop' }

      $venue = if ($g.Location) { $g.Location } else { $script:LycVenue }
      $address = if ($venue -match '(?i)alfa') { $script:LycAddress } else { $null }
      $sub = if ($g.Competition -match '(?i)eredivisie') { 'Eredivisie volleybal' } elseif ($g.Competition -match '(?i)beker') { 'Beker volleybal' } elseif ($g.Competition) { $g.Competition + ' (volleybal)' } else { 'Volleybal' }
      $title = 'Lycurgus - ' + $g.Away
      $desc = ('{0}: Lycurgus Groningen speelt thuis tegen {1} in het {2}.' -f $(if ($g.Competition) { $g.Competition } else { 'Volleybal' }), $g.Away, $venue)
      $img = $null
      if ($ev) {
        foreach ($res in @(Get-Prop $ev 'resources')) {
          if ([string](Get-Prop $res 'type') -eq 'AWAY_LOGO') { $img = [string](Get-PropPath $res 'resource.link') }
        }
      }
      New-Event -Title $title -Start $g.Start -End $g.Start.AddHours(2) -Venue $venue -Address $address `
        -Category 'sport' -Subcategory $sub -Price $price -Availability $avail -AvailabilityNote $note `
        -Url $Source.Url -TicketUrl $ticketUrl -Image $img -Description $desc
    }
    catch { Write-SourceLog "Wedstrijd overgeslagen ($($g.Home) - $($g.Away)): $($_.Exception.Message)" }
  }
}
