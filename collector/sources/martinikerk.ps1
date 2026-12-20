# sources/martinikerk.ps1 - Martinikerk (Martinikerkhof 3): concerten en bijzondere vieringen.
# Agenda via WP Event Manager: /em-ajax/get_listings/ (titel, datum/tijd, locatie). Per evenement in het bereik
# de detailpagina (JSON-LD Event + aanmeld-/ticketlink) en daarna de ticketlink zelf voor de beschikbaarheid:
#  - Fever (Candlelight): ingebedde sessiedata per tijdslot (has_available_tickets / last_tickets)
#  - TrueTickets: blok "Uitverkocht" of bestelformulier; GO-tickets/nowonlinetickets: tekst "uitverkocht"
#  - WooCommerce-producten (voorraad per variant), JSON-LD offers.availability
#  - organisatorpagina's: tekst rond de datum, links met de datum erin (1 niveau diep), bestelformulieren,
#    "vrije entree"-teksten.
# Gewone kerkdiensten worden overgeslagen; kerstavond/kerstnacht/carols e.d. staan erin als walkin.
$Source = @{ Id = 'martinikerk'; Name = 'Martinikerk'; Url = 'https://martinikerk.nl/verhuur/agenda/'; Priority = 10 }

$script:MkBase = 'https://martinikerk.nl'
$script:MkAddress = 'Martinikerkhof 3'
$script:MkFreePattern = '(?i)vrije entree|entree vrij|toegang vrij|vrij toegankelijk|gratis toegang|toegang is gratis|gratis entree|entree (is )?gratis|vrije toegang|komen luisteren|deurcollecte|collecte bij de uitgang|free entrance|free admission|geen kaartje nodig|zonder kaartje'
$script:MkPlatformPattern = 'nowonlinetickets|go-tickets|ticketkantoor|eventix|yourticketprovider|ticketmaster|eventbrite|tickettailor|weeztix|podiumnederland|ticketscript|kaartverkoop|uitbureau|ticketing|tickets\.'
$script:MkMonths = @('', 'januari', 'februari', 'maart', 'april', 'mei', 'juni', 'juli', 'augustus', 'september', 'oktober', 'november', 'december')

function New-MkStatus([string]$Availability, [string]$Note, $Price, [string]$TicketUrl) {
  return [pscustomobject]@{ Availability = $Availability; Note = $Note; Price = $Price; TicketUrl = $TicketUrl }
}

function Get-MkFeverStatus([string]$Html, [datetime]$Start, [string]$Url) {
  # Fever-pagina: per tijdslot en zone available_tickets / has_available_tickets / last_tickets / price.
  $rx = '"starts_at_iso":"([^"]+)"[^{}]*?"available_tickets":(\d+),"has_available_tickets":(true|false),"last_tickets":(true|false)[^{}]*?"price":([\d.]+)'
  $slots = @{}
  foreach ($m in [regex]::Matches($Html, $rx)) {
    $s = ConvertFrom-IsoDate $m.Groups[1].Value
    if (-not $s) { continue }
    $k = $s.ToString('yyyyMMddHHmm')
    if (-not $slots.ContainsKey($k)) { $slots[$k] = [pscustomobject]@{ Start = $s; Open = 0; Last = 0; Low = $null } }
    $x = $slots[$k]
    if ($m.Groups[3].Value -eq 'true' -and [int]$m.Groups[2].Value -gt 0) {
      $x.Open++
      if ($m.Groups[4].Value -eq 'true') { $x.Last++ }
      $p = [double]::Parse($m.Groups[5].Value, $script:Inv)
      if ($null -eq $x.Low -or $p -lt $x.Low) { $x.Low = $p }
    }
  }
  if ($slots.Count -eq 0) { return $null }
  $best = $null
  foreach ($x in $slots.Values) {
    if ($x.Start.Date -ne $Start.Date) { continue }
    $diff = [math]::Abs(($x.Start - $Start).TotalMinutes)
    if ($diff -le 30 -and ($null -eq $best -or $diff -lt [math]::Abs(($best.Start - $Start).TotalMinutes))) { $best = $x }
  }
  if (-not $best) {
    $sameDay = @($slots.Values | Where-Object { $_.Start.Date -eq $Start.Date })
    if ($sameDay.Count) { return (New-MkStatus 'soldout' 'Tijdslot niet meer te boeken' $null $Url) }
    return $null
  }
  $price = $null
  if ($best.Low) { $price = 'vanaf ' + (Format-Price $best.Low) }
  if ($best.Open -eq 0) { return (New-MkStatus 'soldout' $null $null $Url) }
  if ($best.Last -eq $best.Open) { return (New-MkStatus 'limited' 'Laatste kaarten' $price $Url) }
  return (New-MkStatus 'available' $null $price $Url)
}

function Get-MkTicketStatus([string]$Url, [datetime]$Start, [int]$Depth = 0) {
  # Beschikbaarheid van een ticket-/organisatorpagina. Geeft New-MkStatus-object of $null (geen signaal).
  if (-not $Url -or $Url -notmatch '^https?://') { return $null }
  if ($Url -match '(?i)youtube\.com|youtu\.be|facebook\.com|instagram\.com|maps\.google|mail\.google|gmail\.com|outlook\.(live|office)\.com|^mailto:|wa\.me|whatsapp|linkedin\.com|tiktok\.com|twitter\.com|//x\.com') { return $null }
  $html = Invoke-Fetch -Url $Url -AllowHttpError
  if ($script:LastStatus -ge 400 -or -not $html) { Write-SourceLog "Ticketpagina niet bereikbaar (HTTP $($script:LastStatus)): $Url"; return $null }
  $hostName = ([Uri]$Url).Host.ToLowerInvariant()

  if ($hostName -match 'feverup\.com') { return (Get-MkFeverStatus $html $Start $Url) }

  if ($hostName -match 'truetickets\.nl') {
    if ($html -match 'key="soldout"' -or $html -match '(?i)key="waiting_?list"') { return (New-MkStatus 'soldout' $null $null $Url) }
    if ($html -match 'id="orderform"') {
      $ps = @([regex]::Matches($html, 'class="p_price">([\d.,]+)<') | ForEach-Object { ConvertTo-Number $_.Groups[1].Value } | Where-Object { $_ -gt 0 })
      $price = $null
      if ($ps.Count) { $price = Format-Price ($ps | Measure-Object -Minimum).Minimum ($ps | Measure-Object -Maximum).Maximum }
      return (New-MkStatus 'available' $null $price $Url)
    }
  }

  # WooCommerce (kaartverkoop via webshop van de organisator)
  $wv = [regex]::Match($html, 'data-product_variations="([^"]*)"')
  if ($wv.Success -and $wv.Groups[1].Value -ne 'false') {
    try {
      $vars = @(ConvertFrom-JsonSafe ([System.Net.WebUtility]::HtmlDecode($wv.Groups[1].Value)))
      $inStock = @($vars | Where-Object { [bool](Get-Prop $_ 'is_in_stock') })
      $prices = @($vars | ForEach-Object { ConvertTo-Number (Get-Prop $_ 'display_price') } | Where-Object { $_ -gt 0 })
      $price = $null
      if ($prices.Count) { $price = Format-Price ($prices | Measure-Object -Minimum).Minimum ($prices | Measure-Object -Maximum).Maximum }
      if ($vars.Count -and $inStock.Count -eq 0) { return (New-MkStatus 'soldout' $null $price $Url) }
      if ($inStock.Count) {
        $q = @($inStock | ForEach-Object { Get-Prop $_ 'max_qty' } | Where-Object { $_ -is [int] -or $_ -is [long] -or $_ -is [double] })
        if ($q.Count -and ($q | Measure-Object -Maximum).Maximum -le 20) { return (New-MkStatus 'limited' 'Laatste kaarten' $price $Url) }
        return (New-MkStatus 'available' $null $price $Url)
      }
    }
    catch { Write-SourceLog "WooCommerce-varianten niet leesbaar: $Url" }
  }
  if ($html -match 'class="stock out-of-stock"') { return (New-MkStatus 'soldout' $null $null $Url) }
  if ($html -match 'class="stock in-stock"' -and $html -match 'single_add_to_cart_button') { return (New-MkStatus 'available' $null $null $Url) }

  # JSON-LD (Event van dezelfde dag, of Product)
  foreach ($n in @(Get-JsonLd $html)) {
    $types = (@(Get-Prop $n '@type') | ForEach-Object { [string]$_ }) -join ' '
    if ($types -notmatch 'Event|Product') { continue }
    if ($types -match 'Event') {
      $sd = ConvertFrom-IsoDate ([string](Get-Prop $n 'startDate'))
      if ($sd -and $sd.Date -ne $Start.Date) { continue }
    }
    $a = Get-SchemaAvailability $n
    if ($a) { return (New-MkStatus $a $null (Get-SchemaPrice $n) $Url) }
  }

  $text = ConvertTo-PlainText $html
  if ($hostName -match $script:MkPlatformPattern -or $Depth -ge 1) {
    $a = Get-AvailabilityFromText $text
    if ($a -eq 'walkin' -and $text -match '\d+[,.]\d{2}') { $a = $null }
    if ($a) { return (New-MkStatus $a $null $null $Url) }
    if ($text -match '(?i)in winkelwagen|winkelmand|aantal|kies (je|uw) (tickets|kaarten)|afrekenen|naar betalen|bestellen') { return (New-MkStatus 'available' $null $null $Url) }
    return $null
  }

  # Organisatorpagina: tekst direct na de datum van dit concert.
  $day = $Start.Day; $mon = $Start.Month
  $datePat = '(?i)\b' + $day + '\s+' + $script:MkMonths[$mon] + '\b|\b0?' + $day + '[-/.]0?' + $mon + '\b'
  foreach ($dm in [regex]::Matches($text, $datePat)) {
    $snip = $text.Substring($dm.Index, [Math]::Min(150, $text.Length - $dm.Index))
    if ($snip -match '(?i)geannuleerd|afgelast|gaat niet door') { return (New-MkStatus 'cancelled' $null $null $Url) }
    if ($snip -match '(?i)uitverkocht|sold ?out|volgeboekt|wachtlijst') { return (New-MkStatus 'soldout' $null $null $Url) }
  }
  # Links met de datum erin (bijv. ticketpagina per concert) een niveau dieper volgen.
  if ($Depth -eq 0) {
    $slug = '' + $day + '-' + $script:MkMonths[$mon]
    $cands = @(@(Get-Links -Html $html -BaseUrl $Url) | Where-Object { $_.Url -and $_.Url -ne $Url -and ($_.Url -match ('(?i)' + $slug) -or $_.Text -match ('(?i)\b' + $day + '\s+' + $script:MkMonths[$mon])) })
    $pref = @($cands | Where-Object { $_.Url -match '(?i)groningen' -or $_.Text -match '(?i)groningen' })
    if ($pref.Count) { $cands = $pref }
    foreach ($l in @($cands | Select-Object -First 2)) {
      try {
        $r = Get-MkTicketStatus -Url $l.Url -Start $Start -Depth 1
        if ($r) {
          # prijs van een van de kaartsoorten: als "vanaf" tonen; boeken via de overzichtspagina
          if ($r.Price -and $r.Price -notmatch '^vanaf') { $r.Price = 'vanaf ' + (($r.Price -split ' ' + [char]0x2013 + ' ')[0]) }
          $r.TicketUrl = $Url
          return $r
        }
      }
      catch { Write-SourceLog "Doorlink mislukt: $($l.Url)" }
    }
  }
  if ($text -match '(?i)naar betalen|betaal met ideal|in winkelwagen|tickets? (kopen|bestellen|reserveren)|kaarten (kopen|bestellen|reserveren)|bestel (nu|je|uw)') { return (New-MkStatus 'available' $null $null $Url) }
  if ($text -match $script:MkFreePattern -and $text -notmatch '(?i)entree\s*:?\s*\S?\s*\d') { return (New-MkStatus 'walkin' 'Vrije toegang' $null $null) }
  return $null
}

function Get-MkListingItems([string]$Html) {
  $rx = '<div class="event_listing post-(\d+)[^"]*">\s*<a href="([^"]+)".*?wpem-heading-text">(.*?)</h3>.*?wpem-event-date-time-text">(.*?)</span>.*?wpem-event-location-text">(.*?)</span>'
  foreach ($m in [regex]::Matches($Html, $rx, 'Singleline')) {
    $dt = Get-CleanText $m.Groups[4].Value
    $dm = [regex]::Match($dt, '(\d{2})-(\d{2})-(\d{4})(?:\s*@\s*(\d{1,2}):(\d{2})(?:\s*-\s*(\d{1,2}):(\d{2}))?)?')
    if (-not $dm.Success) { continue }
    $date = New-Object DateTime([int]$dm.Groups[3].Value, [int]$dm.Groups[2].Value, [int]$dm.Groups[1].Value)
    $start = $date; $end = $null
    if ($dm.Groups[4].Success) { $start = $date.AddHours([int]$dm.Groups[4].Value).AddMinutes([int]$dm.Groups[5].Value) }
    if ($dm.Groups[6].Success) {
      $end = $date.AddHours([int]$dm.Groups[6].Value).AddMinutes([int]$dm.Groups[7].Value)
      if ($end -le $start) { $end = $end.AddDays(1) }
    }
    [pscustomobject]@{
      PostId   = $m.Groups[1].Value
      Url      = $m.Groups[2].Value
      Title    = Get-CleanText $m.Groups[3].Value
      Start    = $start
      End      = $end
      Location = Get-CleanText $m.Groups[5].Value
    }
  }
}

function Get-SourceEvents {
  param([datetime]$From, [datetime]$To)

  $items = [System.Collections.Generic.List[object]]::new()
  $page = 1
  $total = 0
  while ($page -le 4) {
    $j = Invoke-FetchJson -Url ($script:MkBase + '/em-ajax/get_listings/?per_page=30&orderby=event_start_date&order=ASC&page=' + $page + '&show_pagination=true')
    $html = [string](Get-Prop $j 'html')
    $new = @(Get-MkListingItems $html)
    $total += $new.Count
    foreach ($x in $new) { $items.Add($x) }
    $maxPages = [int](Get-Prop $j 'max_num_pages')
    if ($new.Count -eq 0 -or $page -ge $maxPages) { break }
    if (@($new | Where-Object { $_.Start -ge $To }).Count) { break }
    $page++
  }
  if ($total -eq 0) { throw 'Martinikerk: geen evenementen in de agenda (em-ajax) gevonden' }

  $seen = @{}
  foreach ($it in $items) {
    try {
      if ($seen.ContainsKey($it.PostId)) { continue }
      $seen[$it.PostId] = $true
      if (-not (Test-InRange -Start $it.Start -End $it.End -From $From -To $To)) { continue }

      $title = $it.Title
      $isService = $title -match '(?i)dienst|viering|eredienst|vesper|mis\b'
      $notable = $title -match '(?i)kerstavond|kerstnacht|carol|lessons|samenzang|zangdienst|nachtmis|evensong'
      if ($isService -and -not $notable) { continue }

      # Detailpagina: JSON-LD Event (beschrijving, afbeelding) en aanmeld-/ticketlink.
      $detail = Invoke-Fetch -Url $it.Url
      $node = @(Get-JsonLdEvents $detail | Select-Object -First 1)
      $desc = $null; $img = $null
      if ($node.Count) {
        $desc = Get-CleanText ([string](Get-Prop $node[0] 'description'))
        $img = Get-SchemaImage $node[0]
      }
      $reg = [regex]::Match($detail, 'registration_details[^>]*>(.*?)</div>', 'Singleline').Groups[1].Value
      $regLink = $null
      $lm = [regex]::Match($reg, '<a\s[^>]*href="(https?://[^"]+)"')
      if ($lm.Success) { $regLink = [System.Net.WebUtility]::HtmlDecode($lm.Groups[1].Value) }
      # "aanmelden per mail" (Gmail/Outlook-opstellink) is geen ticketpagina: niet volgen en niet als ticketlink tonen
      if ($regLink -and $regLink -match '(?i)mail\.google|gmail\.com|outlook\.(live|office)\.com|^mailto:') { $regLink = $null }

      $cat = 'muziek'; $sub = 'Concert'
      $klassiek = '(?i)messiah|bach|h(a|\xE4)endel|passion|requiem|vivaldi|mozart|pergolesi|stabat|oratori'
      if ($isService) { $cat = 'overig'; $sub = 'Kerstviering' }
      elseif ($title -match '(?i)candlelight') { $sub = 'Klassiek bij kaarslicht' }
      elseif ($title -match '(?i)orgel') { $sub = 'Orgel' }
      elseif ($title -match $klassiek) { $sub = 'Klassiek' }
      elseif ($title -match '(?i)koor|choir|zingen|carol|zang|vocaal') { $sub = 'Koor' }
      elseif ($title -match '(?i)brass') { $sub = 'Brassband' }
      elseif ($desc -match $klassiek) { $sub = 'Klassiek' }
      elseif ($desc -match '(?i)koor|choir|carol') { $sub = 'Koor' }
      elseif ($desc -match '(?i)orgelconcert|organist') { $sub = 'Orgel' }
      if ($title -match '(?i)lezing') { $cat = 'lezing'; $sub = 'Lezing' }

      $avail = 'unknown'; $note = $null; $price = $null; $ticketUrl = $null
      if ($regLink) {
        $ticketUrl = $regLink
        try {
          $st = Get-MkTicketStatus -Url $regLink -Start $it.Start
          if ($st) {
            $avail = $st.Availability; $note = $st.Note
            if ($st.Price) { $price = $st.Price }
            if ($avail -eq 'walkin') { $ticketUrl = $null }
          }
          else { $note = 'Beschikbaarheid niet te zien; check de site' }
        }
        catch { Write-SourceLog "Ticketcontrole '$title' mislukt: $($_.Exception.Message)"; $note = 'Beschikbaarheid niet te zien; check de site' }
      }
      elseif ($isService) { $avail = 'walkin'; $note = 'Vrije toegang'; $price = 'Gratis' }
      else {
        # Zonder link: "dan is de toegang vrij of kunt u tickets aan de deur kopen"
        $avail = 'walkin'; $note = 'Toegang vrij of kaarten aan de deur'
      }

      $venue = 'Martinikerk'
      New-Event -Title $title -Start $it.Start -End $it.End -Venue $venue -Address $script:MkAddress `
        -Category $cat -Subcategory $sub -Price $price -Availability $avail -AvailabilityNote $note `
        -Url $it.Url -TicketUrl $ticketUrl -Image $img -Description $desc
    }
    catch { Write-SourceLog "Martinikerk-item '$($it.Title)' overgeslagen: $($_.Exception.Message)" }
  }
}
