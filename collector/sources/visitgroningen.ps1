# sources/visitgroningen.ps1 - VisitGroningen agenda (www.visitgroningen.nl/nl/doen/uitgaan, Plaece-platform).
# Werkwijze:
#  1. Lijstpagina's met ?calendar_range=<jjjj-mm-dd>-<jjjj-mm-dd>&sort=name (24 per pagina; alleen de lijst
#     voor de kop "Daarna" telt). Elke tegel heeft titel, datumtekst ", <plaats>", thema en soms een statuslabel
#     (status--soldOut / status--canceled / status--limitedNumberOfTicketsAvailable).
#  2. Alleen tegels in de stad/gemeente Groningen (plaatsnaam, daarna postcode 9711-9756/9479/9791-9798).
#  3. Per item de detailpagina: JSON-LD Event met eventSchedule (alle data + tijden), locatie, prijs;
#     HTML met ticketknop, website van de organisator, prijsblok (Gratis) en statuslabel.
#  4. Beschikbaarheid: statuslabel van VisitGroningen; voor vandaag en morgen doorklikken naar de pagina van
#     organisator/ticketverkoper (JSON-LD offers, anders tekst direct na de datum, anders duidelijke tekst).
#     Al opgehaalde pagina's en JSON-LD-lijsten (bijv. Stager-winkels) worden ook voor de andere dagen gebruikt.
$Source = @{ Id = 'visitgroningen'; Name = 'VisitGroningen'; Url = 'https://www.visitgroningen.nl/nl/doen/uitgaan'; Priority = 1 }
$script:MaxFetches = 300

$script:VgBase = 'https://www.visitgroningen.nl'
$script:VgCityPlaces = @('groningen', 'haren', 'hoogkerk', 'glimmen', 'onnen', 'noordlaren', 'essen', 'harenermolen', 'ten boer',
  'ten post', 'garmerwolde', 'thesinge', 'sint annen', 'woltersum', 'lellens', 'wittewierum', 'meerstad', 'dorkwerd',
  'noorddijk', 'middelbert', 'engelbert', 'euvelgunne', 'akerk', 'a-kerk')
$script:VgDayNames = @('zo', 'ma', 'di', 'wo', 'do', 'vr', 'za')
$script:VgMaxFollow = 70
$script:VgFollowCount = 0
$script:VgPages = @{}
$script:VgLdPool = @{}
$script:VgMonRx = 'jan(?:uari|uary)?|feb(?:ruari|ruary)?|maa(?:rt)?|mrt|mar(?:ch)?|apr(?:il)?|mei|may|jun[ie]?|jul[iy]?|aug(?:ustus|ust)?|sep(?:t(?:ember)?)?|okt(?:ober)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?'
$script:VgAnyDateRx = '(?<!\d)\d{1,2}(?:e|de|ste|st|nd|rd|th)?\s*(?:' + $script:VgMonRx + ')\.?(?![a-z])|(?<![\d:.,])\d{1,2}[-/]\d{1,2}(?!\d)|(?<![a-z])(?:' + $script:VgMonRx + ')\.?\s*\d{1,2}(?!\d)'
$script:VgTimeRx = '(?<![\d.:,]|' + [char]0x20AC + '\s?|eur\s?)([01]?\d|2[0-3])[:.]([0-5]\d)(?!\d)'

function Invoke-VgFetch([string]$Url) {
  # Invoke-Fetch met een tweede poging als curl zelf faalt (komt sporadisch voor op Windows).
  try { return Invoke-Fetch -Url $Url }
  catch {
    if ($_.Exception.Message -notmatch 'curl-code') { throw }
    Start-Sleep -Milliseconds 1000
    return Invoke-Fetch -Url $Url
  }
}

function Test-VgCityPostcode([string]$Postcode) {
  # $true/$false op basis van de cijfers van de postcode; $null als er geen postcode is.
  $m = [regex]::Match("$Postcode", '^\s*(\d{4})')
  if (-not $m.Success) { return $null }
  $n = [int]$m.Groups[1].Value
  return (($n -ge 9711 -and $n -le 9756) -or $n -eq 9479 -or ($n -ge 9791 -and $n -le 9798))
}

function Test-VgSpecificUrl([string]$Url) {
  # Is dit een pagina over een specifiek evenement (en niet een homepage of social-mediapagina)?
  if (-not $Url -or $Url -notmatch '^https?://') { return $false }
  try { $u = [Uri]$Url } catch { return $false }
  if ($u.Host -match '(^|\.)(facebook|instagram|google|youtube|tiktok|linkedin|twitter|x)\.(com|nl)$|gmail\.com$') { return $false }
  $path = $u.AbsolutePath.Trim('/')
  if ($u.Query -match '(?i)[?&](id|event|eventid|performance)=') { return $true }
  if ($path.Length -lt 6) { return $false }
  $last = @($path.Split('/'))[-1]
  if ($last -match '^(?i)(agenda|programma|program|events?|evenementen|activiteiten|tickets?|kaarten|home|index\.html?|nl|en|contact|over-ons|plan-je-bezoek)$') { return $false }
  return $true
}

function ConvertTo-VgUrlKey([string]$Url) {
  if (-not $Url) { return '' }
  $k = $Url.ToLowerInvariant() -replace '^https?://(www\.)?', '' -replace '#.*$', ''
  $k = [regex]::Replace($k, '([?&])utm_[^&]*', '$1') -replace '[?&]+$', ''
  return $k.TrimEnd('/')
}

function Remove-VgTracking([string]$Url) {
  if (-not $Url) { return $Url }
  $u = $Url
  for ($i = 0; $i -lt 6; $i++) { $u = [regex]::Replace($u, '([?&])(utm_[a-z]+|closeTabOnNavigationBack)=[^&#]*&?', '$1') }
  return ($u -replace '[?&]+$', '')
}

function Get-VgStatus([string]$Html) {
  # Statuslabel van VisitGroningen: soldout / cancelled / limited of $null.
  if (-not $Html) { return $null }
  $res = $null
  foreach ($m in [regex]::Matches($Html, 'status__item\s+status--([A-Za-z]+)')) {
    $v = $m.Groups[1].Value
    if ($v -match '^(?i)(canceled|cancelled|postponed|moved|permanentlyClosed)$') { return 'cancelled' }
    if ($v -match '^(?i)(soldOut|fullyBooked|full)$') { $res = 'soldout' }
    elseif ($v -match '^(?i)(limited|lastTickets|almostSoldOut)' -and -not $res) { $res = 'limited' }
  }
  return $res
}

function Get-VgCategory([string]$Tag, [string]$Title) {
  $t = "$Tag"
  if ($Title -match '(?i)concours hippique|toernooi|marathon|hardloopwedstrijd|\bkampioenschap') { return 'sport' }
  if ($t -match '(?i)cabaret|comedy|stand-?up') { return 'comedy' }
  if ($t -match '(?i)\bfilm') { return 'film' }
  if ($t -match '(?i)met kinderen|kinderen|familie') { return 'familie' }
  if ($t -match '(?i)^dance$|party|feest|club|\bdj\b|pubquiz|quiz') { return 'uitgaan' }
  if ($t -match '(?i)culinair') {
    if ($Title -match '(?i)markt|festival|plein|schaats|ijsbaan') { return 'evenement' }
    return 'overig'
  }
  if ($t -match '(?i)festival|markt|braderie|beurs|kermis|open dag|evenement') { return 'evenement' }
  if ($t -match '(?i)toneel|theater|\bdans|musical|show|opera|mime|circus|poppen|ballet|voorstelling') {
    if ($Title -match '(?i)party|dancing') { return 'uitgaan' }
    return 'theater'
  }
  if ($t -match '(?i)concert|muziek|pop en rock|rock|jazz|blues|koor|klassiek|harmonie|fanfare|brassband|nederlandstalig|orgel|singer') { return 'muziek' }
  if ($t -match '(?i)tentoonstelling|expositie|tekenen|schilder|ruimtelijk|fotografie|kunst|museum|beeldhouw') { return 'expo' }
  if ($t -match '(?i)lezing|debat|rondleiding|excursie') { return 'lezing' }
  if ($t -match '(?i)workshop|cursus') { return 'workshop' }
  if ($t -match '(?i)sport|wedstrijd') { return 'sport' }
  if ($t -match '(?i)wandel|tocht|fiets|buitensport|actief|speurtocht') { return 'actief' }
  # Varia en onbekende thema's: kijk naar de titel
  $x = "$Title"
  if ($x -match '(?i)expositie|tentoonstelling|exhibition|galerie|salon|showcase|\bkunst') { return 'expo' }
  if ($x -match '(?i)workshop|cursus|\bles\b') { return 'workshop' }
  if ($x -match '(?i)lezing|\btalk\b|debat') { return 'lezing' }
  if ($x -match '(?i)concert|\bkoor\b|muziek') { return 'muziek' }
  if ($x -match '(?i)kerstmarkt|markt|festival') { return 'evenement' }
  if ($x -match '(?i)\bkids?\b|kinder|\(\d+\+\)') { return 'familie' }
  if ($x -match '(?i)performance|performatieve|voorstelling|theater') { return 'theater' }
  return 'overig'
}

function ConvertTo-VgOccurrences($Schedule) {
  # schema.org Schedule-lijst -> objecten met Start, End (of $null) en NoTime (geen tijd bekend).
  foreach ($s in @($Schedule)) {
    if ($null -eq $s) { continue }
    $st = [string](Get-Prop $s 'startDate')
    $et = [string](Get-Prop $s 'endDate')
    $start = ConvertFrom-IsoDate $st
    if (-not $start) { continue }
    $end = $null
    if ($et -match 'T\d{2}:\d{2}') { $end = ConvertFrom-IsoDate $et }
    $noTime = ($st -notmatch 'T\d{2}:\d{2}') -or ($start.TimeOfDay.TotalMinutes -eq 0 -and (-not $end -or ($end.Hour -eq 23 -and $end.Minute -ge 59) -or $end -eq $start))
    if ($noTime) { $start = $start.Date; $end = $null }
    elseif ($end) {
      if ($end.TimeOfDay.TotalMinutes -eq 0 -and $end.Date -eq $start.Date) { $end = $end.AddDays(1) }   # tot middernacht
      elseif ($end -lt $start) { $end = $end.AddDays(1) }                                                # over middernacht
      elseif ($end -eq $start) { $end = $null }
    }
    [pscustomobject]@{ Start = $start; End = $end; NoTime = [bool]$noTime }
  }
}

function Format-VgWindow($Occ) {
  if ($Occ.NoTime) { return '' }
  if ($Occ.End -and ($Occ.End - $Occ.Start).TotalHours -gt 16) { return '' }   # onlogische tijden in de bron
  if ($Occ.End) { return ('{0}-{1}' -f $Occ.Start.ToString('HH.mm', $script:Inv), $Occ.End.ToString('HH.mm', $script:Inv)) }
  return $Occ.Start.ToString('HH.mm', $script:Inv)
}

function Format-VgHours($Occs) {
  # Openingstijden als tekst: "10.00-17.00", of per dag "za 11.00-17.00, zo 12.00-17.00".
  $list = @($Occs | Sort-Object Start)
  if (-not $list.Count) { return $null }
  $perDay = [ordered]@{}
  foreach ($o in $list) {
    $k = $o.Start.Date.ToString('yyyy-MM-dd')
    if (-not $perDay.Contains($k)) { $perDay[$k] = $o }
  }
  $wins = @($perDay.Values | ForEach-Object { Format-VgWindow $_ } | Select-Object -Unique)
  if ($wins.Count -eq 1) { if ($wins[0]) { return $wins[0] } else { return $null } }
  $parts = @($perDay.Values | Select-Object -First 4 | ForEach-Object {
      $w = Format-VgWindow $_
      $name = $script:VgDayNames[[int]$_.Start.DayOfWeek]
      if ($w) { "$name $w" } else { $name }
    })
  return ($parts -join ', ')
}

function Get-VgDayRegex([datetime]$Day) {
  $d = $Day.Day; $mo = $Day.Month
  $nl = @('januari', 'februari', 'maart', 'april', 'mei', 'juni', 'juli', 'augustus', 'september', 'oktober', 'november', 'december')[$mo - 1]
  $en = @('january', 'february', 'march', 'april', 'may', 'june', 'july', 'august', 'september', 'october', 'november', 'december')[$mo - 1]
  $alts = @($nl, $en, $nl.Substring(0, 3), $en.Substring(0, 3))
  if ($mo -eq 3) { $alts += 'mrt' }
  if ($mo -eq 9) { $alts += 'sept' }
  $ma = (@($alts | Sort-Object Length -Descending | Select-Object -Unique)) -join '|'
  return ('(?<!\d)0?{0}(?:e|de|ste|st|nd|rd|th)?\s*(?:{1})\.?(?![a-z])|(?<![\d:.,])0?{0}[-/]0?{2}(?!\d)|(?<![a-z])(?:{1})\.?\s*0?{0}(?!\d)|{3}' -f $d, $ma, $mo, $Day.ToString('yyyy-MM-dd'))
}

function Test-VgStrictAvailable([string]$Text) {
  # Alleen een expliciete melding telt als 'beschikbaar'; een koop-/bestelknop alleen is geen controle
  # (sommige sites tonen die knop ook als het uitverkocht is).
  return ($Text -match '(?i)\b(kaarten|tickets|plaatsen|stoelen) (zijn )?(nog )?(beschikbaar|verkrijgbaar|te koop)\b|\bnog (kaarten|tickets|plaatsen) (beschikbaar|verkrijgbaar)\b|\btickets available\b|\bnu in de verkoop\b')
}

function Get-VgTextSignal([string]$Text) {
  # Beschikbaarheid uit een kort stuk tekst direct na de datum op de pagina van de organisator.
  if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
  $t = $Text.ToLowerInvariant()
  if ($t -match '\b(geannuleerd|afgelast|gaat niet door|cancelled|canceled|vervalt|uitgesteld|postponed)\b') { return 'cancelled' }
  if ($t -match '\buitverkocht\b|sold[ -]?out|\bvolgeboekt\b|fully booked|\bvol\b|wachtlijst|waiting ?list|geen (kaarten|tickets|plaatsen) meer') { return 'soldout' }
  $a = Get-AvailabilityFromText $Text
  if ($a -eq 'limited' -or $a -eq 'walkin') { return $a }
  if (Test-VgStrictAvailable $t) { return 'available' }
  return $null
}

function Get-VgDateWindowAvailability([string]$Text, [datetime]$Start, [bool]$HasTime) {
  # Zoek de datum in de paginatekst en kijk naar de tekst erna (tot de volgende datum, max. 220 tekens).
  $found = [System.Collections.Generic.List[string]]::new()
  foreach ($m in [regex]::Matches($Text, (Get-VgDayRegex $Start), 'IgnoreCase')) {
    $s = $m.Index + $m.Length
    $len = [Math]::Min(220, $Text.Length - $s)
    if ($len -le 0) { continue }
    $win = $Text.Substring($s, $len)
    $n = [regex]::Match($win, $script:VgAnyDateRx, 'IgnoreCase')
    if ($n.Success) { $win = $win.Substring(0, $n.Index) }
    if ($HasTime) {
      $times = @([regex]::Matches($win, $script:VgTimeRx, 'IgnoreCase') | ForEach-Object { [int]$_.Groups[1].Value * 60 + [int]$_.Groups[2].Value })
      if ($times.Count) {
        $ok = @($times | Where-Object { [math]::Abs($_ - $Start.TimeOfDay.TotalMinutes) -le 45 }).Count
        if (-not $ok) { continue }   # andere voorstelling op dezelfde dag
      }
    }
    $a = Get-VgTextSignal $win
    if ($a) { $found.Add($a) }
  }
  foreach ($k in @('cancelled', 'soldout', 'limited', 'available', 'walkin')) { if ($found.Contains($k)) { return $k } }
  return $null
}

function Get-VgPage([string]$Url, [switch]$CacheOnly) {
  # Haalt de pagina van organisator/ticketverkoper op (max. $VgMaxFollow per run) en bewaart tekst + JSON-LD-events.
  if ($script:VgPages.ContainsKey($Url)) { return $script:VgPages[$Url] }
  if ($CacheOnly -or $script:VgFollowCount -ge $script:VgMaxFollow) { return $null }
  $script:VgFollowCount++
  $page = $null
  try {
    $html = Invoke-Fetch -Url $Url -AllowHttpError -TimeoutSec 20
    if ($html -and $script:LastStatus -lt 400) {
      $evs = [System.Collections.Generic.List[object]]::new()
      foreach ($e in @(Get-JsonLdEvents $html)) {
        $k = ConvertTo-VgUrlKey ([string](Get-Prop $e 'url'))
        if (-not $k) { $k = ConvertTo-VgUrlKey ([string](Get-Prop $e '@id')) }
        $a = Get-SchemaAvailability $e
        if ($k -and $a) { $script:VgLdPool[$k] = $a }
        $evs.Add([pscustomobject]@{ Key = $k; Start = (ConvertFrom-IsoDate ([string](Get-Prop $e 'startDate'))); Avail = $a })
      }
      # navigatie, voettekst en verborgen blokken (bijv. een verborgen wachtlijst-melding) tellen niet mee
      $body = [regex]::Replace($html, '(?is)<(nav|footer)\b[^>]*>.*?</\1>', ' ')
      $body = [regex]::Replace($body, '(?is)<(div|p|span|section)\b[^>]*class="[^"]*\b(is-hidden|hidden|d-none)\b[^"]*"[^>]*>.*?</\1>', ' ')
      $text = [regex]::Replace((ConvertTo-PlainText $body), '\s+', ' ')
      $page = [pscustomobject]@{ Url = $Url; Key = (ConvertTo-VgUrlKey $Url); Events = $evs.ToArray(); Text = $text }
    }
    else { Write-SourceLog "doorklik HTTP $($script:LastStatus): $Url" }
  }
  catch { Write-SourceLog "doorklik mislukt: $Url ($($_.Exception.Message))" }
  $script:VgPages[$Url] = $page
  return $page
}

function Get-VgAvailabilityFromPage($Page, [datetime]$Start, [bool]$HasTime, [bool]$NoPageFallback) {
  # Beschikbaarheid voor een datum op een opgehaalde pagina. 'notfound' = de pagina somt data op en
  # het evenement begint pas ruim na deze datum (VisitGroningen klopt dan niet).
  if (-not $Page) { return $null }
  $match = $null
  foreach ($e in $Page.Events) { if ($e.Key -and $e.Key -eq $Page.Key) { $match = $e; break } }
  if (-not $match) {
    foreach ($e in $Page.Events) {
      if (-not $e.Start -or $e.Start.Date -ne $Start.Date) { continue }
      if ($HasTime -and $e.Start.TimeOfDay.TotalMinutes -gt 0 -and [math]::Abs(($e.Start - $Start).TotalMinutes) -gt 45) { continue }
      $match = $e; break
    }
  }
  if ($match -and $match.Avail) { return $match.Avail }
  $dated = @($Page.Events | Where-Object { $_.Start } | Sort-Object Start)
  if (-not $match -and $dated.Count -ge 2 -and $dated[0].Start.Date -gt $Start.Date.AddDays(1)) { return 'notfound' }
  $r = Get-VgDateWindowAvailability $Page.Text $Start $HasTime
  if ($r) { return $r }
  if ($NoPageFallback -or $dated.Count -ge 2) { return $null }
  # duidelijke tekst op een pagina over alleen dit evenement
  $t = $Page.Text.ToLowerInvariant()
  if ($t -match '(?<!(snel|bijna|was|waren|eerder) )\buitverkocht\b(?!e)|(?<!almost )\bsold[ -]?out\b|aanmelden voor (de|onze) wachtlijst|meld je aan voor (de|onze) wachtlijst|geen (kaarten|tickets|plaatsen) meer') { return 'soldout' }
  $a = Get-AvailabilityFromText $Page.Text
  if ($a -eq 'limited') { return $a }
  if (Test-VgStrictAvailable $Page.Text) { return 'available' }
  return $null
}

function Get-VgTiles([string]$Html) {
  # Tegels van een lijstpagina (alleen het deel voor de kop "Daarna").
  $k = $Html.IndexOf('<p class="result-period">')
  if ($k -gt 0) { $Html = $Html.Substring(0, $k) }
  foreach ($m in [regex]::Matches($Html, '(?s)<li class="tiles__tile[^"]*"\s+data-item-id="(\d+)"\s*>(.*?)</li>')) {
    $b = $m.Groups[2].Value
    $href = [regex]::Match($b, 'href="(/nl/doen/uitgaan/[^"]+)"').Groups[1].Value
    if (-not $href) { continue }
    $date = Get-CleanText ([regex]::Match($b, '(?s)description__date[^>]*>(.*?)</p>').Groups[1].Value)
    $place = ''
    $ci = $date.LastIndexOf(',')
    if ($ci -ge 0) { $place = $date.Substring($ci + 1).Trim() }
    [pscustomobject]@{
      Id       = $m.Groups[1].Value
      Url      = Resolve-Url $script:VgBase $href
      Title    = Get-CleanText ([regex]::Match($b, '(?s)tiles__title-txt[^>]*>(.*?)</span>').Groups[1].Value)
      DateText = $date
      Place    = $place
      Tag      = Get-CleanText ([regex]::Match($b, '(?s)tile__tag">(.*?)</p>').Groups[1].Value)
      Status   = Get-VgStatus $b
      Image    = [regex]::Match($b, '<img src="([^"]+)"').Groups[1].Value
    }
  }
}

function Get-VgItem($Tile, [datetime]$From, [datetime]$To) {
  # Leest een detailpagina en geeft 'pending' objecten terug (parameters voor New-Event + gegevens voor de beschikbaarheid).
  $html = Invoke-VgFetch $Tile.Url
  $mi = $html.IndexOf('<main'); $me = $html.LastIndexOf('</main>')
  $main = if ($mi -ge 0 -and $me -gt $mi) { $html.Substring($mi, $me - $mi) } else { $html }

  $ld = $null
  foreach ($n in @(Get-JsonLd $html)) { if ([string](Get-Prop $n '@type') -match 'Event') { $ld = $n; break } }
  if (-not $ld) { Write-SourceLog "geen JSON-LD: $($Tile.Url)"; return }

  # Locatie
  $loc = @(Get-Prop $ld 'location')[0]
  $addr = Get-Prop $loc 'address'
  $street = Get-CleanText ([string](Get-Prop $addr 'streetAddress'))
  $pc = Get-CleanText ([string](Get-Prop $addr 'postalCode'))
  $place = Get-CleanText ([string](Get-Prop $addr 'addressLocality'))
  $inCity = Test-VgCityPostcode $pc
  if ($inCity -eq $false -or ($null -eq $inCity -and $place -and $script:VgCityPlaces -notcontains $place.ToLowerInvariant())) {
    Write-SourceLog "buiten de stad ($pc $place): $($Tile.Title)"; return
  }
  $venue = $null; $addrLine = $null
  $am = [regex]::Match($main, '(?s)<address class="odp-contact-information__address">(.*?)</address>')
  if ($am.Success) {
    $ab = $am.Groups[1].Value
    $lm = [regex]::Match($ab, '(?s)odp-contact-information__address__link"[^>]*>(.*?)<span')
    if ($lm.Success) { $venue = Get-CleanText $lm.Groups[1].Value }
    $sm = [regex]::Match($ab, '(?s)item-address__address">(.*?)</span>')
    if ($sm.Success) {
      $parts = @($sm.Groups[1].Value -split '<br\s*/?>' | ForEach-Object { Get-CleanText $_ } | Where-Object { $_ })
      if ($parts.Count -ge 2 -and -not $venue) { $venue = $parts[0] }
      if ($parts.Count) { $addrLine = $parts[-1] }
    }
  }
  if (-not $venue) { $venue = Get-CleanText ([string](Get-Prop $loc 'name')) }
  if (-not $venue -and -not $street -and $addrLine -and $addrLine -notmatch '\d') { $venue = $addrLine }
  if ($venue -and $venue.Length -gt 45 -and $street) { $venue = $null }
  if ((-not $venue -or $script:VgCityPlaces -contains $venue.ToLowerInvariant()) -and $street) {
    $venue = ($street -replace '\s+\d+\s*[a-zA-Z]?(\s*[-/]\s*\d+\s*[a-zA-Z]?)?\s*$', '').Trim()
    if ($venue -match '^(?i)a-?kerkhof$') { $venue = 'A-kerk' }
  }
  if (-not $venue) { $venue = if ($place) { $place } else { 'Groningen' } }
  if ($place -match '^(?i)a-?kerk$') { $place = 'Groningen' }
  $cityName = if ($place) { (Get-Culture).TextInfo.ToTitleCase($place.ToLowerInvariant()) } else { 'Groningen' }
  $address = (@($street, (@($pc, $cityName) -join ' ').Trim()) | Where-Object { $_ }) -join ', '

  # Teksten, prijs, links
  $title = Get-CleanText ([string](Get-Prop $ld 'name'))
  if (-not $title) { $title = $Tile.Title }
  $title = ($title -replace '\s+-\s+\+\s*', ' + ').Trim(' ', '-')
  $intro = Get-CleanText ([regex]::Match($main, '(?s)<p class="item-details__intro">(.*?)</p>').Groups[1].Value)
  $desc = if ($intro) { $intro } else { Get-CleanText ([string](Get-Prop $ld 'description')) }
  $priceVals = @([regex]::Matches($main, '(?s)feature-item__price-value">(.*?)</span>') | ForEach-Object { Get-CleanText $_.Groups[1].Value })
  $price = Get-SchemaPrice $ld
  if (-not $price -and @($priceVals | Where-Object { $_ -match '^(?i)gratis' }).Count) { $price = 'Gratis' }
  if (-not $price -and $priceVals.Count) { $price = $priceVals[0] }
  $isFree = $price -eq 'Gratis'
  $cta = [regex]::Match($main, '(?s)<a\s+href="([^"]+)"[^>]*class="odp-contact-information__cta-button"[^>]*>(.*?)</a>')
  $ctaUrl = if ($cta.Success) { Remove-VgTracking (Resolve-Url $script:VgBase $cta.Groups[1].Value) } else { $null }
  $ctaText = if ($cta.Success) { Get-CleanText $cta.Groups[2].Value } else { '' }
  $wm = [regex]::Match($main, '(?s)contact-options__option--url">\s*<a\s+href="([^"]+)"')
  $webUrl = if ($wm.Success) { Remove-VgTracking (Resolve-Url $script:VgBase $wm.Groups[1].Value) } else { $null }
  $ticketCta = [bool]($ctaUrl -and $ctaText -match '(?i)ticket|kaart|reserveer|boek|bestel|meld je aan|aanmelden|inschrijven' -and (Test-VgSpecificUrl $ctaUrl))
  $ticketUrl = if ($ticketCta) { $ctaUrl } else { $null }
  $infoUrl = if (Test-VgSpecificUrl $webUrl) { $webUrl } elseif ((Test-VgSpecificUrl $ctaUrl) -and -not $ticketCta) { $ctaUrl } else { $Tile.Url }
  $checkUrls = @(@($webUrl, $ctaUrl) | Where-Object { Test-VgSpecificUrl $_ } | Select-Object -Unique)
  $image = if ($Tile.Image) { $Tile.Image } else { Get-SchemaImage $ld }
  $status = Get-VgStatus $main
  if (-not $status) { $status = $Tile.Status }
  $cat = Get-VgCategory $Tile.Tag $title

  # Data en tijden
  $occs = @(ConvertTo-VgOccurrences (Get-Prop $ld 'eventSchedule') | Sort-Object Start)
  if (-not $occs.Count) {
    $d = ConvertFrom-DutchDate $Tile.DateText
    if ($d) { $occs = @([pscustomobject]@{ Start = $d.Date; End = $null; NoTime = $true }) }
  }
  $inRange = @($occs | Where-Object { $_.Start -lt $To -and $(if ($_.End) { $_.End } else { $_.Start.Date.AddDays(1).AddSeconds(-1) }) -ge $From })
  if (-not $inRange.Count) { Write-SourceLog "geen datum in bereik: $($Tile.Title)"; return }
  $timed = @($inRange | Where-Object { -not $_.NoTime })
  $longish = @($inRange | Where-Object { $_.NoTime -or ($_.End -and ($_.End - $_.Start).TotalHours -ge 4) }).Count -eq $inRange.Count
  $allDay = ($timed.Count -eq 0) -or ($longish -and ($inRange.Count -ge 2 -or @('expo', 'evenement', 'actief', 'familie') -contains $cat))
  if ($cat -eq 'overig' -and $allDay -and $ctaUrl -match '^https?://(www\.)?kunstpuntgroningen\.nl') { $cat = 'expo' }

  # Standaard-beschikbaarheid (zonder doorklikken)
  $walkText = "$title $ctaUrl $desc" -match '(?i)\binloop\b|walk-?in|vrije toegang|vrij toegankelijk|gratis toegang|vrije inloop'
  $default = 'unknown'
  if ($isFree -and (-not $ticketCta -or $walkText)) { $default = 'walkin' }
  elseif ($cat -eq 'evenement' -and -not $price -and -not $ticketCta) { $default = 'walkin' }
  elseif ($ticketCta) { $default = 'available' }
  elseif ($price -and $allDay) { $default = 'available' }
  $follow = (-not $status) -and $checkUrls.Count -gt 0 -and ($ticketCta -or ($price -and -not $isFree) -or @('theater', 'muziek', 'comedy', 'uitgaan', 'lezing', 'workshop', 'sport') -contains $cat)
  $common = @{
    Title = $title; Venue = $venue; Address = $address; Category = $cat; Subcategory = $Tile.Tag
    Price = $price; Url = $infoUrl; TicketUrl = $ticketUrl; Image = $image; Description = $desc
  }
  $meta = @{ Status = $status; Default = $default; Follow = $follow; CheckUrls = $checkUrls; UrlKeys = @(@($ctaUrl, $webUrl) | Where-Object { $_ } | ForEach-Object { ConvertTo-VgUrlKey $_ }); WalkIn = ($default -eq 'walkin') }

  if ($allDay) {
    # Aaneengesloten reeksen dagen worden een doorlopend item (Start = eerste dag, End = laatste dag).
    $days = @($occs | ForEach-Object { $_.Start.Date } | Sort-Object -Unique)
    $ldEndText = [string](Get-Prop $ld 'endDate')
    $ldEnd = ConvertFrom-IsoDate $ldEndText
    if ($ldEnd -and $ldEnd.TimeOfDay.TotalMinutes -eq 0 -and $ldEndText -match 'T') { $ldEnd = $ldEnd.AddDays(-1) }
    $capped = @(Get-Prop $ld 'eventSchedule').Count -ge 30
    $runs = [System.Collections.Generic.List[object]]::new()
    $cur = $null
    foreach ($dd in $days) {
      if ($cur -and ($dd - $cur.Last).TotalDays -le 1) { $cur.Last = $dd }
      else { $cur = [pscustomobject]@{ First = $dd; Last = $dd }; $runs.Add($cur) }
    }
    foreach ($r in $runs) {
      if ($r.First -ge $To -or $r.Last -lt $From) { continue }
      $endDay = $r.Last
      if ($capped -and $r.Last -eq $days[-1] -and $ldEnd -and $ldEnd.Date -gt $endDay) { $endDay = $ldEnd.Date }
      $hours = Format-VgHours @($occs | Where-Object { $_.Start.Date -ge $r.First -and $_.Start.Date -le $r.Last -and $_.Start.Date -lt $To })
      $p = $common.Clone()
      $p.Start = $r.First; $p.AllDay = $true
      if ($endDay -gt $r.First) { $p.End = $endDay }
      if ($hours) { $p.Hours = $hours }
      $check = if ($r.First -lt $From.Date) { $From.Date } else { $r.First }
      [pscustomobject]@{ Params = $p; Meta = $meta; CheckDate = $check; LastDay = $r.Last; HasTime = $false; AllDay = $true; End = $null; Ongoing = $true }
    }
  }
  else {
    foreach ($o in $inRange) {
      $p = $common.Clone()
      $p.Start = $o.Start
      if ($o.NoTime) { $p.AllDay = $true } elseif ($o.End) { $p.End = $o.End }
      [pscustomobject]@{ Params = $p; Meta = $meta; CheckDate = $o.Start; LastDay = $o.Start.Date; HasTime = (-not $o.NoTime); AllDay = [bool]$o.NoTime; End = $o.End; Ongoing = $false }
    }
  }
}

function Get-SourceEvents {
  param([datetime]$From, [datetime]$To)
  $last = $To.AddDays(-1)
  $range = '{0}-{1}' -f $From.ToString('yyyy-MM-dd'), $last.ToString('yyyy-MM-dd')
  $followEnd = $From.Date.AddDays(2)
  $now = Get-NowNL

  # 1. Lijstpagina's
  $tiles = [System.Collections.Generic.List[object]]::new()
  $seen = @{}
  $total = 0; $pages = 1; $page = 1
  while ($page -le $pages -and $page -le 25) {
    $url = '{0}/nl/doen/uitgaan?calendar_range={1}&sort=name&order=asc&page={2}' -f $script:VgBase, $range, $page
    $html = Invoke-VgFetch $url
    if ($page -eq 1) {
      $cm = [regex]::Match($html, 'result-count__suffix">\s*\(\d+\s*t/m\s*\d+\s*van\s*(\d+)')
      if ($cm.Success) { $total = [int]$cm.Groups[1].Value; $pages = [int][math]::Ceiling($total / 24.0) }
      elseif ($html -notmatch 'tiles__tile') { throw "VisitGroningen: lijstpagina niet te lezen ($url)" }
    }
    foreach ($t in @(Get-VgTiles $html)) {
      if (-not $seen.ContainsKey($t.Id)) { $seen[$t.Id] = $true; $tiles.Add($t) }
    }
    $page++
  }
  if ($tiles.Count -eq 0 -and $total -gt 0) { throw "VisitGroningen: $total resultaten gemeld maar geen tegels gevonden (HTML veranderd?)" }
  $cand = @($tiles | Where-Object { -not $_.Place -or $script:VgCityPlaces -contains $_.Place.ToLowerInvariant() })
  Write-SourceLog ("lijst: {0} tegels (gemeld {1}), in de stad: {2}" -f $tiles.Count, $total, $cand.Count)

  # 2. Detailpagina's
  $pending = [System.Collections.Generic.List[object]]::new()
  foreach ($tile in $cand) {
    try { foreach ($x in @(Get-VgItem $tile $From $To)) { if ($x) { $pending.Add($x) } } }
    catch { Write-SourceLog "FOUT bij $($tile.Url): $($_.Exception.Message)" }
  }

  # 3. Doorklikken voor vandaag en morgen (vroegste eerst), daarna voor alle dagen al opgehaalde pagina's gebruiken
  foreach ($x in @($pending | Sort-Object CheckDate)) {
    $m = $x.Meta
    if ($m.Status -or -not $m.Follow -or $x.CheckDate -ge $followEnd) { continue }
    if ($x.AllDay -and -not $x.Params.TicketUrl) { continue }
    $over = if ($x.End) { $x.End } elseif ($x.HasTime) { $x.CheckDate.AddHours(2) } else { $x.LastDay.AddDays(1) }
    if ($over -le $now) { continue }
    foreach ($u in $m.CheckUrls) { [void](Get-VgPage $u) }
  }

  $done = @{}
  foreach ($x in $pending) {
    try {
      $m = $x.Meta
      $avail = $m.Default
      $note = $null
      if ($m.Status) {
        $avail = $m.Status
        if ($m.Status -eq 'limited') { $note = 'Beperkt aantal kaarten (VisitGroningen)' }
      }
      else {
        $found = $null; $via = $null
        foreach ($k in $m.UrlKeys) { if ($k -and $script:VgLdPool.ContainsKey($k)) { $found = $script:VgLdPool[$k]; $via = "JSON-LD $k"; break } }
        if (-not $found) {
          foreach ($u in $m.CheckUrls) {
            $pg = Get-VgPage $u -CacheOnly
            if (-not $pg) { continue }
            $noFallback = $x.AllDay -or ($x.CheckDate.Date -ge $followEnd)
            $r = Get-VgAvailabilityFromPage $pg $x.CheckDate $x.HasTime $noFallback
            if ($r) { $found = $r; $via = $u; break }
          }
        }
        if ($found) { Write-SourceLog ("beschikbaarheid {0:yyyy-MM-dd HH:mm} {1}: {2} via {3}" -f $x.CheckDate, $x.Params.Title, $found, $via) }
        if ($found -eq 'notfound') {
          if (-not $x.AllDay) { Write-SourceLog ("niet bij organisator op {0:yyyy-MM-dd}: {1}" -f $x.CheckDate, $x.Params.Title); continue }
          $found = $null
        }
        if ($found) {
          if ($m.WalkIn -and $found -eq 'available') { $found = 'walkin' }
          $avail = $found
        }
        elseif (-not $x.Ongoing -and $avail -ne 'walkin') {
          # Geen label op VisitGroningen en geen uitsluitsel bij organisator/ticketverkoper (of niet
          # doorgeklikt, na morgen): een ticketknop alleen is geen gecontroleerde beschikbaarheid.
          $avail = 'unknown'
          $note = 'Beschikbaarheid niet gecontroleerd'
        }
      }
      $p = $x.Params.Clone()
      $p.Availability = $avail
      if ($note) { $p.AvailabilityNote = $note }
      $dk = '{0}|{1}|{2}' -f $p.Title.ToLowerInvariant(), ([datetime]$p.Start).ToString('yyyy-MM-ddTHH:mm'), "$($p.Venue)".ToLowerInvariant()
      if ($done.ContainsKey($dk)) { continue }
      $done[$dk] = $true
      New-Event @p
    }
    catch { Write-SourceLog "FOUT bij uitvoer $($x.Params.Title): $($_.Exception.Message)" }
  }
  Write-SourceLog ("doorgeklikt: {0} pagina's" -f $script:VgFollowCount)
}
