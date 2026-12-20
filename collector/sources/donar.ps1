# sources/donar.ps1 - Donar (basketbal): thuiswedstrijden in MartiniPlaza.
# Programma: www.donar.nl/wedstrijden (server-gerenderde HTML; per kaart competitie, datum met jaar, tijd,
#   '@ zaal', 'Thuis VS Uit' en een Tickets-knop naar Ovatic/Ticketunie: secure.ticketunie.com/widgets/306/6/OrderActvity/<id>).
# Beschikbaarheid (alleen als er een thuiswedstrijd in het venster valt):
#   - Ovatic-ticketshoplijst  /Widgets/306/6/TicketShop/  : tegel per activiteit, met 'soldout'-overlay als uitverkocht.
#   - Ovatic 'beste plaats'-pagina /Activity/OrderBAS/<id>/ : prijssoorten met prijs (data-unitprice in centen);
#     bevat de pagina 'uitverkocht'/'niet beschikbaar' -> soldout; zichtbare prijsregels -> available.
#   Beide werken zonder sessie met een zelfgemaakte syncID (GUID), zoals de widget zelf doet.
$Source = @{ Id = 'donar'; Name = 'Donar'; Url = 'https://www.donar.nl/wedstrijden'; Priority = 10 }

$script:DonarOvatic = 'https://secure.ticketunie.com/Widgets/306/6'
$script:DonarAddress = 'Leonard Springerlaan 2, Groningen'

function Get-DonarCards([string]$Html) {
  # Wedstrijdkaarten van www.donar.nl/wedstrijden.
  $parts = [regex]::Split($Html, 'class="absolute top-0 left-0[^"]*">')
  for ($i = 1; $i -lt $parts.Count; $i++) {
    $p = $parts[$i]
    try {
      $comp = Get-CleanText ([regex]::Match($p, '^([^<]*)</div>').Groups[1].Value)
      $dm = [regex]::Match($p, '<span class="hidden lg:block">([^<]+)</span>')
      if (-not $dm.Success) { continue }
      $tm = [regex]::Match($p, '>\s*(\d{1,2}:\d{2})\s*<')
      $teams = [regex]::Match($p, '<span class="truncate">([^<]+)</span><span class="px-2[^"]*">\s*VS\s*</span><span class="truncate">([^<]+)</span>')
      if (-not $teams.Success) { continue }
      $vm = [regex]::Match($p, '<span>@</span><span[^>]*>([^<]*)</span>')
      $tk = [regex]::Match($p, 'href="(https://secure\.ticketunie\.com/[^"]+)"')
      $logo = [regex]::Match($p, '(https://donar\.cdn\.prismic\.io/donar/[^"?&\s]+)')
      $dateText = Get-CleanText $dm.Groups[1].Value
      $start = if ($tm.Success) { ConvertFrom-DutchDate ($dateText + ' ' + $tm.Groups[1].Value) } else { ConvertFrom-DutchDate $dateText }
      if (-not $start) { Write-SourceLog "Datum niet leesbaar: '$dateText'"; continue }
      $plain = ConvertTo-PlainText $p
      [pscustomobject]@{
        Competition = $comp
        Start       = $start
        HasTime     = $tm.Success
        Home        = Get-CleanText $teams.Groups[1].Value
        Away        = Get-CleanText $teams.Groups[2].Value
        Venue       = $(if ($vm.Success) { Get-CleanText $vm.Groups[1].Value } else { '' })
        TicketUrl   = $(if ($tk.Success) { [System.Net.WebUtility]::HtmlDecode($tk.Groups[1].Value) } else { $null })
        Logo        = $(if ($logo.Success) { $logo.Groups[1].Value } else { $null })
        Text        = $plain
      }
    }
    catch { Write-SourceLog "Kaart overgeslagen: $($_.Exception.Message)" }
  }
}

function Get-DonarShopTiles {
  # Ovatic-ticketshoplijst: activiteit-id -> @{ Title; SoldOut; CanOrder }.
  $map = @{}
  try {
    $url = $script:DonarOvatic + '/TicketShop/?lang=nl&syncID=' + [guid]::NewGuid().ToString()
    $html = Invoke-Fetch -Url $url
    $tiles = [regex]::Split($html, '<div class="col-sm-6 col-md-4 col-lg-4">')
    for ($i = 1; $i -lt $tiles.Count; $i++) {
      $t = $tiles[$i]
      $im = [regex]::Match($t, 'href="(\d+)/"')
      if (-not $im.Success) { continue }
      $title = Get-CleanText ([regex]::Match($t, '<h4>(.*?)</h4>', 'Singleline').Groups[1].Value)
      $map[$im.Groups[1].Value] = [pscustomobject]@{
        Title    = $title
        SoldOut  = [bool]($t -match '(?i)soldout|uitverkocht|sold out')
        CanOrder = [bool]($t -match 'button_order')
      }
    }
    Write-SourceLog ("Ovatic-ticketshop: {0} activiteiten" -f $map.Count)
  }
  catch { Write-SourceLog "Ovatic-ticketshoplijst niet gelezen: $($_.Exception.Message)" }
  return $map
}

function Get-DonarOrderPage([string]$ActivityId) {
  # 'Beste plaats'-bestelpagina: prijzen en signalen. Geeft $null als het niet lukt.
  try {
    $url = '{0}/Activity/OrderBAS/{1}/?lang=nl&OrderMode=single&orig=bas&syncID={2}' -f $script:DonarOvatic, $ActivityId, [guid]::NewGuid().ToString()
    $html = Invoke-Fetch -Url $url -AllowHttpError
    if ($script:LastStatus -ge 400 -or $html -match 'aspxerrorpath') { Write-SourceLog "Bestelpagina $ActivityId gaf een fout"; return $null }
    $prices = New-Object System.Collections.Generic.List[double]
    $rows = 0
    foreach ($r in [regex]::Matches($html, '<tr\b[^>]*class="rankpricerow[^"]*"[^>]*>.*?</tr>', 'Singleline')) {
      $tag = [regex]::Match($r.Value, '^<tr\b[^>]*>').Value
      if ($tag -match 'display:\s*none') { continue }
      $rows++
      $up = [regex]::Match($r.Value, 'data-unitprice="(\d+)"')
      if ($up.Success -and [int]$up.Groups[1].Value -gt 0) { $prices.Add([int]$up.Groups[1].Value / 100.0) }
    }
    $msg = ConvertTo-PlainText ([regex]::Match($html, '<div id=messagePanel[^>]*>(.*?)</div>', 'Singleline').Groups[1].Value)
    $text = ConvertTo-PlainText $html
    $sold = ($text -match '(?i)uitverkocht|sold ?out|geen (kaarten|plaatsen|tickets) (meer )?beschikbaar|niet (meer )?beschikbaar|niet meer te koop|verkoop is gesloten')
    $price = $null
    if ($prices.Count) {
      $min = ($prices | Measure-Object -Minimum).Minimum
      $max = ($prices | Measure-Object -Maximum).Maximum
      $price = Format-Price $min $max
    }
    return [pscustomobject]@{ Rows = $rows; Price = $price; SoldOut = $sold; Message = $msg }
  }
  catch {
    Write-SourceLog "Bestelpagina $ActivityId niet gelezen: $($_.Exception.Message)"
    return $null
  }
}

function Get-DonarSubcategory([string]$Comp) {
  if ($Comp -match 'BNXT') { return 'BNXT League' }
  if ($Comp -match 'ENBL') { return 'ENBL' }
  if ($Comp -match 'cup|beker') { return 'Beker' }
  if ($Comp -match 'play.?off') { return 'Play-offs' }
  if ($Comp) { return $Comp }
  return 'Basketbal'
}

function Get-SourceEvents {
  param([datetime]$From, [datetime]$To)

  $html = Invoke-Fetch -Url $Source.Url
  $cards = @(Get-DonarCards $html)
  if ($cards.Count -eq 0) { throw 'Programma van Donar niet gevonden of niet leesbaar (geen wedstrijdkaarten)' }
  $homeGames = @($cards | Where-Object { $_.Home -match '^\s*Donar' })
  Write-SourceLog ("Programma: {0} kaarten, {1} thuis" -f $cards.Count, $homeGames.Count)

  $inWindow = @($homeGames | Where-Object { Test-InRange -Start $_.Start -End $_.Start.AddHours(2) -From $From -To $To })
  if ($inWindow.Count -eq 0) {
    Write-SourceLog 'Geen thuiswedstrijden in dit venster (normaal bij uitwedstrijden of winterstop)'
    return
  }

  $tiles = Get-DonarShopTiles
  foreach ($g in $inWindow) {
    try {
      $avail = 'unknown'; $note = $null; $price = $null
      $actId = $null
      if ($g.TicketUrl) {
        $am = [regex]::Match($g.TicketUrl, '/(\d+)/?(?:\?|$)')
        if ($am.Success) { $actId = $am.Groups[1].Value }
      }
      if ($g.Text -match '(?i)afgelast|geannuleerd|gaat niet door|uitgesteld|verplaatst naar') {
        $avail = 'cancelled'; $note = 'Afgelast of verplaatst'
      }
      elseif (-not $actId) {
        $avail = 'unknown'; $note = 'Nog geen kaartverkoop gevonden'
      }
      else {
        $tile = if ($tiles.ContainsKey($actId)) { $tiles[$actId] } else { $null }
        $order = Get-DonarOrderPage $actId
        if ($order -and $order.Price) { $price = $order.Price }
        if (($tile -and $tile.SoldOut) -or ($order -and $order.SoldOut)) { $avail = 'soldout'; $note = 'Uitverkocht' }
        elseif ($order -and $order.Rows -gt 0) { $avail = 'available'; $note = 'Kaarten online te koop' }
        elseif ($tile -and $tile.CanOrder) { $avail = 'available'; $note = 'Bestelknop actief in de ticketshop' }
        elseif ($order -and $order.Message) { $avail = 'unknown'; $note = Get-ShortText $order.Message 120 }
        else { $avail = 'unknown'; $note = 'Ticketshop gaf geen duidelijk signaal' }
      }
      if ($avail -ne 'cancelled' -and $g.Text -match '(?i)mogelijk nog verplaatst') { $note = (($note, 'Wordt mogelijk nog verplaatst') | Where-Object { $_ }) -join '; ' }

      $venue = $g.Venue
      $address = $null
      if (-not $venue -or $venue -match '(?i)martini') { $venue = 'MartiniPlaza'; $address = $script:DonarAddress }
      $sub = Get-DonarSubcategory $g.Competition
      $title = 'Donar - ' + $g.Away
      $desc = ('{0}: Donar Groningen speelt thuis tegen {1} in {2}.' -f $(if ($g.Competition) { $g.Competition } else { $sub }), $g.Away, $venue)
      if (-not $g.HasTime) { $desc = $desc + ' Aanvangstijd nog niet bekend.' }
      New-Event -Title $title -Start $g.Start -End $g.Start.AddHours(2) -Venue $venue -Address $address `
        -Category 'sport' -Subcategory $sub -Price $price -Availability $avail -AvailabilityNote $note `
        -Url $Source.Url -TicketUrl $g.TicketUrl -Image $g.Logo -Description $desc
    }
    catch { Write-SourceLog "Wedstrijd overgeslagen ($($g.Home) - $($g.Away)): $($_.Exception.Message)" }
  }
}
