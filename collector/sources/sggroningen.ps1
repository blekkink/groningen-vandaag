# sources/sggroningen.ps1 - Studium Generale Groningen (publiekslezingen, meestal Academiegebouw).
# Werking:
#  1. https://sggroningen.stager.co/shop/default (Stager-ticketshop) bevat JSON-LD met alle komende
#     SG-avonden: begin/eind met tijdzone, zaal + adres, prijzen en beschikbaarheid per tickettype.
#  2. https://sggroningen.nl/nl/programma?page=N (Drupal-view, oplopend op datum) geeft titel, spreker,
#     taal, samenvatting, afbeelding en de ticketlink (meestal Stager, soms bijv. forum.nl).
#  3. Alleen voor avonden binnen het bereik wordt de detailpagina gelezen (tijd, locatie, prijs-tekst).
# Beschikbaarheid: Stager-JSON-LD via het event-id in de ticketlink (InStock -> available,
# SoldOut -> soldout, eventStatus Cancelled -> cancelled; alleen de 'gewone' tickets tellen, niet de
# studententickets). Andere ticketsite: JSON-LD van die pagina. Geen ticketlink: tekst van de pagina.
$Source = @{ Id = 'sggroningen'; Name = 'Studium Generale Groningen'; Url = 'https://sggroningen.nl/nl/programma'; Priority = 10 }

$script:SgBase = 'https://sggroningen.nl'
$script:SgStagerShop = 'https://sggroningen.stager.co/shop/default'

function Get-SgField([string]$Html, [string]$Name) {
  # Inhoud van Drupal-veld 'field--name-<Name>'. Met zichtbaar label: de field__item-div daarbinnen.
  if (-not $Html) { return $null }
  $m = [regex]::Match($Html, '<div[^>]*class="([^"]*\bfield--name-' + [regex]::Escape($Name) + '(?=[\s"])[^"]*)"[^>]*>(.*?)</div>', 'Singleline')
  if (-not $m.Success) { return $null }
  if ($m.Groups[1].Value -match '\bfield__item\b') { return $m.Groups[2].Value }
  $rest = $Html.Substring($m.Index)
  $m2 = [regex]::Match($rest, 'class="field__item[^"]*"[^>]*>(.*?)</div>', 'Singleline')
  if ($m2.Success) { return $m2.Groups[1].Value }
  return $m.Groups[2].Value
}

function ConvertTo-SgUrl([string]$Href) {
  if ([string]::IsNullOrWhiteSpace($Href)) { return $null }
  $u = Resolve-Url $script:SgBase $Href
  if ($u) { $u = $u -replace '(?i)^(https?://[^/]+)/index\.php/', '$1/' }
  return $u
}

function Get-SgStagerMap {
  # event-id (uit de Stager-URL) -> JSON-LD Event-node
  $map = @{}
  try {
    $html = Invoke-Fetch -Url $script:SgStagerShop
    foreach ($n in @(Get-JsonLdEvents $html)) {
      $u = [string](Get-Prop $n 'url')
      if (-not $u) { $u = [string](Get-Prop $n '@id') }
      $m = [regex]::Match($u, '/events/(\d+)')
      if ($m.Success) { $map[$m.Groups[1].Value] = $n }
    }
    Write-SourceLog ('Stager: {0} voorstellingen in de shop' -f $map.Count)
  }
  catch { Write-SourceLog "Stager-shop niet leesbaar: $($_.Exception.Message)" }
  return $map
}

function Get-SgStagerId([string]$Url) {
  if (-not $Url) { return $null }
  $m = [regex]::Match($Url, 'stager\.co/.*?/events/(\d+)')
  if ($m.Success) { return $m.Groups[1].Value }
  return $null
}

function Get-SgGeneralOffers($Node) {
  # Alleen de tickets die iedereen kan kopen (niet student/scholier/medewerker).
  $offers = @(@(Get-Prop $Node 'offers') | Where-Object { $null -ne $_ })
  $general = @($offers | Where-Object { [string](Get-Prop $_ 'name') -notmatch '(?i)student|scholier|medewerker|staff|member|vriend|\blid\b|cjp' })
  if ($general.Count) { return $general }
  return $offers
}

function Get-SgStagerStatus($Node) {
  # Geeft @(availability, note)
  $status = [string](Get-Prop $Node 'eventStatus')
  if ($status -match 'EventCancelled|EventPostponed|EventMovedOnline') { return @('cancelled', 'Geannuleerd of verplaatst') }
  $offers = @(Get-SgGeneralOffers $Node)
  $vals = @($offers | ForEach-Object { ([string](Get-Prop $_ 'availability')) -replace '^.*[/:]', '' } | Where-Object { $_ })
  if (-not $vals.Count) { return @('unknown', $null) }
  if (@($vals | Where-Object { $_ -ne 'PreOrder' }).Count -eq 0) { return @('unknown', 'Kaartverkoop nog niet gestart') }
  $a = Get-SchemaAvailability ([pscustomobject]@{ offers = $offers })
  if (-not $a) { return @('unknown', $null) }
  if ($a -eq 'soldout') { return @('soldout', 'Uitverkocht') }
  return @($a, $null)
}

function Get-SgPrice([string]$TicketsText, $Node) {
  $t = [string]$TicketsText
  $am = [regex]::Match($t, '(\d+(?:[.,]\d{1,2})?)')
  if ($am.Success -and $t -match '\d') {
    $v = ConvertTo-Number $am.Groups[1].Value
    if ($null -ne $v -and $v -gt 0) {
      $p = Format-Price $v
      if ($t -match '(?i)student' -and $t -match '(?i)gratis|free') { $p += ' (studenten gratis)' }
      return $p
    }
  }
  if ($t -match '(?i)\b(gratis|free|vrij toegankelijk|vrije toegang)\b') { return 'Gratis' }
  if ($Node) {
    $prices = @(@(Get-SgGeneralOffers $Node) | ForEach-Object { ConvertTo-Number (Get-Prop $_ 'price') } | Where-Object { $null -ne $_ })
    if ($prices.Count) {
      $min = ($prices | Measure-Object -Minimum).Minimum
      $max = ($prices | Measure-Object -Maximum).Maximum
      if ($max -le 0) { return 'Gratis' }
      if ($min -le 0) { $min = $max }
      return (Format-Price $min $max)
    }
  }
  return $null
}

function Get-SgListItems([string]$Html) {
  # Teasers uit de programmalijst (alleen het view-content-blok, niet de rest van de pagina).
  if (-not $Html) { return }
  $i = $Html.IndexOf('class="view-content"')
  if ($i -lt 0) { return }
  $j = $Html.IndexOf('class="pager"', $i)
  $seg = if ($j -gt $i) { $Html.Substring($i, $j - $i) } else { $Html.Substring($i) }
  foreach ($m in [regex]::Matches($seg, '<article\b.*?</article>', 'Singleline')) {
    $a = $m.Value
    try {
      $titleHtml = [string](Get-SgField $a 'field-display-title')
      $lm = [regex]::Match($titleHtml, '<a\s[^>]*href="([^"]+)"[^>]*>(.*?)</a>', 'Singleline')
      $dateHtml = [string](Get-SgField $a 'field-date')
      $timeTag = [regex]::Match($dateHtml, '<time\b[^>]*>').Value
      $ticketHtml = [string](Get-SgField $a 'field-santu-url')
      $img = [regex]::Match($a, '<img\b[^>]*>').Value
      $title = if ($lm.Success) { Get-CleanText $lm.Groups[2].Value } else { Get-CleanText $titleHtml }
      $href = if ($lm.Success) { $lm.Groups[1].Value } else { Get-Attr $a 'about' }
      [pscustomobject]@{
        Title     = $title
        Url       = ConvertTo-SgUrl $href
        DateText  = Get-CleanText $dateHtml
        DateIso   = Get-Attr $timeTag 'datetime'
        Series    = Get-CleanText (Get-SgField $a 'field-serie')
        Speaker   = Get-CleanText (Get-SgField $a 'field-speaker')
        Language  = Get-CleanText (Get-SgField $a 'field-speaker-language')
        Summary   = Get-CleanText (Get-SgField $a 'body')
        Image     = ConvertTo-SgUrl (Get-Attr $img 'src')
        TicketUrl = ConvertTo-SgUrl (Get-Attr ([regex]::Match($ticketHtml, '<a\b[^>]*>').Value) 'href')
      }
    }
    catch { Write-SourceLog "Teaser overgeslagen: $($_.Exception.Message)" }
  }
}

function Get-SgDetail([string]$Url) {
  $html = Invoke-Fetch -Url $Url
  $i = $html.IndexOf('node--view-mode-full')
  if ($i -lt 0) { $i = 0 }
  $j = $html.IndexOf('</article>', $i)
  $art = if ($j -gt $i) { $html.Substring($i, $j - $i) } else { $html.Substring($i) }
  $addrHtml = [string](Get-SgField $art 'field-address')
  $info = [regex]::Match($art, 'class="time-location-and-tickets".*?(?=class="detailed-description"|$)', 'Singleline').Value
  $ticketHtml = [string](Get-SgField $art 'field-santu-url')
  [pscustomobject]@{
    TimeText  = Get-CleanText (Get-SgField $art 'field-event-time')
    Venue     = Get-CleanText ([regex]::Match($addrHtml, 'class="organization"[^>]*>(.*?)</span>', 'Singleline').Groups[1].Value)
    Street    = Get-CleanText ([regex]::Match($addrHtml, 'class="address-line1"[^>]*>(.*?)</span>', 'Singleline').Groups[1].Value)
    City      = Get-CleanText ([regex]::Match($addrHtml, 'class="locality"[^>]*>(.*?)</span>', 'Singleline').Groups[1].Value)
    Tickets   = Get-CleanText (Get-SgField $art 'field-tickets')
    Body      = Get-CleanText (Get-SgField $art 'body')
    InfoText  = ConvertTo-PlainText $info
    TicketUrl = ConvertTo-SgUrl (Get-Attr ([regex]::Match($ticketHtml, '<a\b[^>]*>').Value) 'href')
  }
}

function Get-SgExternalTicket([string]$Url, [datetime]$Day) {
  # Beschikbaarheid en prijs uit de JSON-LD van een andere ticketsite (bijv. forum.nl). Geen tekst-gok:
  # sjabloonteksten als 'wachtlijst' staan daar op elke pagina.
  try {
    $html = Invoke-Fetch -Url $Url -AllowHttpError
    if ($script:LastStatus -ge 400) { return $null }
    $evs = @(Get-JsonLdEvents $html)
    if (-not $evs.Count) { return $null }
    $pick = $null
    foreach ($e in $evs) {
      $s = ConvertFrom-IsoDate ([string](Get-Prop $e 'startDate'))
      if ($s -and $s.Date -eq $Day.Date) { $pick = $e; break }
    }
    if (-not $pick) { $pick = $evs[0] }
    return [pscustomobject]@{ Availability = (Get-SchemaAvailability $pick); Price = (Get-SchemaPrice $pick) }
  }
  catch { Write-SourceLog "Ticketpagina niet leesbaar ($Url): $($_.Exception.Message)"; return $null }
}

function Get-SgTimes([string]$Text) {
  $ts = @()
  foreach ($m in [regex]::Matches([string]$Text, '(?<!\d)([01]?\d|2[0-3])[:.]([0-5]\d)(?!\d)')) {
    $ts += (New-Object TimeSpan([int]$m.Groups[1].Value, [int]$m.Groups[2].Value, 0))
  }
  return , $ts
}

function Get-SourceEvents {
  param([datetime]$From, [datetime]$To)

  $stager = Get-SgStagerMap
  $usedStager = @{}

  # --- programmalijst (oplopend op datum), pagina's tot voorbij het bereik ---
  $items = [System.Collections.Generic.List[object]]::new()
  $listingOk = $false
  $listErr = $null
  for ($page = 0; $page -lt 8; $page++) {
    $url = if ($page -eq 0) { "$($script:SgBase)/nl/programma" } else { "$($script:SgBase)/nl/programma?page=$page" }
    try { $html = Invoke-Fetch -Url $url }
    catch { $listErr = $_.Exception.Message; break }
    if ($html -notmatch 'view-id-programme') { $listErr = "Onverwachte pagina: $url"; break }
    $listingOk = $true
    $pageItems = @(Get-SgListItems $html)
    foreach ($it in $pageItems) { $items.Add($it) }
    $last = $null
    if ($pageItems.Count) {
      $lt = $pageItems[$pageItems.Count - 1]
      $last = ConvertFrom-DutchDate $lt.DateText
    }
    if ($html -notmatch 'pager__item--next') { break }
    if ($last -and $last -ge $To) { break }
  }
  if (-not $listingOk) {
    if ($stager.Count -eq 0) { throw "Programma van sggroningen.nl niet leesbaar en Stager leeg: $listErr" }
    Write-SourceLog "Programmalijst niet leesbaar ($listErr); alleen Stager gebruikt"
  }
  Write-SourceLog ('Programmalijst: {0} avonden' -f $items.Count)

  foreach ($it in $items) {
    try {
      $day = ConvertFrom-DutchDate $it.DateText
      if (-not $day -and $it.DateIso) { $iso = ConvertFrom-IsoDate $it.DateIso; if ($iso) { $day = $iso.Date } }
      if (-not $day) { Write-SourceLog "Geen datum: $($it.Title)"; continue }
      $day = $day.Date
      if ($day -ge $To -or $day -lt $From.Date) { continue }

      $det = $null
      if ($it.Url) {
        try { $det = Get-SgDetail $it.Url } catch { Write-SourceLog "Detailpagina mislukt ($($it.Url)): $($_.Exception.Message)" }
      }
      $ticketUrl = $it.TicketUrl
      if (-not $ticketUrl -and $det -and $det.TicketUrl) { $ticketUrl = $det.TicketUrl }
      $sid = Get-SgStagerId $ticketUrl
      $node = $null
      if ($sid -and $stager.ContainsKey($sid)) { $node = $stager[$sid]; $usedStager[$sid] = $true }

      # tijden: Stager (met tijdzone) > detailpagina > lijst
      $start = $null; $end = $null
      if ($node) {
        $start = ConvertFrom-IsoDate ([string](Get-Prop $node 'startDate'))
        $endText = [string](Get-Prop $node 'endDate')
        if ($endText) { $end = ConvertFrom-IsoDate $endText }
        if ($start -and $start.Date -ne $day) { $start = $null; $end = $null }
      }
      if (-not $start -and $det -and $det.TimeText) {
        $ts = Get-SgTimes $det.TimeText
        if ($ts.Count -ge 1) { $start = $day.Add($ts[0]) }
        if ($ts.Count -ge 2) { $end = $day.Add($ts[1]); if ($end -le $start) { $end = $end.AddDays(1) } }
      }
      if (-not $start -and $it.DateIso) {
        $iso = ConvertFrom-IsoDate $it.DateIso
        if ($iso -and $iso.Date -eq $day) { $start = $iso }
      }
      if (-not $start) { $start = $day.AddHours(20); Write-SourceLog "Geen tijd gevonden, 20:00 aangenomen: $($it.Title)" }
      if (-not (Test-InRange -Start $start -End $end -From $From -To $To)) { continue }

      # locatie: Stager (altijd Nederlandse zaalnaam) > detailpagina
      $venue = $null; $address = $null
      if ($node) {
        $loc = @(Get-Prop $node 'location')[0]
        $venue = Get-CleanText ([string](Get-Prop $loc 'name'))
        $street = Get-CleanText ([string](Get-PropPath $loc 'address.streetAddress'))
        $city = Get-CleanText ([string](Get-PropPath $loc 'address.addressLocality'))
        if ($street) { $address = $street; if ($city) { $address += ', ' + $city } }
      }
      if (-not $venue -and $det -and $det.Venue) { $venue = $det.Venue }
      if (-not $address -and $det -and $det.Street) { $address = $det.Street; if ($det.City) { $address += ', ' + $det.City } }
      if ($venue) { $venue = $venue -replace '(?i)^Academy Building', 'Academiegebouw' }
      if (-not $venue) { $venue = 'Studium Generale Groningen' }

      # beschikbaarheid
      $avail = 'unknown'; $note = $null; $price = $null
      $tickets = if ($det) { $det.Tickets } else { $null }
      if ($node) {
        $st = Get-SgStagerStatus $node
        $avail = $st[0]; $note = $st[1]
        $price = Get-SgPrice $tickets $node
      }
      elseif ($ticketUrl -and $ticketUrl -notmatch '(?i)^https?://(www\.)?sggroningen\.nl') {
        $ext = Get-SgExternalTicket $ticketUrl $day
        if ($ext -and $ext.Availability) { $avail = $ext.Availability }
        $price = Get-SgPrice $tickets $null
        if (-not $price -and $ext) { $price = $ext.Price }
        if ($avail -eq 'unknown') { $note = 'Kaarten via ' + ([Uri]$ticketUrl).Host }
      }
      else {
        $price = Get-SgPrice $tickets $null
        $txt = (@($tickets, $(if ($det) { $det.InfoText } else { '' })) -join ' ')
        $a = Get-AvailabilityFromText $txt
        if ($a) { $avail = $a }
        elseif ($price -eq 'Gratis') { $avail = 'walkin'; $note = 'Gratis, geen kaartje nodig' }
        elseif (-not $ticketUrl) { $note = 'Nog geen kaartverkoop gevonden' }
      }
      $titleCheck = Get-AvailabilityFromText $it.Title
      if ($titleCheck -eq 'cancelled' -or $titleCheck -eq 'soldout') { $avail = $titleCheck }

      # categorie
      $all = "$($it.Series) $($it.Title)"
      $cat = 'lezing'; $sub = 'Lezing'
      if ($all -match '(?i)kenniscaf|\bdebat') { $sub = 'Debat' }
      elseif ($all -match '(?i)nacht van') { $sub = 'Lezingenavond' }
      elseif ($all -match '(?i)\bfilm') { $cat = 'film'; $sub = 'Film met inleiding' }
      if ($it.Language -match '(?i)english|engels') { $sub += ' (Engels)' }
      if ($it.Series) { $sub += ' - serie ' + $it.Series }

      $desc = $it.Summary
      if (-not $desc -and $det) { $desc = $det.Body }
      if ($it.Speaker) { $desc = ('Met ' + $it.Speaker.TrimEnd('.') + '. ' + $desc).Trim() }

      $imgUrl = $it.Image
      if (-not $imgUrl -and $node) { $imgUrl = Get-SchemaImage $node }

      New-Event -Title $it.Title -Start $start -End $end -Venue $venue -Address $address -Category $cat -Subcategory $sub `
        -Price $price -Availability $avail -AvailabilityNote $note -Url $it.Url -TicketUrl $ticketUrl -Image $imgUrl -Description $desc
    }
    catch { Write-SourceLog "Item overgeslagen ($($it.Title)): $($_.Exception.Message)" }
  }

  # --- Stager-avonden die niet (meer) op de SG-site staan ---
  foreach ($sid in @($stager.Keys)) {
    if ($usedStager.ContainsKey($sid)) { continue }
    try {
      $node = $stager[$sid]
      $start = ConvertFrom-IsoDate ([string](Get-Prop $node 'startDate'))
      if (-not $start) { continue }
      $endText = [string](Get-Prop $node 'endDate')
      $end = if ($endText) { ConvertFrom-IsoDate $endText } else { $null }
      if (-not (Test-InRange -Start $start -End $end -From $From -To $To)) { continue }
      # staat hij wel in de lijst, maar met een andere ticketlink? dan niet dubbel
      $name = Get-CleanText ([string](Get-Prop $node 'name'))
      $dupe = $false
      foreach ($it in $items) { if ($it.Title -and $name -like ('*' + $it.Title + '*')) { $dupe = $true; break } }
      if ($dupe) { continue }
      $st = Get-SgStagerStatus $node
      $ev = ConvertFrom-SchemaEvent -Node $node -Category 'lezing' -BaseUrl $script:SgStagerShop -Availability $st[0]
      if (-not $ev) { continue }
      $ev.title = ($ev.title -replace '\s*\|\s*', ': ')
      $ev | Add-Member -NotePropertyName subcategory -NotePropertyValue 'Lezing' -Force
      $p = Get-SgPrice $null $node
      if ($p) { $ev | Add-Member -NotePropertyName price -NotePropertyValue $p -Force }
      if ($st[1]) { $ev | Add-Member -NotePropertyName availabilityNote -NotePropertyValue $st[1] -Force }
      $ev
    }
    catch { Write-SourceLog "Stager-item overgeslagen ($sid): $($_.Exception.Message)" }
  }
}
