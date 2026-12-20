# sources/simplon.ps1 - Simplon (Boterdiep 71).
# Programmalijst simplon.nl/programma/ (datum "vr 18.12", titel, genres, knop TICKETS / GRATIS / UITVERKOCHT).
# Per evenement in het bereik: detailpagina (Open/Start/Locatie/Genre/prijs) en beschikbaarheid exact via
# de Stager-ticketshop van Simplon: anonieme shopsessie + /shop/v1/events/<id>/tickets-overview
# (soldOut, ticketsLeft). "UITVERKOCHT" op de site is ook leidend. Eindtijd uit de JSON-LD-lijst van de shop
# (de availability in die JSON-LD is niet betrouwbaar en wordt niet gebruikt).
$Source = @{ Id = 'simplon'; Name = 'Simplon'; Url = 'https://simplon.nl/programma/'; Priority = 10 }

$script:SimplonBase = 'https://simplon.nl'
$script:SimplonShop = 'https://simplon.stager.co'
$script:SimplonShopId = 301
$script:SimplonAddress = 'Boterdiep 71'

function Get-SimplonStagerToken {
  try {
    $txt = Invoke-Fetch -Url ($script:SimplonShop + '/shop/v1/session/new?shopId=' + $script:SimplonShopId + '&locale=NL&hasOrderToken=false') -Method POST -Body '' -Headers @{ Accept = 'application/json' } -NoCache
    $jwt = Get-PropPath (ConvertFrom-JsonSafe $txt) 'accessToken.jwt'
    if ($jwt) { return [string]$jwt }
  }
  catch { Write-SourceLog "Stager-sessie mislukt: $($_.Exception.Message)" }
  return $null
}

function Get-SimplonStagerStatus([string]$EventId, [string]$Token) {
  $o = Invoke-FetchJson -Url ($script:SimplonShop + '/shop/v1/events/' + $EventId + '/tickets-overview') -Headers @{ Authorization = ('Bearer ' + $Token) }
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

function Get-SimplonDate([string]$Text) {
  # "vr 18.12" -> datum (jaar dichtst bij vandaag)
  $m = [regex]::Match($Text, '(\d{1,2})\.(\d{1,2})(?:\.(\d{2,4}))?')
  if (-not $m.Success) { return $null }
  $day = [int]$m.Groups[1].Value; $month = [int]$m.Groups[2].Value
  $today = Get-TodayNL
  $year = $today.Year
  if ($m.Groups[3].Success) { $year = [int]$m.Groups[3].Value; if ($year -lt 100) { $year += 2000 } }
  try { $d = New-Object DateTime($year, $month, $day) } catch { return $null }
  if (-not $m.Groups[3].Success) {
    if ($d -lt $today.AddDays(-60)) { $d = $d.AddYears(1) }
    elseif ($d -gt $today.AddDays(305)) { $d = $d.AddYears(-1) }
  }
  return $d
}

function Get-SimplonTime([string]$Text) {
  if (-not $Text) { return $null }
  $m = [regex]::Match($Text, '(\d{1,2})[:.](\d{2})')
  if (-not $m.Success) { return $null }
  $h = [int]$m.Groups[1].Value
  if ($h -gt 23) { return $null }
  return New-Object TimeSpan($h, [int]$m.Groups[2].Value, 0)
}

function Get-SimplonCards([string]$Html) {
  $blocks = [regex]::Matches($Html, '<div class="block block--event[^"]*"(?:\s+data-filter=''([^'']*)'')?[^>]*>(.*?)</ul>\s*</div>\s*</div>', 'Singleline')
  foreach ($b in $blocks) {
    try {
      $v = $b.Groups[2].Value
      $genres = @()
      if ($b.Groups[1].Value) {
        try { $genres = @(ConvertFrom-JsonSafe ([System.Net.WebUtility]::HtmlDecode($b.Groups[1].Value))) } catch { $genres = @() }
      }
      $links = @([regex]::Matches($v, '<li>\s*<a href="([^"]*)"[^>]*>\s*(.*?)\s*</a>', 'Singleline') | ForEach-Object {
          [pscustomobject]@{ Url = [System.Net.WebUtility]::HtmlDecode($_.Groups[1].Value); Text = (Get-CleanText $_.Groups[2].Value) } })
      $kind = ''; $btnText = ''; $btnUrl = ''
      if ($links.Count -ge 1) { $kind = $links[0].Text.ToLowerInvariant() }
      if ($links.Count -ge 2) { $btnText = $links[1].Text; $btnUrl = $links[1].Url }
      [pscustomobject]@{
        Url      = [System.Net.WebUtility]::HtmlDecode([regex]::Match($v, '<a href="([^"]+)" class="block__content"').Groups[1].Value)
        DateText = Get-CleanText ([regex]::Match($v, 'block__date">(.*?)</p>', 'Singleline').Groups[1].Value)
        Title    = Get-CleanText ([regex]::Match($v, 'block__title">(.*?)</h2>', 'Singleline').Groups[1].Value)
        Subtitle = Get-CleanText ([regex]::Match($v, 'block__subtitle">(.*?)</p>', 'Singleline').Groups[1].Value)
        Meta     = Get-CleanText ([regex]::Match($v, 'block__meta">(.*?)</p>', 'Singleline').Groups[1].Value)
        Image    = [regex]::Match($v, '<img[^>]+src="([^"]+)"').Groups[1].Value
        Genres   = @($genres | Where-Object { $_ -and ([string]$_) -notmatch '^\d' } | ForEach-Object { [string]$_ })
        Kind     = $kind
        BtnText  = $btnText
        BtnUrl   = $btnUrl
      }
    }
    catch { Write-SourceLog "Simplon-kaartje overgeslagen: $($_.Exception.Message)" }
  }
}

$script:SimplonGenreLabels = @{
  'afrobeat' = 'Afrobeat'; 'amapiano' = 'Amapiano'; 'bass' = 'Bass'; 'comedy' = 'Comedy'; 'dubstep' = 'Dubstep'; 'electronic' = 'Elektronisch'
  'folk' = 'Folk'; 'hiphop' = 'Hiphop'; 'house' = 'House'; 'indie' = 'Indie'; 'klezmer' = 'Klezmer'; 'metal' = 'Metal'; 'nl-pop' = 'Nederpop'
  'pop' = 'Pop'; 'punk' = 'Punk'; 'rb' = 'R&B'; 'reggae' = 'Reggae'; 'rock' = 'Rock'; 'singer-songwriter' = 'Singer-songwriter'; 'ska' = 'Ska'
  'soul' = 'Soul'; 'techno' = 'Techno'; 'ukg' = 'UK garage'
}

function Get-SourceEvents {
  param([datetime]$From, [datetime]$To)

  $html = Invoke-Fetch -Url ($script:SimplonBase + '/programma/')
  $cards = @(Get-SimplonCards $html)
  if ($cards.Count -eq 0) { throw 'Simplon: geen evenementen in de programmalijst gevonden (opmaak veranderd?)' }

  $items = @($cards | Where-Object {
      $d = Get-SimplonDate $_.DateText
      $d -and $d -ge $From.Date.AddDays(-1) -and $d -lt $To })

  # Start/eindtijden uit de JSON-LD-lijst van de Stager-shop (1 request voor alle shop-evenementen).
  $shopInfo = @{}
  $firstShop = @($items | Where-Object { $_.BtnUrl -match 'stager\.co/shop/.*/events/\d+' } | Select-Object -First 1)
  if ($firstShop.Count) {
    try {
      $shopHtml = Invoke-Fetch -Url $firstShop[0].BtnUrl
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
      $date = Get-SimplonDate $c.DateText
      $title = $c.Title
      if (-not $title) { continue }

      # Detailpagina: Open / Start / Locatie / Genre en de ticketknop met prijs.
      $detail = $null
      $meta = @{}
      $btnDetail = ''
      $pageDesc = $null
      if ($c.Url) {
        try {
          $detail = Invoke-Fetch -Url $c.Url
          foreach ($m in [regex]::Matches($detail, '<li>\s*<span>\s*([^<]+?)\s*</span>\s*<span>\s*([^<]*?)\s*</span>\s*</li>')) {
            $meta[(Get-CleanText $m.Groups[1].Value).ToLowerInvariant()] = Get-CleanText $m.Groups[2].Value
          }
          $btnDetail = Get-CleanText ([regex]::Match($detail, '<ul class="block__menu">(.*?)</ul>', 'Singleline').Groups[1].Value)
          foreach ($n in @(Get-JsonLd $detail)) {
            if ([string](Get-Prop $n '@type') -eq 'WebPage') { $pageDesc = Get-CleanText ([string](Get-Prop $n 'description')) }
          }
        }
        catch { Write-SourceLog "Simplon-detail niet gelezen ($($c.Url)): $($_.Exception.Message)" }
      }

      $shopId = [regex]::Match($c.BtnUrl, 'stager\.co/shop/[^/]+/events/(\d+)').Groups[1].Value
      if (-not $shopId -and $detail) { $shopId = [regex]::Match($detail, 'stager\.co/shop/[^/"]+/events/(\d+)').Groups[1].Value }
      $node = $null
      if ($shopId -and $shopInfo.ContainsKey($shopId)) { $node = $shopInfo[$shopId] }

      $tStart = $null
      if ($meta.ContainsKey('start')) { $tStart = Get-SimplonTime $meta['start'] }
      if (-not $tStart -and $meta.ContainsKey('open')) { $tStart = Get-SimplonTime $meta['open'] }
      $start = $date
      if ($tStart) { $start = $date.Add($tStart) }
      elseif ($node) {
        $s2 = ConvertFrom-IsoDate ([string](Get-Prop $node 'startDate'))
        if ($s2 -and $s2.Date -eq $date) { $start = $s2 }
      }
      $end = $null
      if ($node) { $end = ConvertFrom-IsoDate ([string](Get-Prop $node 'endDate')) }
      if ($end -and $end -le $start) { $end = $null }
      if (-not (Test-InRange -Start $start -End $end -From $From -To $To)) { continue }

      # Categorie en genre
      $genreText = ''
      if ($meta.ContainsKey('genre')) { $genreText = $meta['genre'] }
      $all = ($title + ' ' + $c.Subtitle + ' ' + $c.Meta + ' ' + $genreText + ' ' + ($c.Genres -join ' '))
      $cat = 'muziek'
      switch ($c.Kind) {
        'dance' { $cat = 'uitgaan' }
        'misc' { $cat = 'overig' }
      }
      if ($all -match '(?i)comedy') { $cat = 'comedy' }
      elseif ($cat -eq 'overig' -and $all -match '(?i)expo|poster|tentoonstelling|exhibition') { $cat = 'expo' }
      elseif ($cat -eq 'overig' -and $all -match '(?i)\bfilm|movie|cinema') { $cat = 'film' }
      $subcat = $null
      if ($genreText) { $subcat = (($genreText -split ',')[0]).Trim() }
      if (-not $subcat -and $c.Genres.Count) {
        $g = $c.Genres[0].ToLowerInvariant()
        $subcat = if ($script:SimplonGenreLabels.ContainsKey($g)) { $script:SimplonGenreLabels[$g] } else { $c.Genres[0] }
      }
      if ($subcat) { $subcat = $subcat.Substring(0, 1).ToUpperInvariant() + $subcat.Substring(1) }
      if (-not $subcat) { $subcat = switch ($cat) { 'uitgaan' { 'Clubnacht' } 'comedy' { 'Comedy' } 'expo' { 'Expositie' } default { 'Concert' } } }

      # Beschikbaarheid
      $avail = 'unknown'; $note = $null; $free = $false; $ticketUrl = $null; $low = $null
      $label = ($c.BtnText + ' ' + $btnDetail)
      if (($title + ' ' + $c.Subtitle + ' ' + $label) -match '(?i)geannuleerd|afgelast|cancel+ed|verplaatst|postponed') { $avail = 'cancelled' }
      elseif ($label -match '(?i)uitverkocht|sold ?out') { $avail = 'soldout' }
      elseif ($label -match '(?i)gratis|free') { $avail = 'walkin'; $free = $true; $note = 'Gratis toegang' }
      elseif ($shopId) {
        $avail = 'available'
        $ticketUrl = $script:SimplonShop + '/shop/default/events/' + $shopId
        if ($c.BtnUrl -match 'stager\.co') { $ticketUrl = $c.BtnUrl }
        if (-not $tokenTried) { $tokenTried = $true; $token = Get-SimplonStagerToken }
        if ($token) {
          try {
            $st = Get-SimplonStagerStatus -EventId $shopId -Token $token
            if ($st) { $avail = $st.Availability; $low = $st.Low; if ($st.Note) { $note = $st.Note } }
          }
          catch { Write-SourceLog "Stager-status $shopId mislukt: $($_.Exception.Message)" }
        }
      }
      elseif ($c.BtnUrl -and $c.BtnText -match '(?i)ticket') { $avail = 'available'; $ticketUrl = $c.BtnUrl }

      $price = $null
      if ($free) { $price = 'Gratis' }
      else {
        $pm = [regex]::Match($btnDetail, '(?i)tickets?[^\d]{0,4}(\d+(?:[.,]\d{1,2})?)')
        $pn = $null
        if ($pm.Success) { $pn = ConvertTo-Number $pm.Groups[1].Value }
        if (-not $pn -and $low) { $pn = $low }
        if (-not $pn -and $node) { $sp = Get-SchemaPrice $node; if ($sp) { $price = $sp } }
        if ($pn) { $price = Format-Price $pn }
      }

      $desc = [System.Collections.Generic.List[string]]::new()
      if ($c.Subtitle) { $desc.Add($c.Subtitle + '.') }
      if ($c.Meta) { $desc.Add(($c.Meta -replace '\s*\|\s*', '. ').TrimEnd('.') + '.') }
      if ($pageDesc -and ($desc -join ' ').Length -lt 120) { $desc.Add($pageDesc) }
      if ($meta.ContainsKey('locatie') -and $meta['locatie']) { $desc.Add('Zaal: ' + $meta['locatie'] + '.') }
      if ($meta.ContainsKey('open') -and $meta['open'] -and $tStart) { $desc.Add('Deuren open ' + $meta['open'] + '.') }

      $img = $c.Image
      if (-not $img -and $node) { $img = Get-SchemaImage $node }

      New-Event -Title $title -Start $start -End $end -Venue 'Simplon' -Address $script:SimplonAddress `
        -Category $cat -Subcategory $subcat -Price $price -Free:$free -Availability $avail -AvailabilityNote $note `
        -Url $c.Url -TicketUrl $ticketUrl -Image $img -Description ($desc -join ' ')
    }
    catch { Write-SourceLog "Simplon-evenement '$($c.Title)' overgeslagen: $($_.Exception.Message)" }
  }
}
