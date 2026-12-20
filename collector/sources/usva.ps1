# sources/usva.ps1 - USVA, cultureel studentencentrum (Munnekeholm 10).
# Werkwijze:
#   1. https://www.usva.nl/programma/ (WordPress/JetEngine, server-side HTML, 10 items per pagina;
#      pagina 2 via ?jsf=jet-engine:agenda&pagenum=2): categorie, datum, zaal, begin/eind, titel, prijs-tekst
#      ("Free!", "Free, just walk in!") en eventueel een "Ticket"-link naar Stager.
#   2. Stager-shop https://usva.stager.co/shop/agenda: JSON-LD ItemList met per evenement offers.availability
#      (InStock/SoldOut) en eventStatus -> beschikbaarheid van de evenementen met ticket (ook gratis tickets).
#   Zonder ticketlink en met "free/gratis/walk in" -> walkin. Voorstellingen met tickets via SPOT worden overgeslagen
#   (die levert de bron 'spot'). Meerweekse cursussen (Stager-shop "cursussen") worden bewust niet opgenomen.
$Source = @{ Id = 'usva'; Name = 'USVA'; Url = 'https://www.usva.nl/programma/'; Priority = 10 }

$script:UsvaVenue = 'USVA'
$script:UsvaAddress = 'Munnekeholm 10'
$script:UsvaStagerShop = 'https://usva.stager.co/shop/agenda'

function Get-UsvaCategory([string]$WebCat, [string]$Title) {
  $t = $Title.ToLowerInvariant()
  switch -Regex ($WebCat.ToLowerInvariant()) {
    '^comedy' { return @('comedy', 'Comedy') }
    '^toneel' { return @('theater', 'Toneel') }
    '^film' { return @('film', 'Film') }
    '^muziek' { return @('muziek', 'Live muziek') }
    '^workshop' { return @('workshop', 'Workshop') }
    '^cursuspresentatie' { return @('theater', 'Cursuspresentatie') }
    '^te gast' { return @('theater', 'Voorstelling') }
    '^actualiteit' { return @('lezing', 'Talk') }
  }
  if ($t -match 'markt|market') { return @('evenement', 'Markt') }
  if ($t -match 'quiz') { return @('uitgaan', 'Pubquiz') }
  if ($t -match 'jam ?session|open mic|open podium') { return @('muziek', 'Open podium') }
  if ($t -match 'craft|workshop|crochet|haken|breien|knit|teken|draw|paint') { return @('workshop', 'Workshop') }
  if ($t -match 'book ?club|boekenclub|lezing|talk|debat') { return @('lezing', 'Boekenclub') }
  if ($t -match 'dungeons|d&d|game|spel') { return @('overig', 'Spelavond') }
  if ($t -match 'film|movie|flicks') { return @('film', 'Film') }
  return @('evenement', 'Event')
}

function Get-UsvaStager {
  # Stager JSON-LD -> hashtable eventId -> @{ Name; Start; End; Availability; Price; Url; Image; Description }
  $map = @{}
  $html = Invoke-Fetch -Url $script:UsvaStagerShop
  foreach ($n in @(Get-JsonLdEvents $html)) {
    try {
      $url = [string](Get-Prop $n 'url')
      $idm = [regex]::Match($url, '/events/(\d+)')
      if (-not $idm.Success) { continue }
      $avail = Get-SchemaAvailability $n
      $prices = @(@(Get-Prop $n 'offers') | ForEach-Object { ConvertTo-Number (Get-Prop $_ 'price') } | Where-Object { $null -ne $_ })
      $price = $null
      if ($prices.Count) {
        $min = ($prices | Measure-Object -Minimum).Minimum; $max = ($prices | Measure-Object -Maximum).Maximum
        $price = if ($max -le 0) { 'Gratis' } else { Format-Price $min $max }
      }
      $map[$idm.Groups[1].Value] = @{
        Name = Get-CleanText ([string](Get-Prop $n 'name')); Start = ConvertFrom-IsoDate ([string](Get-Prop $n 'startDate'))
        End = ConvertFrom-IsoDate ([string](Get-Prop $n 'endDate')); Availability = $avail; Price = $price
        Url = ($url -replace '^https://Usva\.', 'https://usva.'); Image = Get-SchemaImage $n; Description = [string](Get-Prop $n 'description')
      }
    }
    catch { Write-SourceLog "USVA: Stager-item overgeslagen: $($_.Exception.Message)" }
  }
  Write-SourceLog "USVA: $($map.Count) evenementen in de Stager-shop"
  return $map
}

function Read-UsvaListing([string]$Html) {
  $list = [System.Collections.Generic.List[object]]::new()
  $starts = [regex]::Matches($Html, '<div class="jet-listing-grid__item[^"]*"[^>]*data-post-id="(\d+)"')
  for ($k = 0; $k -lt $starts.Count; $k++) {
    try {
      $s = $starts[$k].Index
      $e = if ($k + 1 -lt $starts.Count) { $starts[$k + 1].Index } else { [Math]::Min($Html.Length, $s + 15000) }
      $raw = $Html.Substring($s, $e - $s)
      $img = [regex]::Match($raw, 'background-image:url\("([^"]+)"\)').Groups[1].Value
      $v = [regex]::Replace($raw, '<style\b[^>]*>.*?</style>', '', 'Singleline')
      $h2 = [regex]::Match($v, '<h2 class="elementor-heading-title[^"]*">\s*<a href="([^"]+)">(.*?)</a>', 'Singleline')
      if (-not $h2.Success) { continue }
      $custom = @([regex]::Matches($v, 'elementor-post-info__item--type-custom">(.*?)</span>', 'Singleline') | ForEach-Object { Get-CleanText $_.Groups[1].Value } | Where-Object { $_ })
      $times = @($custom | Where-Object { $_ -match '^\d{1,2}[:.]\d{2}$' })
      $other = @($custom | Where-Object { $_ -notmatch '^\d{1,2}[:.]\d{2}$' })
      $list.Add([pscustomobject]@{
          PostId   = $starts[$k].Groups[1].Value
          Category = Get-CleanText ([regex]::Match($v, '<span class="elementor-post-info__terms-list-item">(.*?)</span>', 'Singleline').Groups[1].Value)
          Date     = Get-CleanText ([regex]::Match($v, 'jet-listing-dynamic-field__content"\s*>(.*?)</div>', 'Singleline').Groups[1].Value)
          Hall     = $(if ($other.Count) { $other[0] } else { $null })
          Extra    = @($other | Select-Object -Skip 1)
          StartT   = $(if ($times.Count) { $times[0] } else { $null })
          EndT     = $(if ($times.Count -gt 1) { $times[1] } else { $null })
          Title    = Get-CleanText $h2.Groups[2].Value
          Url      = $h2.Groups[1].Value
          Ticket   = [regex]::Match($v, '<a href="([^"]+)" class="jet-listing-dynamic-link__link"').Groups[1].Value
          Image    = $img
        })
    }
    catch { Write-SourceLog "USVA: lijstitem overgeslagen: $($_.Exception.Message)" }
  }
  return $list.ToArray()
}

function Get-UsvaDescription([string]$Url) {
  try {
    # Eerste alinea's in <main>, voor het "Explore"-blok (carrousel met cursussen), zonder de praktische regels.
    $h = Invoke-Fetch -Url $Url
    $i = $h.IndexOf('<main')
    if ($i -lt 0) { $i = $h.IndexOf('elementor-heading-title') }
    if ($i -lt 0) { return $null }
    $e = $h.IndexOf('>Explore<', $i)
    if ($e -lt 0) { $e = $h.IndexOf('</main>', $i) }
    if ($e -lt 0) { $e = $h.IndexOf('<footer', $i) }
    if ($e -lt 0) { $e = $h.Length }
    $main = $h.Substring($i, $e - $i)
    $parts = New-Object System.Collections.Generic.List[string]
    $len = 0
    foreach ($m in [regex]::Matches($main, '<p\b[^>]*>(.*?)</p>', 'Singleline')) {
      $t = Get-CleanText $m.Groups[1].Value
      if ($t.Length -lt 25 -or $t -match '(?i)^\W*(date|time|location|tickets?|datum|tijd|locatie|prijs)\s*:') { continue }
      $parts.Add($t); $len += $t.Length
      if ($len -gt 180) { break }
    }
    if ($parts.Count) { return ($parts -join ' ') }
  }
  catch { Write-SourceLog "USVA: detailpagina mislukt ($Url): $($_.Exception.Message)" }
  return $null
}

function Get-SourceEvents {
  param([datetime]$From, [datetime]$To)

  $html = Invoke-Fetch -Url $Source.Url
  $items = [System.Collections.Generic.List[object]]::new()
  foreach ($x in @(Read-UsvaListing $html)) { $items.Add($x) }
  if ($items.Count -eq 0) { throw 'USVA: geen agenda-items gevonden op /programma/ (layout gewijzigd?)' }
  $pages = 1
  $pm = [regex]::Match($html, 'data-pages="(\d+)"')
  if ($pm.Success) { $pages = [int]$pm.Groups[1].Value }
  $page = 2
  while ($page -le [Math]::Min($pages, 4)) {
    $last = $null
    foreach ($x in $items) { $d = ConvertFrom-DutchDate ($x.Date -replace '/', '-'); if ($d -and ($null -eq $last -or $d -gt $last)) { $last = $d } }
    if ($last -and $last -ge $To) { break }
    try { foreach ($x in @(Read-UsvaListing (Invoke-Fetch -Url ($Source.Url + "?jsf=jet-engine:agenda&pagenum=$page")))) { $items.Add($x) } }
    catch { Write-SourceLog "USVA: pagina $page mislukt: $($_.Exception.Message)"; break }
    $page++
  }
  Write-SourceLog "USVA: $($items.Count) items op de programmapagina('s)"

  $stager = @{}
  try { $stager = Get-UsvaStager } catch { Write-SourceLog "USVA: Stager-shop niet leesbaar: $($_.Exception.Message)" }

  $usedStager = @{}
  $seen = @{}
  foreach ($it in $items) {
    try {
      if ($seen.ContainsKey($it.PostId)) { continue }
      $seen[$it.PostId] = $true
      $day = ConvertFrom-DutchDate ($it.Date -replace '/', '-')
      if (-not $day) { continue }
      $day = $day.Date
      if ($day -lt $From.Date -or $day -ge $To) { continue }
      $extraText = ($it.Extra -join ' ')
      if (-not $it.StartT) { Write-SourceLog "USVA: zonder begintijd overgeslagen (oproep/nieuws): $($it.Title)"; continue }
      if ($it.Ticket -match 'spotgroningen\.nl') { Write-SourceLog "USVA: kaartverkoop via SPOT, overgeslagen (bron spot): $($it.Title)"; continue }

      $st = Get-TimeFromText $it.StartT
      $start = if ($st) { $day.Add($st) } else { $day }
      $end = $null
      if ($it.EndT) { $et = Get-TimeFromText $it.EndT; if ($et) { $end = $day.Add($et); if ($end -le $start) { $end = $end.AddDays(1) } } }

      $avail = $null; $note = $null; $price = $null; $ticketUrl = $null; $sg = $null
      $sid = [regex]::Match($it.Ticket, 'stager\.co/.*/events/(\d+)').Groups[1].Value
      if ($sid -and $stager.ContainsKey($sid)) { $sg = $stager[$sid]; $usedStager[$sid] = $true }
      if ($it.Ticket) { $ticketUrl = $it.Ticket }
      if ($sg) {
        $avail = $sg.Availability
        $price = $sg.Price
        if ($sg.End -and -not $end) { $end = $sg.End }
      }
      $freeText = $extraText -match '(?i)\bfree\b|gratis|vrij entree|walk in|binnenlopen'
      if (-not $avail) {
        if (-not $it.Ticket -and $freeText) { $avail = 'walkin'; if ($extraText -match '(?i)walk in') { $note = 'Gratis, gewoon binnenlopen' } }
        else { $avail = Get-AvailabilityFromText $extraText }
      }
      if (-not $avail -and $it.Ticket) { $note = 'Beschikbaarheid niet gevonden in de ticketshop' }
      if (-not $avail) { $avail = 'unknown' }
      if (-not $price -and $freeText) { $price = 'Gratis' }
      if ($avail -eq 'available' -and $price -eq 'Gratis') { $note = 'Gratis, wel aanmelden/ticket nodig' }
      if ($extraText -match '(?i)try ?-?out') { $note = (('Try-out. ' + $note).Trim()) }

      $cat = Get-UsvaCategory $it.Category $it.Title
      $desc = Get-UsvaDescription $it.Url
      $ev = @{
        Title = $it.Title; Start = $start; Venue = $script:UsvaVenue; Address = $script:UsvaAddress
        Category = $cat[0]; Subcategory = $cat[1]; Availability = $avail; Url = $it.Url
      }
      if ($end) { $ev.End = $end }
      if ($price) { $ev.Price = $price }
      if ($note) { $ev.AvailabilityNote = $note }
      if ($ticketUrl) { $ev.TicketUrl = $ticketUrl }
      if ($it.Image) { $ev.Image = $it.Image } elseif ($sg -and $sg.Image) { $ev.Image = $sg.Image }
      if ($desc) { $ev.Description = $desc }
      New-Event @ev
    }
    catch { Write-SourceLog "USVA: fout bij '$($it.Title)': $($_.Exception.Message)" }
  }

  # Stager-evenementen in het bereik die (nog) niet op de website-lijst staan
  foreach ($sid in @($stager.Keys)) {
    try {
      if ($usedStager.ContainsKey($sid)) { continue }
      $sg = $stager[$sid]
      if (-not $sg.Start -or $sg.Start -lt $From -or $sg.Start -ge $To) { continue }
      $avail = if ($sg.Availability) { $sg.Availability } else { 'unknown' }
      $cat = Get-UsvaCategory '' $sg.Name
      $ev = @{
        Title = $sg.Name; Start = $sg.Start; Venue = $script:UsvaVenue; Address = $script:UsvaAddress
        Category = $cat[0]; Subcategory = $cat[1]; Availability = $avail; Url = $sg.Url; TicketUrl = $sg.Url
      }
      if ($sg.End) { $ev.End = $sg.End }
      if ($sg.Price) { $ev.Price = $sg.Price }
      if ($sg.Image) { $ev.Image = $sg.Image }
      New-Event @ev
    }
    catch { Write-SourceLog "USVA: Stager-evenement $sid overgeslagen: $($_.Exception.Message)" }
  }
}
