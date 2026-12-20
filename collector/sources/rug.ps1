# sources/rug.ps1 - Rijksuniversiteit Groningen: publieke activiteiten (oraties, publiekslezingen,
# Universiteitsmuseum, lezingenreeks Spraakmakende Boeken, Letteren Lounge).
# Werking:
#  1. Centrale RUG-agenda https://www.rug.nl/about-ug/latest-news/events/calendar/ : alle agenda-items
#     staan als JSON in <template id="filter-page-data">. Promoties, open dagen/voorlichting, webinars en
#     online, alumni-, personeels- en vakbijeenkomsten (congres, symposium, colloquium, workshop, cursus)
#     en items buiten de stad worden weggefilterd. Studium Generale-items slaan we over (bron sggroningen).
#  2. Lijstpagina's met schema.org-microdata: Universiteitsmuseum-activiteiten, Publieksacademies,
#     Letteren Lounge-agenda. Plus de programmatabel van de lezingenreeks Spraakmakende Boeken.
#  3. Voor kandidaten binnen het bereik: detailpagina (microdata met start/eind incl. tijdzone, locatie,
#     beschrijving) en de tekst over aanmelden en kosten.
# Beschikbaarheid uit de tekst van de detailpagina: 'vrij toegankelijk', 'niet aan of af te melden' -> walkin;
# 'aanmelden', 'registration', 'tickets' -> available ('Gratis, aanmelden verplicht'); 'vol', 'wachtlijst',
# 'aanmelding gesloten' of een verstreken aanmelddeadline -> soldout; 'verplaatst', 'geannuleerd' -> cancelled.
# Oraties zijn openbaar en gratis (aanmelden gevraagd). Museumactiviteiten: inbegrepen bij de museumentree.
$Source = @{ Id = 'rug'; Name = 'Rijksuniversiteit Groningen'; Url = 'https://www.rug.nl/about-ug/latest-news/events/calendar/'; Priority = 10 }

$script:RugCalendarUrl = 'https://www.rug.nl/about-ug/latest-news/events/calendar/'
$script:RugListPages = @(
  @{ Origin = 'museum'; Url = 'https://www.rug.nl/museum/whats-on/activities' },
  @{ Origin = 'publieksacademie'; Url = 'https://www.rug.nl/society-business/knowledge-and-learning/publieksacademies/' },
  @{ Origin = 'letteren'; Url = 'https://www.rug.nl/let/onze-faculteit/letteren-lounge/agenda/' }
)
$script:RugSpraakmakendUrl = 'https://www.rug.nl/society-business/knowledge-and-learning/spraakmakende-boeken/'
$script:RugMuseumTickets = 'https://museumtickets.rug.nl/nl/tickets'
$script:RugMaxDetails = 40

function Get-RugMicroEvents([string]$Html, [string]$BaseUrl) {
  # Alle schema.org/Event-microdata-blokken: meta-itemprops + zichtbare tekst/HTML van het blok.
  $out = [System.Collections.Generic.List[object]]::new()
  if (-not $Html) { return $out.ToArray() }
  $ms = [regex]::Matches($Html, '<div\b[^>]*itemtype="https?://schema\.org/Event"[^>]*>')
  for ($k = 0; $k -lt $ms.Count; $k++) {
    $s = $ms[$k].Index
    $e = if ($k + 1 -lt $ms.Count) { $ms[$k + 1].Index } else { $Html.Length }
    foreach ($stop in @('data-addsearch="exclude"', 'rug-site-tools', '<!--googleon')) {
      $x = $Html.IndexOf($stop, $s)
      if ($x -gt $s -and $x -lt $e) { $e = $x }
    }
    $blk = $Html.Substring($s, [Math]::Min($e - $s, 80000))
    $props = @{}
    foreach ($mm in [regex]::Matches($blk, '<meta\b[^>]*>')) {
      $ip = Get-Attr $mm.Value 'itemprop'
      if ($ip -and -not $props.ContainsKey($ip)) { $props[$ip] = Get-Attr $mm.Value 'content' }
    }
    if (-not $props['name'] -or -not $props['startDate']) { continue }
    $out.Add([pscustomobject]@{
        Name        = Get-CleanText $props['name']
        Url         = Resolve-Url $BaseUrl $props['url']
        StartText   = [string]$props['startDate']
        EndText     = [string]$props['endDate']
        Location    = Get-CleanText $props['location']
        Image       = Resolve-Url $BaseUrl $props['image']
        Description = Get-CleanText $props['description']
        BlockText   = ConvertTo-PlainText $blk
        BlockHtml   = $blk
      })
  }
  return $out.ToArray()
}

function Get-RugAttrListEvents([string]$Html, [string]$BaseUrl) {
  # Lijstvorm "<a class=h4>Titel</a> Wanneer: do 05-11-2026 19:30 - 21:00 Waar: Academiegebouw, ..." (o.a. Publieksacademies).
  $out = [System.Collections.Generic.List[object]]::new()
  if (-not $Html) { return $out.ToArray() }
  $rx = '<a\b[^>]*href="([^"]+)"[^>]*class="h4"[^>]*>(.*?)</a>\s*<div[^>]*rug-attributes--container[^>]*>(.*?)</div>'
  foreach ($m in [regex]::Matches($Html, $rx, 'Singleline')) {
    $attrs = $m.Groups[3].Value
    $when = Get-CleanText ([regex]::Match($attrs, '(?:Wanneer|When):</span>\s*<span[^>]*>(.*?)</span>', 'Singleline')).Groups[1].Value
    $where = Get-CleanText ([regex]::Match($attrs, '(?:Waar|Where):</span>\s*<span[^>]*>(.*?)</span>', 'Singleline')).Groups[1].Value
    $dm = [regex]::Match($when, '(\d{2})-(\d{2})-(\d{4})(?:\s+(\d{1,2}):(\d{2}))?(?:\s*-\s*(?:(\d{2})-(\d{2})-(\d{4})\s*)?(\d{1,2}):(\d{2}))?')
    if (-not $dm.Success) { continue }
    $g = $dm.Groups
    $s = '{0}-{1}-{2}' -f $g[3].Value, $g[2].Value, $g[1].Value
    if ($g[4].Success) { $s += ' {0:00}:{1}' -f [int]$g[4].Value, $g[5].Value }
    $e = $null
    if ($g[9].Success) {
      $ed = if ($g[6].Success) { '{0}-{1}-{2}' -f $g[8].Value, $g[7].Value, $g[6].Value } else { '{0}-{1}-{2}' -f $g[3].Value, $g[2].Value, $g[1].Value }
      $e = '{0} {1:00}:{2}' -f $ed, [int]$g[9].Value, $g[10].Value
    }
    $out.Add([pscustomobject]@{
        Name = Get-CleanText $m.Groups[2].Value; Url = Resolve-Url $BaseUrl $m.Groups[1].Value
        StartText = $s; EndText = $e; Location = $where; Image = $null; Description = ''
        BlockText = "$when $where"; BlockHtml = $m.Value
      })
  }
  return $out.ToArray()
}

function ConvertFrom-RugDate([string]$Text) {
  if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
  if ($Text.Trim() -match '^\d{4}-\d{2}-\d{2}') { return ConvertFrom-IsoDate $Text.Trim() }
  return ConvertFrom-DutchDate $Text
}

function Get-RugPlace([string]$Location) {
  # Geeft @(venue, adres)
  $loc = Get-CleanText $Location
  $known = @(
    @('(?i)academiegebouw|academy building|broerstraat 5|broerplein 5|offerhauszaal|geertsemazaal', 'Academiegebouw', 'Broerstraat 5, Groningen'),
    @('(?i)universiteitsmuseum|university museum', 'Universiteitsmuseum Groningen', "Oude Kijk in 't Jatstraat 7a, Groningen"),
    @('(?i)universiteitsbibliotheek|university (of groningen )?library|\bUB\b', 'Universiteitsbibliotheek', 'Broerstraat 4, Groningen'),
    @('(?i)harmoniegebouw|harmonie building|\bharmonie\b', 'Harmoniegebouw', "Oude Kijk in 't Jatstraat 26, Groningen"),
    @('(?i)faculty of philosophy|faculteit (der )?wijsbegeerte', 'Faculteit Wijsbegeerte', 'Oude Boteringestraat 52, Groningen'),
    @('(?i)\bumcg\b', 'UMCG', 'Hanzeplein 1, Groningen'),
    @('(?i)forum groningen|nieuwe markt 1\b', 'Forum Groningen', 'Nieuwe Markt 1, Groningen')
  )
  foreach ($k in $known) { if ($loc -match $k[0]) { return @($k[1], $k[2]) } }
  $parts = @($loc -split '\s*[,|]\s*' | Where-Object { $_ })
  $venue = if ($parts.Count) { $parts[0] -replace '(?i)^start bij\s+', '' } else { $loc }
  $street = @($parts | Select-Object -Skip 1 | Where-Object { $_ -match "^[A-Za-z][A-Za-z'\.\- ]+\s\d+[a-zA-Z]?\b" })[0]
  $address = $null
  if ($street) { $address = $street; if ($loc -notmatch '(?i)groningen') { $address += ', Groningen' } }
  return @($venue, $address)
}

function Test-RugExcluded([string]$Title, [string]$Link, [string]$Location, [string]$Text) {
  # Geeft een reden (tekst) als het item niet voor het algemene publiek in de stad is, anders $null.
  if ($Link -match '(?i)/studium-generale/' -or $Title -match '(?i)^studium generale\b') { return 'Studium Generale (eigen bron)' }
  if ($Title -match '(?i)\bpromotie\b|phd ceremony|phd defen[cs]e|promoveert|doctoral defen') { return 'promotie' }
  if ($Title -match '(?i)open dag|open day|opendag|open avond|masterweek|master.?s week|bachelorweek|een dag student|student for a day|meeloopdag|voorlichting|informatiesessie|information session|informatieavond|webklas|webinar|ucg live|minor ?market|studiekeuze') { return 'studievoorlichting/webinar' }
  if ($Link -match '(?i)/open-days/|/education/(bachelor|master)/|/voorlichting') { return 'studievoorlichting' }
  if ($Link -match '(?i)/alumni/' -or $Title -match '(?i)\balumni') { return 'alumni' }
  if ($Title -match '(?i)closure|sluiting|gesloten|themakast|theme cabinet') { return 'geen activiteit' }
  if ($Location -match '(?i)^\s*online\s*$' -or ($Title -match '(?i)\bonline\b' -and $Location -notmatch '(?i)groningen|academ')) { return 'online' }
  if ($Location -match '(?i)leeuwarden|frysl|wirdumerdijk|hong kong|nijmegen|amsterdam|utrecht|rotterdam|den haag|the hague|leiden|delft|brussel|baflo|drachten|assen|zwolle|emmen|roggebotstaete|dronten') { return 'buiten Groningen' }
  if ($Link -match '(?i)/congressen/|/business-school/') { return 'vakbijeenkomst/cursus' }
  $pro = '(?i)conferen|conference|congres|symposi|winter ?school|summer ?school|workshop|colloqui|seminar|training|cursus|\bcourse|research day|leergang|start programma|masterclass|pure for|graduate'
  $public = '(?i)publieksavond|publiekslezing|publieksacademie|iedereen is welkom|open voor publiek|open voor iedereen|open to the public|open to everyone|everyone is welcome|all are welcome|free and open to all'
  if ($Title -match $pro -and $Text -notmatch $public) { return 'vakbijeenkomst' }
  if ($Text -match '(?i)\b(our|ons|het|this|dit) (symposium|congres|conference|seminar)\b' -and $Text -notmatch $public) { return 'vakbijeenkomst' }
  if ($Text -match '(?i)members of the faculty|alleen voor medewerkers|only for staff|for staff only|staff members only|alleen voor studenten|only for students|students only|by invitation only|op uitnodiging|uitnodiging is persoonlijk|uitsluitend bedoeld voor|alleen voor genodigden|besloten bijeenkomst|internal event|voor promovendi|for phd (candidates|students) only') { return 'intern' }
  return $null
}

function Get-RugCategory([string]$Title, [string]$Text) {
  $t = $Title
  $r = $null
  if ($t -match '(?i)\boratie|inaugural|inauguratie|afscheidscollege|valedictory') { $r = @('lezing', 'Oratie') }
  elseif ($t -match '(?i)publieksacademie|publiekslezing|public lecture') { $r = @('lezing', 'Publiekslezing') }
  elseif ($t -match '(?i)concert|recital|\bkoor\b|orkest|orchestra|choir') { $r = @('muziek', 'Concert') }
  elseif ($t -match '(?i)tentoonstelling|expositie|exhibition') { $r = @('expo', 'Tentoonstelling') }
  elseif ($t -match '(?i)rondleiding|stadswandeling|wandeling|guided walk|guided tour') { $r = @('lezing', 'Rondleiding') }
  elseif ($t -match '(?i)kerstvakantie|herfstvakantie|voorjaarsvakantie|meivakantie|zomervakantie|kinderen|\bkids\b|familie|gezin') { $r = @('familie', 'Familieactiviteit') }
  elseif ($t -match '(?i)\bdebat|debate|discussie') { $r = @('lezing', 'Debat') }
  elseif ($t -match '(?i)\bfilm') { $r = @('film', 'Film') }
  else { $r = @('lezing', 'Lezing') }
  if ($Text -match '(?i)in het engels|in english|engelstalig|english.?spoken|wordt in het engels') { $r[1] = $r[1] + ' (Engels)' }
  return $r
}

function Get-RugPrice([string]$Title, [string]$Text) {
  $euro = [string][char]0x20AC
  $t = [string]$Text
  if ($t -match '(?i)entreebewijs|museumticket|museumentree|met een geldig toegangsbewijs') { return 'Museumentree' }
  if ($Title -match '(?i)\boratie|inaugural|afscheidscollege') { return 'Gratis' }
  $m = [regex]::Match($t, '(?:' + $euro + '|EUR|euro)\s*(\d+(?:[.,]\d{1,2})?)', 'IgnoreCase')
  if ($m.Success) {
    $v = ConvertTo-Number $m.Groups[1].Value
    if ($null -ne $v -and $v -gt 0) { return (Format-Price $v) }
  }
  if ($t -match '(?i)\bgratis\b|kosteloos|free of charge|free admission|free entrance|free entry|geen kosten|toegang is vrij|vrij toegankelijk|vrije toegang|admission is free|entrance is free|attendance is free|is free\b') { return 'Gratis' }
  return $null
}

function Get-RugAvailability([string]$Title, [string]$Text, [datetime]$Start) {
  # Geeft @(availability, note)
  $t = ("$Title`n$Text").ToLowerInvariant()
  if ($Title -match '(?i)verplaatst|geannuleerd|afgelast|cancelled|canceled|postponed|gaat niet door|vervalt') { return @('cancelled', 'Geannuleerd of verplaatst') }
  if ($t -match 'gaat niet door|is geannuleerd|is afgelast|wordt verplaatst|is verplaatst|has been cancelled|is cancelled|has been postponed') { return @('cancelled', 'Geannuleerd of verplaatst') }
  if ($t -match 'volgeboekt|fully booked|\bis vol\b|\bzijn vol\b|uitverkocht|sold out|maximum aantal (deelnemers|aanmeldingen|bezoekers) is bereikt|aanmelding is gesloten|registration (is )?closed|inschrijving is gesloten|wachtlijst|waiting ?list') { return @('soldout', 'Vol of aanmelding gesloten') }
  $dl = [regex]::Match($t, '(?:aanmelden|aanmelding|meld (?:je|u)|registr\w*|inschrijv\w*|sign up)[^.]{0,60}?(?:v[o\xF3]{2}r|uiterlijk|before|by|until)\s+((?:[a-z]+dag\s+)?\d{1,2}\s+[a-z]+(?:\s+\d{4})?)')
  if ($dl.Success) {
    $deadline = ConvertFrom-DutchDate $dl.Groups[1].Value -Reference $Start
    if ($deadline -and $deadline.Date -lt (Get-TodayNL)) { return @('soldout', 'Aanmelding gesloten') }
  }
  $free = ($t -match '\bgratis\b|kosteloos|free of charge|free admission|free entrance|free entry|geen kosten|toegang is vrij|vrij toegankelijk|vrije toegang|admission is free|entrance is free|attendance is free') -and ($t -notmatch 'gratis met een geldig')
  $noReg = $t -match 'niet aan of af te melden|niet aan- of af te melden|geen aanmelding|zonder aanmelding|aanmelden is niet nodig|aanmelden niet nodig|hoeft (je|u) (je|u|niet) (niet )?aan te melden|no registration|no need to register|registration is not required|vrije inloop|binnenlopen|walk-in|walk in|vrij toegankelijk|vrije toegang'
  $reg = $t -match 'aanmelden|aanmelding|aanmeldformulier|meld (je|u) (hier |nu |vooraf )?aan|registreren|registratie|register|registration|inschrijven|inschrijving|sign up|tickets?\b|kaarten|reserveren|reservering'
  if ($Title -match '(?i)\boratie|inaugural|afscheidscollege') {
    if ($t -match 'aanmelden is nog niet mogelijk|registration is not yet (open|possible)') { return @('available', 'Gratis en openbaar; aanmelden kan nog niet') }
    if ($reg) { return @('available', 'Gratis en openbaar; aanmelden gevraagd') }
    return @('walkin', 'Gratis en openbaar')
  }
  if ($t -match 'gratis met een geldig|entreebewijs|museumticket') { return @('available', 'Inbegrepen bij de museumentree') }
  if ($noReg) { return @('walkin', $(if ($free) { 'Gratis, aanmelden niet nodig' } else { 'Aanmelden niet nodig' })) }
  if ($reg) { return @('available', $(if ($free) { 'Gratis, aanmelden verplicht' } else { 'Aanmelden of kaartje vooraf' })) }
  if ($free) { return @('walkin', 'Gratis toegankelijk') }
  return @('unknown', $null)
}

function Get-RugTicketUrl([string]$BlockHtml, [string]$BaseUrl) {
  if (-not $BlockHtml) { return $null }
  foreach ($l in @(Get-Links -Html $BlockHtml -BaseUrl $BaseUrl)) {
    if ($l.Url -match '(?i)formdesk|aanmeld|register|registr|tickets?|inschrijv|eventbrite|stager' -or $l.Text -match '(?i)aanmeld|registr|inschrijv|tickets?|kaarten|sign up|meld (je|u)') {
      if ($l.Url -and $l.Url -notmatch '(?i)mailto:') { return $l.Url }
    }
  }
  return $null
}

function Get-RugMuseumHours([datetime]$Day, [string]$Text) {
  # Openingstijden Universiteitsmuseum (rug.nl/museum/visitor-information): di-vr 11-17, za-zo 12-17,
  # maandag dicht (behalve als de activiteitstekst die maandag als extra openingsdag noemt), feestdagen dicht.
  $d = $Day.Date
  if (@('12-25', '12-26', '12-31', '01-01', '04-27', '05-05') -contains $d.ToString('MM-dd', $script:Inv)) { return $null }
  if ($d.DayOfWeek -eq [DayOfWeek]::Monday) {
    $mn = @('januari', 'februari', 'maart', 'april', 'mei', 'juni', 'juli', 'augustus', 'september', 'oktober', 'november', 'december')[$d.Month - 1]
    if ([string]$Text -match ('(?i)maandag\s+' + $d.Day + '\s+' + $mn)) { return '11.00-17.00' }
    return $null
  }
  if ($d.DayOfWeek -eq [DayOfWeek]::Saturday -or $d.DayOfWeek -eq [DayOfWeek]::Sunday) { return '12.00-17.00' }
  return '11.00-17.00'
}

function Get-RugSpraakmakend([datetime]$From, [datetime]$To) {
  # Lezingenreeks over literatuur, Academiegebouw (Offerhauszaal), gratis en zonder aanmelden.
  $url = $script:RugSpraakmakendUrl
  $html = Invoke-Fetch -Url $url
  $plain = ConvertTo-PlainText $html
  $st = New-Object TimeSpan(19, 45, 0); $et = New-Object TimeSpan(21, 30, 0)
  $m1 = [regex]::Match($plain, '(?i)begint\s+normaal\s+op\s+\w+\s+om\s+(\d{1,2})[.:](\d{2})')
  if ($m1.Success) { $st = New-Object TimeSpan([int]$m1.Groups[1].Value, [int]$m1.Groups[2].Value, 0) }
  $m2 = [regex]::Match($plain, '(?i)duurt\s+tot\s+(?:ca\.?\s*)?(\d{1,2})[.:](\d{2})')
  if ($m2.Success) { $et = New-Object TimeSpan([int]$m2.Groups[1].Value, [int]$m2.Groups[2].Value, 0) }
  $noReg = $plain -match '(?i)niet aan of af te melden'
  # programmatabel: rijen met drie cellen waarvan de eerste een datum met jaartal is
  $rows = @([regex]::Matches($html, '<tr\b[^>]*>((?:(?!</?tr\b).)*?)</tr>', 'Singleline'))
  $nRows = 0
  foreach ($row in $rows) {
    try {
      $cells = @([regex]::Matches($row.Value, '<td\b[^>]*>(.*?)</td>', 'Singleline') | ForEach-Object { $_.Groups[1].Value })
      if ($cells.Count -lt 3) { continue }
      $dateText = Get-CleanText $cells[0]
      if ($dateText -notmatch '^\d{1,2}\s+[a-z]+\s+20\d{2}$') { continue }
      $nRows++
      $day = ConvertFrom-DutchDate $dateText
      if (-not $day) { continue }
      $start = $day.Date.Add($st); $end = $day.Date.Add($et)
      if (-not (Test-InRange -Start $start -End $end -From $From -To $To)) { continue }
      $segs = @([regex]::Split($cells[1], '<br\s*/?>|</p>\s*<p[^>]*>') | ForEach-Object { Get-CleanText $_ } | Where-Object { $_ })
      $book = @($segs | Where-Object { $_ -match ':' })[0]
      if (-not $book) { $book = $segs -join ' ' }
      $extra = @($segs | Where-Object { $_ -ne $book }) -join '. '
      $author = ''; $btitle = $book
      $bm = [regex]::Match($book, '^(.*?):\s*(.+)$')
      if ($bm.Success) { $author = $bm.Groups[1].Value.Trim(); $btitle = $bm.Groups[2].Value.Trim() }
      $short = ([regex]::Split($btitle, '\.\s|\s\('))[0].Trim()
      $speaker = Get-CleanText ([regex]::Split($cells[2], '(?i)<a\b'))[0]
      $abs = [regex]::Match($cells[2], '<a\b[^>]*href="([^"]*spraakmakende-boeken/[^"]+)"[^>]*>\s*Abstract', 'IgnoreCase')
      $evUrl = if ($abs.Success) { Resolve-Url $url $abs.Groups[1].Value } else { $url }
      $title = 'Spraakmakende Boeken: ' + $(if ($author) { "$author - $short" } else { $short })
      $desc = 'Lezing' + $(if ($speaker) { " door $speaker" } else { '' }) + " over '$short'" + $(if ($author) { " van $author" } else { '' }) + '.'
      if ($extra) { $desc += " $extra." }
      $desc += ' Ook te volgen als je het boek niet hebt gelezen.'
      $avail = if ($noReg) { 'walkin' } else { 'unknown' }
      New-Event -Title $title -Start $start -End $end -Venue 'Academiegebouw' -Address 'Broerstraat 5, Groningen' -Category 'lezing' `
        -Subcategory 'Lezing (literatuur)' -Price 'Gratis' -Availability $avail -AvailabilityNote 'Gratis, aanmelden niet nodig (Offerhauszaal)' `
        -Url $evUrl -Description $desc
    }
    catch { Write-SourceLog "Spraakmakende Boeken-rij overgeslagen: $($_.Exception.Message)" }
  }
  Write-SourceLog ('Spraakmakende Boeken: {0} programmarijen' -f $nRows)
}

function Get-SourceEvents {
  param([datetime]$From, [datetime]$To)

  $cands = [System.Collections.Generic.List[object]]::new()

  # 1. centrale agenda (hoofdlijst: fout = bronfout)
  $html = Invoke-Fetch -Url $script:RugCalendarUrl
  $m = [regex]::Match($html, '<template id="filter-page-data"[^>]*>(.*?)</template>', 'Singleline')
  if (-not $m.Success) { throw 'RUG-agenda: blok filter-page-data niet gevonden (pagina veranderd?)' }
  $data = ConvertFrom-JsonSafe $m.Groups[1].Value
  $items = @(Get-Prop $data 'filterPageData')
  Write-SourceLog ('Centrale agenda: {0} items' -f $items.Count)
  foreach ($it in $items) {
    try {
      $start = ConvertFrom-RugDate ([string](Get-PropPath $it 'facets.eventDate.value'))
      if (-not $start) { continue }
      $endText = [string](Get-PropPath $it 'facets.eventEnd.value')
      $end = if ($endText) { ConvertFrom-RugDate $endText } else { $null }
      $img = [string](Get-Prop $it 'image')
      if ($img -match 'placeholder') { $img = $null }
      $cands.Add([pscustomobject]@{
          Origin = 'agenda'; Title = Get-CleanText ([string](Get-Prop $it 'title')); Url = [string](Get-Prop $it 'link')
          Start = $start; End = $end; Location = Get-CleanText ([string](Get-Prop $it 'location'))
          Text = Get-CleanText ([string](Get-Prop $it 'text')); Image = (Resolve-Url 'https://www.rug.nl/' $img); BlockHtml = $null
        })
    }
    catch { Write-SourceLog "Agenda-item overgeslagen: $($_.Exception.Message)" }
  }

  # 2. lijstpagina's met microdata
  foreach ($lp in $script:RugListPages) {
    try {
      $lh = Invoke-Fetch -Url $lp.Url
      $mes = @(Get-RugMicroEvents $lh $lp.Url) + @(Get-RugAttrListEvents $lh $lp.Url)
      Write-SourceLog ('{0}: {1} items' -f $lp.Origin, $mes.Count)
      foreach ($me in $mes) {
        $start = ConvertFrom-RugDate $me.StartText
        if (-not $start) { continue }
        $cands.Add([pscustomobject]@{
            Origin = $lp.Origin; Title = $me.Name; Url = $me.Url; Start = $start
            End = $(if ($me.EndText) { ConvertFrom-RugDate $me.EndText } else { $null })
            Location = $me.Location; Text = ($me.Description + "`n" + $me.BlockText); Image = $me.Image; BlockHtml = $me.BlockHtml
          })
      }
    }
    catch { Write-SourceLog "Lijstpagina $($lp.Url) niet leesbaar: $($_.Exception.Message)" }
  }

  # 3. filteren, ontdubbelen, detailpagina's
  $seenUrl = @{}
  $seenKey = @{}
  $details = 0
  foreach ($c in $cands) {
    try {
      $endDay = if ($c.End) { $c.End.Date } else { $c.Start.Date }
      if ($c.Start.Date -ge $To -or $endDay -lt $From.Date) { continue }
      $why = Test-RugExcluded $c.Title $c.Url $c.Location $c.Text
      if ($why) { Write-SourceLog "Overgeslagen ($why): $($c.Title)"; continue }
      $nu = ([string]$c.Url).ToLowerInvariant() -replace '\?.*$', '' -replace '/+$', ''
      if ($nu -and $seenUrl.ContainsKey($nu)) { continue }
      if ($nu) { $seenUrl[$nu] = $true }

      $title = $c.Title; $start = $c.Start; $end = $c.End; $loc = $c.Location; $text = $c.Text
      $desc = $c.Text; $img = $c.Image; $blockHtml = $c.BlockHtml
      $allDay = $false
      if ($c.Url -match '^https?://(www\.)?rug\.nl/' -and $details -lt $script:RugMaxDetails) {
        try {
          $details++
          $dh = Invoke-Fetch -Url $c.Url
          $de = @(Get-RugMicroEvents $dh $c.Url) | Select-Object -First 1
          if ($de) {
            $ds = ConvertFrom-RugDate $de.StartText
            if ($ds) {
              $start = $ds
              $end = if ($de.EndText) { ConvertFrom-RugDate $de.EndText } else { $null }
              $allDay = ($de.StartText.Trim() -match '^\d{4}-\d{2}-\d{2}$')
            }
            if ($de.Location) { $loc = $de.Location }
            if ($de.Description) { $desc = $de.Description }
            if ($de.Image -and $de.Image -notmatch 'placeholder') { $img = $de.Image }
            $text = $de.Description + "`n" + $de.BlockText
            $blockHtml = $de.BlockHtml
          }
        }
        catch { Write-SourceLog "Detailpagina mislukt ($($c.Url)): $($_.Exception.Message)" }
      }
      elseif ($c.Start.TimeOfDay.TotalMinutes -eq 0) { $allDay = $true }

      # opnieuw filteren met de volledige tekst
      $why = Test-RugExcluded $title $c.Url $loc $text
      if ($why) { Write-SourceLog "Overgeslagen na detail ($why): $title"; continue }
      if (-not (Test-InRange -Start $start -End $(if ($end) { $end.Date.AddDays(1).AddSeconds(-1) } else { $null }) -From $From -To $To)) { continue }

      $desc = ([string]$desc -replace '^(?i)\s*(meer informatie|more information)\s+', '').Trim()
      $place = Get-RugPlace $loc
      $cat = Get-RugCategory $title $text
      $av = Get-RugAvailability $title $text $start
      $price = Get-RugPrice $title $text
      $ticket = Get-RugTicketUrl $blockHtml $c.Url
      if ($price -eq 'Museumentree' -and -not $ticket) { $ticket = $script:RugMuseumTickets }

      $key = $start.ToString('yyyyMMddHHmm', $script:Inv) + '|' + $place[0] + '|' + (([regex]::Match($title.ToLowerInvariant(), '[a-z]+')).Value)
      if ($seenKey.ContainsKey($key)) { continue }
      $seenKey[$key] = $true

      if ($allDay -and $c.Origin -eq 'museum') {
        # per dag dat het museum open is
        $lastDay = if ($end) { $end.Date } else { $start.Date }
        $d = if ($start.Date -lt $From.Date) { $From.Date } else { $start.Date }
        while ($d -le $lastDay -and $d -lt $To) {
          $hours = Get-RugMuseumHours $d $text
          if ($hours) {
            New-Event -Title $title -Start $d -AllDay -Hours $hours -Venue $place[0] -Address $place[1] -Category $cat[0] -Subcategory $cat[1] `
              -Price $price -Availability $av[0] -AvailabilityNote $av[1] -Url $c.Url -TicketUrl $ticket -Image $img -Description $desc
          }
          $d = $d.AddDays(1)
        }
        continue
      }
      if ($allDay) {
        New-Event -Title $title -Start $start.Date -End $(if ($end) { $end.Date } else { $null }) -AllDay -Venue $place[0] -Address $place[1] `
          -Category $cat[0] -Subcategory $cat[1] -Price $price -Availability $av[0] -AvailabilityNote $av[1] -Url $c.Url -TicketUrl $ticket -Image $img -Description $desc
      }
      else {
        New-Event -Title $title -Start $start -End $end -Venue $place[0] -Address $place[1] -Category $cat[0] -Subcategory $cat[1] `
          -Price $price -Availability $av[0] -AvailabilityNote $av[1] -Url $c.Url -TicketUrl $ticket -Image $img -Description $desc
      }
    }
    catch { Write-SourceLog "Item overgeslagen ($($c.Title)): $($_.Exception.Message)" }
  }

  # 4. Spraakmakende Boeken
  try { Get-RugSpraakmakend -From $From -To $To }
  catch { Write-SourceLog "Spraakmakende Boeken niet leesbaar: $($_.Exception.Message)" }
}
