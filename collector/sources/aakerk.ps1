# sources/aakerk.ps1 - Der Aa-kerk / Akerk (Akerkhof 2): concerten en evenementen + de doorlopende openstelling.
# Agenda via de JSON-feed van de site: https://akerk.nl/events.json?page=N (titel, datum, tijdtekst, soorten,
# knop met link naar de organisator). Per evenement in het bereik: de Akerk-detailpagina (beschrijving, prijzen,
# "uitverkocht"/"vrije toegang") en de ticketlink van de organisator (Fever, TrueTickets, GO-tickets,
# WooCommerce, JSON-LD offers, organisatorpagina's met de datum). Openstelling/tentoonstelling uit
# exhibitions.json, als dagitem op elke dag dat de kerk open is (openingstijden uit de voettekst).
$Source = @{ Id = 'aakerk'; Name = 'Der Aa-kerk (Akerk)'; Url = 'https://akerk.nl/agenda'; Priority = 10 }

$script:AkBase = 'https://akerk.nl'
$script:AkAddress = 'Akerkhof 2'
$script:AkVenue = 'Akerk (Der Aa-kerk)'
$script:AkFreePattern = '(?i)vrije entree|entree vrij|toegang vrij|vrij toegankelijk|gratis toegang|toegang is gratis|gratis entree|entree (is )?gratis|vrije toegang|komen luisteren|deurcollecte|collecte bij de uitgang|free entrance|free admission|geen kaartje nodig|zonder kaartje'
$script:AkPlatformPattern = 'nowonlinetickets|go-tickets|ticketkantoor|eventix|yourticketprovider|ticketmaster|eventbrite|tickettailor|weeztix|podiumnederland|ticketscript|kaartverkoop|uitbureau|ticketing|tickets\.'
$script:AkMonths = @('', 'januari', 'februari', 'maart', 'april', 'mei', 'juni', 'juli', 'augustus', 'september', 'oktober', 'november', 'december')

function New-AkStatus([string]$Availability, [string]$Note, $Price, [string]$TicketUrl) {
  return [pscustomobject]@{ Availability = $Availability; Note = $Note; Price = $Price; TicketUrl = $TicketUrl }
}

function Get-AkFeverStatus([string]$Html, [datetime]$Start, [string]$Url) {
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
    if (@($slots.Values | Where-Object { $_.Start.Date -eq $Start.Date }).Count) { return (New-AkStatus 'soldout' 'Tijdslot niet meer te boeken' $null $Url) }
    return $null
  }
  $price = $null
  if ($best.Low) { $price = 'vanaf ' + (Format-Price $best.Low) }
  if ($best.Open -eq 0) { return (New-AkStatus 'soldout' $null $null $Url) }
  if ($best.Last -eq $best.Open) { return (New-AkStatus 'limited' 'Laatste kaarten' $price $Url) }
  return (New-AkStatus 'available' $null $price $Url)
}

function Get-AkTicketStatus([string]$Url, [datetime]$Start, [int]$Depth = 0) {
  # Beschikbaarheid van een ticket-/organisatorpagina; $null als er geen signaal is.
  if (-not $Url -or $Url -notmatch '^https?://') { return $null }
  if ($Url -match '(?i)youtube\.com|youtu\.be|facebook\.com|instagram\.com|maps\.google|mail\.google|gmail\.com|outlook\.(live|office)\.com|^mailto:|wa\.me|whatsapp|linkedin\.com|tiktok\.com|twitter\.com|//x\.com') { return $null }
  $html = Invoke-Fetch -Url $Url -AllowHttpError
  if ($script:LastStatus -ge 400 -or -not $html) { Write-SourceLog "Ticketpagina niet bereikbaar (HTTP $($script:LastStatus)): $Url"; return $null }
  $hostName = ([Uri]$Url).Host.ToLowerInvariant()
  if ($html -match '(?i)<title>\s*(Bot Verification|Just a moment|Attention Required)|Verifying that you are not a robot|lsrecaptcha|/cdn-cgi/challenge-platform') {
    # Botcontrole: niet omzeilen; wel de ticketlink doorgeven.
    Write-SourceLog "Botcontrole op $Url (niet omzeild)"
    return (New-AkStatus 'unknown' ('Kaartverkoop via ' + $hostName + '; beschikbaarheid niet te controleren') $null $Url)
  }

  if ($hostName -match 'feverup\.com') { return (Get-AkFeverStatus $html $Start $Url) }
  if ($hostName -match 'truetickets\.nl') {
    if ($html -match 'key="soldout"' -or $html -match '(?i)key="waiting_?list"') { return (New-AkStatus 'soldout' $null $null $Url) }
    if ($html -match 'id="orderform"') {
      $ps = @([regex]::Matches($html, 'class="p_price">([\d.,]+)<') | ForEach-Object { ConvertTo-Number $_.Groups[1].Value } | Where-Object { $_ -gt 0 })
      $price = $null
      if ($ps.Count) { $price = Format-Price ($ps | Measure-Object -Minimum).Minimum ($ps | Measure-Object -Maximum).Maximum }
      return (New-AkStatus 'available' $null $price $Url)
    }
  }

  $wv = [regex]::Match($html, 'data-product_variations="([^"]*)"')
  if ($wv.Success -and $wv.Groups[1].Value -ne 'false') {
    try {
      $vars = @(ConvertFrom-JsonSafe ([System.Net.WebUtility]::HtmlDecode($wv.Groups[1].Value)))
      $inStock = @($vars | Where-Object { [bool](Get-Prop $_ 'is_in_stock') })
      $prices = @($vars | ForEach-Object { ConvertTo-Number (Get-Prop $_ 'display_price') } | Where-Object { $_ -gt 0 })
      $price = $null
      if ($prices.Count) { $price = Format-Price ($prices | Measure-Object -Minimum).Minimum ($prices | Measure-Object -Maximum).Maximum }
      if ($vars.Count -and $inStock.Count -eq 0) { return (New-AkStatus 'soldout' $null $price $Url) }
      if ($inStock.Count) {
        $q = @($inStock | ForEach-Object { Get-Prop $_ 'max_qty' } | Where-Object { $_ -is [int] -or $_ -is [long] -or $_ -is [double] })
        if ($q.Count -and ($q | Measure-Object -Maximum).Maximum -le 20) { return (New-AkStatus 'limited' 'Laatste kaarten' $price $Url) }
        return (New-AkStatus 'available' $null $price $Url)
      }
    }
    catch { Write-SourceLog "WooCommerce-varianten niet leesbaar: $Url" }
  }
  if ($html -match 'class="stock out-of-stock"') { return (New-AkStatus 'soldout' $null $null $Url) }
  if ($html -match 'class="stock in-stock"' -and $html -match 'single_add_to_cart_button') { return (New-AkStatus 'available' $null $null $Url) }

  foreach ($n in @(Get-JsonLd $html)) {
    $types = (@(Get-Prop $n '@type') | ForEach-Object { [string]$_ }) -join ' '
    if ($types -notmatch 'Event|Product') { continue }
    if ($types -match 'Event') {
      $sd = ConvertFrom-IsoDate ([string](Get-Prop $n 'startDate'))
      if ($sd -and $sd.Date -ne $Start.Date) { continue }
    }
    $a = Get-SchemaAvailability $n
    if ($a) { return (New-AkStatus $a $null (Get-SchemaPrice $n) $Url) }
  }

  $text = ConvertTo-PlainText $html
  if ($hostName -match $script:AkPlatformPattern -or $Depth -ge 1) {
    $a = Get-AvailabilityFromText $text
    if ($a -eq 'walkin' -and $text -match '\d+[,.]\d{2}') { $a = $null }
    $pp = Get-AkPrice $text
    if ($a) { return (New-AkStatus $a $null $pp $Url) }
    if ($text -match '(?i)in winkelwagen|winkelmand|aantal|kies (je|uw) (tickets|kaarten)|afrekenen|naar betalen|bestellen') { return (New-AkStatus 'available' $null $pp $Url) }
    return $null
  }

  $day = $Start.Day; $mon = $Start.Month
  $datePat = '(?i)\b' + $day + '\s+' + $script:AkMonths[$mon] + '\b|\b0?' + $day + '[-/.]0?' + $mon + '\b'
  foreach ($dm in [regex]::Matches($text, $datePat)) {
    $snip = $text.Substring($dm.Index, [Math]::Min(150, $text.Length - $dm.Index))
    if ($snip -match '(?i)geannuleerd|afgelast|gaat niet door') { return (New-AkStatus 'cancelled' $null $null $Url) }
    if ($snip -match '(?i)uitverkocht|sold ?out|volgeboekt|wachtlijst') { return (New-AkStatus 'soldout' $null $null $Url) }
  }
  if ($Depth -eq 0) {
    $slug = '' + $day + '-' + $script:AkMonths[$mon]
    $cands = @(@(Get-Links -Html $html -BaseUrl $Url) | Where-Object { $_.Url -and $_.Url -ne $Url -and ($_.Url -match ('(?i)' + $slug) -or $_.Text -match ('(?i)\b' + $day + '\s+' + $script:AkMonths[$mon])) })
    $pref = @($cands | Where-Object { $_.Url -match '(?i)groningen' -or $_.Text -match '(?i)groningen' })
    if ($pref.Count) { $cands = $pref }
    foreach ($l in @($cands | Select-Object -First 2)) {
      try {
        $r = Get-AkTicketStatus -Url $l.Url -Start $Start -Depth 1
        if ($r) {
          if ($r.Price -and $r.Price -notmatch '^vanaf') { $r.Price = 'vanaf ' + (($r.Price -split ' ' + [char]0x2013 + ' ')[0]) }
          $r.TicketUrl = $Url
          return $r
        }
      }
      catch { Write-SourceLog "Doorlink mislukt: $($l.Url)" }
    }
    # WordPress "The Events Calendar": het evenement op deze datum opzoeken en de ticketlink daarvan volgen.
    if ($html -match 'tribe-events|wp-json/tribe|tec-api') {
      try {
        $origin = ([Uri]$Url).GetLeftPart([UriPartial]::Authority)
        $ds = $Start.ToString('yyyy-MM-dd')
        $tj = Invoke-FetchJson -Url ($origin + '/wp-json/tribe/events/v1/events?start_date=' + $ds + '&end_date=' + $ds + '%2023:59:59') -AllowHttpError
        foreach ($te in @(@(Get-Prop $tj 'events') | Where-Object { $null -ne $_ })) {
          $ts = ConvertFrom-IsoDate ([string](Get-Prop $te 'start_date'))
          if (-not $ts -or $ts.Date -ne $Start.Date) { continue }
          $tl = [System.Collections.Generic.List[string]]::new()
          foreach ($m in [regex]::Matches([string](Get-Prop $te 'description'), '<a\s[^>]*href="(https?://[^"]+)"[^>]*>(.*?)</a>', 'Singleline')) {
            $lu = [System.Net.WebUtility]::HtmlDecode($m.Groups[1].Value)
            if ($lu -match $script:AkPlatformPattern -or ($lu + ' ' + $m.Groups[2].Value) -match '(?i)ticket|kaart|shop|bestel|reserveer') { $tl.Add($lu) }
          }
          $w = [string](Get-Prop $te 'website')
          if ($w -match '^https?://') { $tl.Add($w) }
          foreach ($lu in @($tl.ToArray() | Select-Object -Unique -First 2)) {
            $r = Get-AkTicketStatus -Url $lu -Start $Start -Depth 1
            if ($r) { return $r }
          }
        }
      }
      catch { Write-SourceLog "Tribe-agenda niet gelezen ($Url): $($_.Exception.Message)" }
    }
  }
  if ($text -match '(?i)naar betalen|betaal met ideal|in winkelwagen|tickets? (kopen|bestellen|reserveren)|kaarten (kopen|bestellen|reserveren)|bestel (nu|je|uw)') { return (New-AkStatus 'available' $null $null $Url) }
  if ($text -match $script:AkFreePattern -and $text -notmatch '(?i)entree\s*:?\s*\S?\s*\d') { return (New-AkStatus 'walkin' 'Vrije toegang' $null $null) }
  return $null
}

function Get-AkTimes([string]$Text) {
  # "19.30 - 23.00 uur" / "15.30 uur" -> @(start, eind) als TimeSpans
  $ms = @([regex]::Matches($Text, '(\d{1,2})[.:](\d{2})'))
  $r = @($null, $null)
  if ($ms.Count -ge 1) { $r[0] = New-Object TimeSpan([int]$ms[0].Groups[1].Value, [int]$ms[0].Groups[2].Value, 0) }
  if ($ms.Count -ge 2) { $r[1] = New-Object TimeSpan([int]$ms[1].Groups[1].Value, [int]$ms[1].Groups[2].Value, 0) }
  return , $r
}

function Get-AkPrice([string]$Text) {
  # Bedragen uit de detailtekst (servicekosten genegeerd).
  $vals = [System.Collections.Generic.List[double]]::new()
  foreach ($m in [regex]::Matches($Text, ([string][char]0x20AC) + '\s*(\d+(?:[.,]\d{1,2})?)(?![\d])(?!.{0,25}(servicekosten|kosten|administratie))')) {
    $n = ConvertTo-Number $m.Groups[1].Value
    if ($null -ne $n -and $n -ge 3) { $vals.Add($n) }
  }
  if ($vals.Count -eq 0) { return $null }
  return Format-Price ($vals | Measure-Object -Minimum).Minimum ($vals | Measure-Object -Maximum).Maximum
}

function Get-SourceEvents {
  param([datetime]$From, [datetime]$To)

  $events = [System.Collections.Generic.List[object]]::new()
  $page = 1
  while ($page -le 6) {
    $j = Invoke-FetchJson -Url ($script:AkBase + '/events.json?page=' + $page)
    $data = @(@(Get-Prop $j 'data') | Where-Object { $null -ne $_ })
    foreach ($e in $data) { $events.Add($e) }
    $tp = [int](Get-PropPath $j 'meta.pagination.total_pages')
    if ($page -ge $tp -or $data.Count -eq 0) { break }
    $lastBegin = ConvertFrom-IsoDate (([string](Get-PropPath $data[-1] 'beginDate.date')) -replace '\.\d+$', '')
    if ($lastBegin -and $lastBegin -ge $To) { break }
    $page++
  }
  if ($events.Count -eq 0 -and $null -eq $j) { throw 'Akerk: events.json niet leesbaar' }

  $footerHtml = $null
  foreach ($e in $events) {
    try {
      $title = Get-CleanText ([string](Get-Prop $e 'title'))
      $bd = ConvertFrom-IsoDate ((([string](Get-PropPath $e 'beginDate.date')) -replace '\.\d+$', ''))
      $ed = ConvertFrom-IsoDate ((([string](Get-PropPath $e 'endDate.date')) -replace '\.\d+$', ''))
      if (-not $title -or -not $bd) { continue }
      $bd = $bd.Date
      if ($ed) { $ed = $ed.Date } else { $ed = $bd }
      $timeText = [string](Get-Prop $e 'time')
      $tt = Get-AkTimes $timeText
      $multi = $ed -gt $bd
      if ($multi) {
        $start = $bd; $end = $ed
        if (-not (Test-InRange -Start $start -End $end.AddDays(1).AddSeconds(-1) -From $From -To $To)) { continue }
      }
      else {
        $start = $bd; $end = $null
        if ($tt[0]) { $start = $bd.Add($tt[0]) }
        if ($tt[1]) { $end = $bd.Add($tt[1]); if ($end -le $start) { $end = $end.AddDays(1) } }
        if (-not (Test-InRange -Start $start -End $end -From $From -To $To)) { continue }
      }

      $url = [string](Get-Prop $e 'url')
      $desc = Get-CleanText ([string](Get-Prop $e 'description'))
      $types = @(@(Get-Prop $e 'eventTypes') | ForEach-Object { [string]$_ })
      $img = [string](Get-PropPath $e 'image.src')
      if (-not $img) { $img = [string](Get-PropPath $e 'thumbImage.src') }
      if ($img) { $img = Resolve-Url $script:AkBase $img }
      $linkUrl = [string](Get-PropPath $e 'link.url')
      $linkText = [string](Get-PropPath $e 'link.text')

      # Detailpagina van de Akerk zelf (prijzen, uitverkocht, vrije toegang).
      $dText = ''
      if ($url) {
        try {
          $dHtml = Invoke-Fetch -Url $url
          if (-not $footerHtml) { $footerHtml = $dHtml }
          $mi = $dHtml.IndexOf('m-event__info')
          $me = $dHtml.IndexOf('<base-map')
          if ($mi -ge 0) { $seg = if ($me -gt $mi) { $dHtml.Substring($mi, $me - $mi) } else { $dHtml.Substring($mi) }; $dText = ConvertTo-PlainText ('<div class="' + $seg) }
        }
        catch { Write-SourceLog "Akerk-detail niet gelezen: $url" }
      }

      $cat = 'muziek'; $sub = 'Concert'
      $typesText = $types -join ' '
      if ($typesText -match '(?i)orgel') { $sub = 'Orgel' }
      elseif ($typesText -match '(?i)koor') { $sub = 'Koor' }
      elseif ($typesText -match '(?i)lezing|debat') { $cat = 'lezing'; $sub = 'Lezing' }
      elseif ($typesText -match '(?i)rondleiding') { $cat = 'lezing'; $sub = 'Rondleiding' }
      elseif ($typesText -match '(?i)tentoonstelling|expositie') { $cat = 'expo'; $sub = 'Tentoonstelling' }
      elseif ($typesText -match '(?i)markt|beurs') { $cat = 'evenement'; $sub = 'Markt' }
      elseif ($typesText -match '(?i)film') { $cat = 'film'; $sub = 'Film' }
      elseif ($typesText -and $typesText -notmatch '(?i)concert') { $cat = 'overig'; $sub = $types[0] }
      if ($title -match '(?i)gospel|g-roots') { $sub = 'Gospel' }

      $price = $null
      if ($dText) { $price = Get-AkPrice $dText }

      $avail = 'unknown'; $note = $null; $ticketUrl = $null
      $all = ($title + ' ' + $desc + ' ' + $dText)
      if ($all -match '(?i)geannuleerd|afgelast|gaat niet door|komt te vervallen') { $avail = 'cancelled' }
      elseif ($dText -match '(?i)uitverkocht|sold ?out|volgeboekt') { $avail = 'soldout' }
      else {
        $st = $null
        if ($linkUrl -and $linkUrl -notmatch '(?i)akerk\.nl') {
          try { $st = Get-AkTicketStatus -Url $linkUrl -Start $start }
          catch { Write-SourceLog "Ticketcontrole '$title' mislukt: $($_.Exception.Message)" }
        }
        if ($st) {
          $avail = $st.Availability; $note = $st.Note
          if ($st.Price) { $price = $st.Price }
          if ($st.TicketUrl) { $ticketUrl = $st.TicketUrl }
        }
        elseif ($dText -match $script:AkFreePattern) { $avail = 'walkin'; $note = 'Vrije toegang' }
        else {
          if ($linkUrl -and $linkText -match '(?i)ticket|kaart|bestel|reserveer') { $ticketUrl = $linkUrl; $note = 'Kaartverkoop via organisator; beschikbaarheid niet te zien' }
          else { $note = 'Beschikbaarheid niet te zien; check de site' }
        }
      }
      if ($multi) {
        New-Event -Title $title -Start $start -End $end -AllDay -Hours $timeText -Venue $script:AkVenue -Address $script:AkAddress `
          -Category $cat -Subcategory $sub -Price $price -Availability $avail -AvailabilityNote $note -Url $url -TicketUrl $ticketUrl -Image $img -Description $desc
      }
      else {
        New-Event -Title $title -Start $start -End $end -Venue $script:AkVenue -Address $script:AkAddress `
          -Category $cat -Subcategory $sub -Price $price -Availability $avail -AvailabilityNote $note -Url $url -TicketUrl $ticketUrl -Image $img -Description $desc
      }
    }
    catch { Write-SourceLog "Akerk-evenement overgeslagen: $($_.Exception.Message)" }
  }

  # Openstelling / tentoonstelling: dagitem per opendag in het bereik.
  try {
    $x = Invoke-FetchJson -Url ($script:AkBase + '/exhibitions.json?page=1')
    $exhibitions = @(@(Get-Prop $x 'data') | Where-Object { $null -ne $_ })
    if ($exhibitions.Count) {
      if (-not $footerHtml) { $footerHtml = Invoke-Fetch -Url ($script:AkBase + '/agenda') }
      $hours = @{}
      $fm = [regex]::Match($footerHtml, '<ul class="m-footer__openings">(.*?)</ul>', 'Singleline')
      foreach ($li in [regex]::Matches($fm.Groups[1].Value, '<li>\s*(\w+)\s*<span>\s*([^<]+?)\s*</span>', 'Singleline')) { $hours[$li.Groups[1].Value.ToLowerInvariant()] = $li.Groups[2].Value }
      $dayKeys = @('zo', 'ma', 'di', 'wo', 'do', 'vr', 'za')
      foreach ($ex in $exhibitions) {
        $exTitle = Get-CleanText ([string](Get-Prop $ex 'title'))
        $exStart = ConvertFrom-IsoDate ((([string](Get-PropPath $ex 'date.date')) -replace '\.\d+$', ''))
        $exUrl = $script:AkBase + '/tentoonstelling/' + [string](Get-Prop $ex 'slug')
        $exImg = [string](Get-PropPath $ex 'image.src')
        if ($exImg) { $exImg = Resolve-Url $script:AkBase $exImg }
        $exDesc = Get-CleanText ([string](Get-Prop $ex 'description'))
        for ($d = $From.Date; $d -lt $To; $d = $d.AddDays(1)) {
          if ($exStart -and $d -lt $exStart.Date) { continue }
          $k = $dayKeys[[int]$d.DayOfWeek]
          if (-not $hours.ContainsKey($k) -or $hours[$k] -notmatch '\d') { continue }
          New-Event -Title ('Akerk open: ' + $exTitle) -Start $d -End $d -AllDay -Hours $hours[$k] -Venue $script:AkVenue -Address $script:AkAddress `
            -Category 'expo' -Subcategory 'Tentoonstelling' -Availability 'walkin' -AvailabilityNote 'Binnenlopen tijdens openingstijden' `
            -Url $exUrl -Image $exImg -Description $exDesc
        }
      }
    }
  }
  catch { Write-SourceLog "Akerk-openstelling overgeslagen: $($_.Exception.Message)" }
}
