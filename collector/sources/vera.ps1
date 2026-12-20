# sources/vera.ps1 - VERA (Oosterstraat 44).
# Programmalijst van vera-groningen.nl (kaartjes met datum, schema "deuren/aanvang/prijs" en de knop
# "Koop ticket" / "Sold out" / "Gratis"). Beschikbaarheid per evenement exact via de Stager-ticketshop
# van VERA: anonieme shopsessie (zoals de browser) + /shop/v1/events/<id>/tickets-overview
# (soldOut, ticketsLeft, webSaleEnded). Het label "Sold out" op de site is ook leidend.
# Let op: de JSON-LD-availability van de Stager-shop is NIET betrouwbaar (InStock bij uitverkocht);
# die lijst gebruiken we alleen voor beschrijving, eindtijd en afbeelding.
$Source = @{ Id = 'vera'; Name = 'VERA'; Url = 'https://www.vera-groningen.nl/programma/'; Priority = 10 }

$script:VeraBase = 'https://www.vera-groningen.nl'
$script:VeraShop = 'https://vera.stager.co'
$script:VeraShopId = 295
$script:VeraAddress = 'Oosterstraat 44'

function Get-VeraStagerToken {
  # Anonieme shopsessie (doet de ticketshop in de browser ook bij elk bezoek).
  try {
    $txt = Invoke-Fetch -Url ($script:VeraShop + '/shop/v1/session/new?shopId=' + $script:VeraShopId + '&locale=NL&hasOrderToken=false') -Method POST -Body '' -Headers @{ Accept = 'application/json' } -NoCache
    $jwt = Get-PropPath (ConvertFrom-JsonSafe $txt) 'accessToken.jwt'
    if ($jwt) { return [string]$jwt }
  }
  catch { Write-SourceLog "Stager-sessie mislukt: $($_.Exception.Message)" }
  return $null
}

function Get-VeraStagerStatus([string]$EventId, [string]$Token) {
  # Beschikbaarheid uit Stager tickets-overview. Geeft object met Availability, Note, Low (prijs) of $null.
  $o = Invoke-FetchJson -Url ($script:VeraShop + '/shop/v1/events/' + $EventId + '/tickets-overview') -Headers @{ Authorization = ('Bearer ' + $Token) }
  $groups = @(@(Get-Prop $o 'ticketGroups') | Where-Object { $null -ne $_ })
  if ($groups.Count -eq 0) { return $null }
  $prices = @($groups | ForEach-Object { [double](Get-Prop $_ 'priceInCents') / 100 } | Where-Object { $_ -gt 0 })
  $low = $null
  if ($prices.Count) { $low = ($prices | Measure-Object -Minimum).Minimum }
  $open = @($groups | Where-Object { -not [bool](Get-Prop $_ 'soldOut') })
  if ($open.Count -eq 0) { return [pscustomobject]@{ Availability = 'soldout'; Note = $null; Low = $low } }
  $web = @($open | Where-Object { -not [bool](Get-Prop $_ 'webSaleEnded') -and -not [bool](Get-Prop $_ 'onlyDoorSales') })
  if ($web.Count -eq 0) {
    $door = @($open | Where-Object { [bool](Get-Prop $_ 'hasDoorAvailable') -or [bool](Get-Prop $_ 'onlyDoorSales') })
    if ($door.Count) { return [pscustomobject]@{ Availability = 'available'; Note = 'Kaarten aan de deur'; Low = $low } }
    return [pscustomobject]@{ Availability = 'unknown'; Note = 'Online verkoop gesloten'; Low = $low }
  }
  $known = $true; $left = 0
  foreach ($g in $web) {
    $n = Get-Prop $g 'ticketsLeft'
    if ($null -eq $n) { $known = $false } else { $left += [int]$n }
  }
  if ($known -and $left -le 0) { return [pscustomobject]@{ Availability = 'soldout'; Note = 'Geen kaarten meer vrij'; Low = $low } }
  if ($known -and $left -le 25) { return [pscustomobject]@{ Availability = 'limited'; Note = ('Nog ' + $left + ' kaarten'); Low = $low } }
  return [pscustomobject]@{ Availability = 'available'; Note = $null; Low = $low }
}

function Get-VeraGenre([string]$Text) {
  if (-not $Text) { return $null }
  $t = $Text.ToLowerInvariant()
  $map = @(
    @('post-?punk', 'Postpunk'), @('punk', 'Punk'), @('metal|hardcore|grind', 'Metal'), @('stoner|doom|sludge', 'Stoner rock'),
    @('garage', 'Garagerock'), @('psych', 'Psychedelica'), @('shoegaze', 'Shoegaze'), @('singer-?songwriter', 'Singer-songwriter'),
    @('folk|americana|country', 'Folk'), @('jazz', 'Jazz'), @('hip ?hop|\brap\b', 'Hiphop'), @('techno', 'Techno'),
    @('house', 'House'), @('drum ?(and|&|n) ?bass|\bdnb\b|jungle', 'Drum & bass'), @('electro|elektron|synth', 'Elektronisch'),
    @('soul|funk', 'Soul/funk'), @('blues', 'Blues'), @('reggae|\bska\b|\bdub\b', 'Reggae/ska'), @('indie', 'Indie'),
    @('\bpop\b', 'Pop'), @('rock', 'Rock'), @('noise|experiment', 'Experimenteel')
  )
  foreach ($p in $map) { if ($t -match $p[0]) { return $p[1] } }
  return $null
}

function ConvertFrom-VeraSup([string]$Html, [switch]$KeepOrigin) {
  # <sup>2027</sup> blijft als " 2027"; landcodes als " (SWE)" of weg.
  if (-not $Html) { return '' }
  $h = [regex]::Replace($Html, '<sup[^>]*>\s*(\d{4})\s*</sup>', ' $1')
  if ($KeepOrigin) { $h = [regex]::Replace($h, '<sup[^>]*>\s*([^<]+?)\s*</sup>', ' ($1)') }
  $h = [regex]::Replace($h, '<sup[^>]*>.*?</sup>', ' ', 'Singleline')
  return (Get-CleanText $h)
}

function Get-VeraCards([string]$Html) {
  # Alle programmakaartjes uit de lijst (of uit een admin-ajax-vervolgpagina).
  if (-not $Html) { return }
  $parts = [regex]::Split($Html, '<div class="col-xs-60 col-lg-60 event-wrapper')
  for ($i = 1; $i -lt $parts.Count; $i++) {
    $p = $parts[$i]
    try {
      $link = [regex]::Match($p, '<a class="event-link[^"]*?\s([\w-]+)"\s+href="([^"]+)"')
      if (-not $link.Success) { continue }
      $url = [System.Net.WebUtility]::HtmlDecode($link.Groups[2].Value)
      $postId = [regex]::Match($url, '[?&]p=(\d+)').Groups[1].Value
      $pre = Get-CleanText ([regex]::Match($p, '<h4 class="pretitle">(.*?)</h4>', 'Singleline').Groups[1].Value)
      $dateHtml = [regex]::Match($p, '<div class="date">(.*?)</div>', 'Singleline').Groups[1].Value
      $dateText = Get-CleanText ([regex]::Replace($dateHtml, '<h4 class="pretitle">.*?</h4>', ' ', 'Singleline'))
      $img = [regex]::Match($p, "background-image:\s*url\('([^']+)'\)").Groups[1].Value
      if ($img) { $img = [regex]::Replace($img, '-\d+x\d+(\.\w+)$', '$1') }
      $btn = [regex]::Match($p, '<object>\s*<a class="button([^"]*)" href="([^"]*)"[^>]*>(.*?)</a>', 'Singleline')
      [pscustomobject]@{
        PostId   = $postId
        Url      = $url
        Kind     = $link.Groups[1].Value
        Image    = $img
        Pretitle = $pre
        DateText = $dateText
        Date     = (ConvertFrom-DutchDate $dateText)
        Artist   = [regex]::Match($p, '<h3 class="artist[^"]*">(.*?)</h3>', 'Singleline').Groups[1].Value
        Extra    = [regex]::Match($p, '<h4 class="extra[^"]*">(.*?)</h4>', 'Singleline').Groups[1].Value
        Schedule = Get-CleanText ([regex]::Match($p, '<div class="schedule">(.*?)</div>', 'Singleline').Groups[1].Value)
        BtnClass = $(if ($btn.Success) { $btn.Groups[1].Value } else { '' })
        BtnHref  = $(if ($btn.Success) { [System.Net.WebUtility]::HtmlDecode($btn.Groups[2].Value) } else { '' })
        BtnText  = $(if ($btn.Success) { Get-CleanText $btn.Groups[3].Value } else { '' })
      }
    }
    catch { Write-SourceLog "VERA-kaartje overgeslagen: $($_.Exception.Message)" }
  }
}

function Get-VeraTime([string]$Text) {
  if (-not $Text) { return $null }
  $m = [regex]::Match($Text, '^(\d{1,2})[:.](\d{2})')
  if (-not $m.Success) { return $null }
  return New-Object TimeSpan([int]$m.Groups[1].Value, [int]$m.Groups[2].Value, 0)
}

function Get-SourceEvents {
  param([datetime]$From, [datetime]$To)

  $html = Invoke-Fetch -Url ($script:VeraBase + '/programma/?lang=nl')
  $cards = [System.Collections.Generic.List[object]]::new()
  foreach ($c in @(Get-VeraCards $html)) { $cards.Add($c) }
  if ($cards.Count -eq 0) { throw 'VERA: geen evenementen in de programmalijst gevonden (opmaak veranderd?)' }

  # Vervolgpagina's (lazy load) alleen als de eerste pagina het bereik niet dekt.
  $page = 2
  while ($page -le 5) {
    $dates = @($cards | Where-Object { $_.Date } | ForEach-Object { $_.Date })
    if ($dates.Count -and ($dates | Measure-Object -Maximum).Maximum -ge $To) { break }
    $more = Invoke-Fetch -Url ($script:VeraBase + '/wp/wp-admin/admin-ajax.php?action=renderProgramme&category=all&page=' + $page + '&perpage=20&search=')
    $new = @(Get-VeraCards $more)
    if ($new.Count -eq 0) { break }
    foreach ($c in $new) { $cards.Add($c) }
    $page++
  }

  # Dubbelen (overlap tussen pagina's) eruit en alleen wat in het bereik valt.
  $seen = @{}
  $items = [System.Collections.Generic.List[object]]::new()
  foreach ($c in $cards) {
    if (-not $c.Date) { Write-SourceLog "VERA: geen datum in '$($c.DateText)'"; continue }
    $key = if ($c.PostId) { $c.PostId } else { $c.Url }
    if ($seen.ContainsKey($key)) { continue }
    $seen[$key] = $true
    if ($c.Date -lt $From.Date.AddDays(-1) -or $c.Date -ge $To) { continue }
    $items.Add($c)
  }

  # Beschrijving/eindtijd/afbeelding uit de JSON-LD-lijst van de Stager-shop (1 request voor alles).
  $shopInfo = @{}
  $firstShop = @($items | Where-Object { $_.BtnHref -match 'stager\.co/shop/.*/events/\d+' } | Select-Object -First 1)
  if ($firstShop.Count) {
    try {
      $shopHtml = Invoke-Fetch -Url $firstShop[0].BtnHref
      foreach ($n in @(Get-JsonLdEvents $shopHtml)) {
        $id = [regex]::Match(([string](Get-Prop $n 'url') + ' ' + [string](Get-Prop $n '@id')), '/events/(\d+)').Groups[1].Value
        if ($id) { $shopInfo[$id] = $n }
      }
    }
    catch { Write-SourceLog "Stager-lijst niet gelezen: $($_.Exception.Message)" }
  }

  $token = $null
  $tokenTried = $false

  foreach ($c in $items) {
    try {
      $sched = $c.Schedule
      $stage = (($sched -split '\|')[0]).Trim()
      $priceText = [regex]::Match($sched, '(?i)Ticket:\s*([^|]+)').Groups[1].Value.Trim()
      $doors = [regex]::Match($sched, '(?i)doors:\s*(\d{1,2}[:.]\d{2})(?:\s*-\s*(\d{1,2}[:.]\d{2}))?')
      $startM = [regex]::Match($sched, '(?i)start:\s*(\d{1,2}[:.]\d{2})')
      $tStart = $null
      if ($startM.Success) { $tStart = Get-VeraTime $startM.Groups[1].Value }
      $tDoors = $null
      if ($doors.Success) { $tDoors = Get-VeraTime $doors.Groups[1].Value }
      if ($tStart -and $tDoors -and ($tStart - $tDoors).TotalMinutes -eq 1) { $tStart = $tDoors }   # "start: 23:01" bij clubnachten
      if (-not $tStart) { $tStart = $tDoors }
      $start = $c.Date
      if ($tStart) { $start = $c.Date.Add($tStart) }

      $shopId = [regex]::Match($c.BtnHref, 'stager\.co/shop/[^/]+/events/(\d+)').Groups[1].Value
      $node = $null
      if ($shopId -and $shopInfo.ContainsKey($shopId)) { $node = $shopInfo[$shopId] }

      # Eindtijd: Stager-eindtijd, anders bij clubnachten de sluitingstijd uit "doors: 23:00 - 03:00".
      $end = $null
      if ($node) { $end = ConvertFrom-IsoDate ([string](Get-Prop $node 'endDate')) }
      if (-not $end -and $c.Kind -eq 'dansen' -and $doors.Groups[2].Success) {
        $tEnd = Get-VeraTime $doors.Groups[2].Value
        if ($tEnd) { $end = $c.Date.Add($tEnd); if ($end -le $start) { $end = $end.AddDays(1) } }
      }
      if ($end -and $end -le $start) { $end = $null }
      if (-not (Test-InRange -Start $start -End $end -From $From -To $To)) { continue }

      # Titel en beschrijving
      $artist = ConvertFrom-VeraSup $c.Artist
      $extraPlain = ConvertFrom-VeraSup ([regex]::Replace($c.Extra, '</sup>\s*(?=\S)', '</sup>, ')) -KeepOrigin
      $extraPlain = ($extraPlain -replace '\s*,\s*\+\s*', ' + ' -replace ',\s*$', '').Trim()
      $title = $artist
      if (($c.Kind -eq 'dansen') -and $extraPlain) { $title = $artist + ': ' + (ConvertFrom-VeraSup $c.Extra) }
      if (-not $title) { continue }

      $sub = $null
      if ($node) { $sub = Get-CleanText ([string](Get-Prop $node 'description')) }
      if ($sub -match '\d{2}-\d{2}-\d{4},') { $sub = $null }   # automatisch gegenereerde Stager-tekst
      $txtAll = ($title + ' ' + $sub + ' ' + $c.Pretitle)
      $isMusic = ($c.Kind -in @('concert', 'downstage', 'festival')) -and ($txtAll -notmatch '(?i)quiz')
      $descParts = [System.Collections.Generic.List[string]]::new()
      if ($sub) { $descParts.Add(($sub.TrimEnd('.') + '.')) }
      if ($c.Pretitle -and $c.Pretitle -notmatch '(?i)sold ?out|uitverkocht') {
        $pt = $c.Pretitle.ToLowerInvariant(); $descParts.Add(($pt.Substring(0, 1).ToUpperInvariant() + $pt.Substring(1) + '.'))
      }
      if ($extraPlain -and $c.Kind -ne 'dansen') {
        if (-not $isMusic -or $extraPlain -match '(?i)^(special guest|support|met)\b') { $descParts.Add($extraPlain + '.') } else { $descParts.Add('Met ' + $extraPlain + '.') }
      }
      if ($stage -and $stage -match '(?i)stage|zaal|kelder|bar') { $descParts.Add('Zaal: ' + $stage + '.') }

      # Categorie
      $cat = 'muziek'; $subcat = $null
      switch ($c.Kind) {
        'dansen' { $cat = 'uitgaan'; $subcat = Get-VeraGenre $sub; if (-not $subcat) { $subcat = 'Clubnacht' } }
        'zienema' { $cat = 'film'; $subcat = 'Filmvertoning' }
        'extra-event' {
          $cat = 'overig'; $subcat = 'Extra'
          if ($txtAll -match '(?i)expo|poster|tentoonstelling|exhibition') { $cat = 'expo'; $subcat = 'Expositie' }
          elseif ($txtAll -match '(?i)markt|market|fair') { $cat = 'evenement'; $subcat = 'Markt' }
          elseif ($txtAll -match '(?i)lezing|talk|debat|lecture') { $cat = 'lezing'; $subcat = 'Lezing' }
          elseif ($txtAll -match '(?i)workshop') { $cat = 'workshop'; $subcat = 'Workshop' }
        }
        'festival' { $cat = 'muziek'; $subcat = 'Festival' }
        default { $subcat = Get-VeraGenre $sub; if (-not $subcat) { $subcat = 'Concert' } }
      }
      if ($txtAll -match '(?i)quiz') { $cat = 'overig'; $subcat = 'Quiz' }

      # Beschikbaarheid
      $avail = 'unknown'; $note = $null; $free = $false; $ticketUrl = $null
      $labelText = ($c.Pretitle + ' ' + $c.BtnText + ' ' + $title)
      if ($labelText -match '(?i)geannuleerd|afgelast|cancel+ed|verplaatst|postponed') { $avail = 'cancelled' }
      elseif ($c.BtnClass -match 'soldout' -or $c.BtnText -match '(?i)sold ?out|uitverkocht' -or $c.Pretitle -match '(?i)^sold ?out$|^uitverkocht$') { $avail = 'soldout' }
      elseif ($c.BtnClass -match 'free-event' -or $priceText -match '(?i)gratis|free') { $avail = 'walkin'; $free = $true; $note = 'Gratis toegang' }
      elseif ($shopId) {
        $avail = 'available'   # knop "Koop ticket"; hieronder exact via de ticketshop
        $ticketUrl = $c.BtnHref
        if (-not $tokenTried) { $tokenTried = $true; $token = Get-VeraStagerToken }
        if ($token) {
          try {
            $st = Get-VeraStagerStatus -EventId $shopId -Token $token
            if ($st) { $avail = $st.Availability; if ($st.Note) { $note = $st.Note } }
          }
          catch { Write-SourceLog "Stager-status $shopId mislukt: $($_.Exception.Message)" }
        }
      }
      elseif ($c.BtnHref) { $ticketUrl = $c.BtnHref; $avail = 'available' }
      else { $note = 'Geen losse kaartverkoop via VERA' }

      $price = $null
      if ($free) { $price = 'Gratis' }
      elseif ($priceText) {
        $n = ConvertTo-Number $priceText
        if ($null -ne $n -and $n -gt 0) { $price = Format-Price $n }
      }

      $img = $c.Image
      if (-not $img -and $node) { $img = Get-SchemaImage $node }

      New-Event -Title $title -Start $start -End $end -Venue 'VERA' -Address $script:VeraAddress `
        -Category $cat -Subcategory $subcat -Price $price -Free:$free -Availability $avail -AvailabilityNote $note `
        -Url $c.Url -TicketUrl $ticketUrl -Image $img -Description ($descParts -join ' ')
    }
    catch { Write-SourceLog "VERA-evenement '$($c.DateText)' overgeslagen: $($_.Exception.Message)" }
  }
}
