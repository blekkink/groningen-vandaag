# sources/_website.ps1 - sjabloon voor een website uit toevoegen/websites.csv.
# collect.ps1 draait dit bestand een keer per regel, met $SourceArgs = die regel (hashtable met o.a.
# naam, url, soort, locatie, adres, categorie, beschikbaarheid en _id). De naam begint met _, dus
# het wordt niet als gewone bron opgepakt.
#
# Werkt voor websites die hun agenda in een standaardformaat aanbieden:
#   - iCalendar (.ics, webcal://, ?ical=1): Google Agenda, WordPress (The Events Calendar), Outlook
#   - schema.org-evenementen (JSON-LD) op de agendapagina: o.a. Stager-kaartverkoop, veel WordPress-sites
# soort = auto (standaard), ical of jsonld. Respecteert robots.txt. Vindt het niets bruikbaars, dan
# meldt de bron dat duidelijk (en zie je de website als "niet bereikbaar" onder Bronnen in de app).
$script:WebRow = if ($SourceArgs) { $SourceArgs } else { @{} }
$Source = @{
  Id       = $(if ($script:WebRow['_id']) { $script:WebRow['_id'] } else { 'web-test' })
  Name     = $(if ($script:WebRow['naam']) { $script:WebRow['naam'] } else { 'Website' })
  Url      = $script:WebRow['url']
  Priority = 8
}
$script:WebMaxChecks = 20
$script:WebChecks = 0
$script:WebPlaces = '(?i)groningen|haren|ten boer|hoogkerk|glimmen|onnen|noordlaren|meerstad|garmerwolde|thesinge|ten post|engelbert|middelbert|lewenborg|beijum|zuidwolde'

function Get-WebAvailability([string]$Url, [string]$Title, [string]$PageUrl) {
  # Detailpagina controleren (beperkt aantal), anders de standaard uit websites.csv, anders onbekend.
  $a = $null
  if ($Url -and $Url -ne $PageUrl -and $script:WebChecks -lt $script:WebMaxChecks) {
    $script:WebChecks++
    $a = Get-UrlAvailability -Url $Url -Title $Title -UseText
  }
  if (-not $a) { $a = ConvertTo-GvAvailability $script:WebRow['beschikbaarheid'] }
  if (-not $a) { $a = 'unknown' }
  return $a
}

function Get-WebICalEvents([string]$Text, [string]$PageUrl, [datetime]$From, [datetime]$To) {
  $cat = ConvertTo-GvCategory $script:WebRow['categorie']
  $items = @(ConvertFrom-ICal -Text $Text -From $From -To $To)
  Write-SourceLog "iCal: $($items.Count) keer in de periode"
  foreach ($o in $items) {
    try {
      $venue = $script:WebRow['locatie']
      $addr = $script:WebRow['adres']
      if ($o.Location) {
        $parts = @($o.Location.Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        if (-not $venue -and $parts.Count) { $venue = $parts[0] }
        if (-not $addr -and $parts.Count -gt 1) { $addr = $parts[1] }
        if ($o.Location -match '(?i)\b(online|zoom|teams|livestream)\b' -and -not $script:WebRow['locatie']) { continue }
      }
      $url = if (Test-GvUrl $o.Url) { $o.Url } else { $PageUrl }
      $avail = if ($o.Cancelled) { 'cancelled' } else { Get-WebAvailability -Url $(if (Test-GvUrl $o.Url) { $o.Url } else { $null }) -Title $o.Title -PageUrl $PageUrl }
      $p = @{ Title = $o.Title; Start = $o.Start; Venue = $venue; Address = $addr; Category = $cat; Availability = $avail; Url = $url; Description = $o.Description }
      if ($o.End) { $p.End = $o.End }
      if ($o.AllDay) { $p.AllDay = $true }
      New-Event @p
    }
    catch { Write-SourceLog "iCal-item overgeslagen ($($o.Title)): $($_.Exception.Message)" }
  }
}

function Get-WebJsonLdEvents([object[]]$Nodes, [string]$PageUrl, [datetime]$From, [datetime]$To) {
  $catRow = if ($script:WebRow['categorie']) { ConvertTo-GvCategory $script:WebRow['categorie'] } else { $null }
  foreach ($n in $Nodes) {
    try {
      $name = Get-CleanText ([string](Get-Prop $n 'name'))
      $startText = [string](Get-Prop $n 'startDate')
      $start = ConvertFrom-IsoDate $startText
      if (-not $name -or -not $start) { continue }
      $endText = [string](Get-Prop $n 'endDate')
      $end = if ($endText) { ConvertFrom-IsoDate $endText } else { $null }
      $allDay = $startText -match '^\d{4}-\d{2}-\d{2}$'
      $endCheck = if ($end -and $allDay) { $end.AddDays(1).AddSeconds(-1) } elseif ($end) { $end } elseif ($allDay) { $start.AddDays(1).AddSeconds(-1) } else { $null }
      if (-not (Test-InRange -Start $start -End $endCheck -From $From -To $To)) { continue }
      if ([string](Get-Prop $n 'eventAttendanceMode') -match 'OnlineEventAttendanceMode') { continue }
      $loc = @(Get-Prop $n 'location')[0]
      $locality = [string](Get-PropPath $loc 'address.addressLocality')
      if (-not $locality) { $addrText = Get-PropPath $loc 'address'; if ($addrText -is [string]) { $locality = $addrText } }
      if ($locality -and $locality -notmatch $script:WebPlaces) { Write-SourceLog "Buiten Groningen ($locality): $name"; continue }
      $cat = if ($catRow) { $catRow } else { Get-CategoryFromSchemaType $n 'overig' }
      $avail = Get-SchemaAvailability $n
      if (-not $avail) {
        $offer = @(Get-Prop $n 'offers')[0]
        $detail = Resolve-Url $PageUrl ([string](Get-Prop $offer 'url'))
        if (-not $detail) { $detail = Resolve-Url $PageUrl ([string](Get-Prop $n 'url')) }
        $avail = Get-WebAvailability -Url $detail -Title $name -PageUrl $PageUrl
      }
      ConvertFrom-SchemaEvent -Node $n -Category $cat -DefaultVenue $script:WebRow['locatie'] -DefaultAddress $script:WebRow['adres'] -BaseUrl $PageUrl -Availability $avail
    }
    catch { Write-SourceLog "Evenement overgeslagen: $($_.Exception.Message)" }
  }
}

function Get-WebDetailLinks([string]$Html, [string]$PageUrl) {
  # Links op de agendapagina die naar losse evenementpagina's lijken te gaan (zelfde website,
  # onder het pad van de agendapagina of met agenda/programma/event/... in het pad).
  $u = [Uri]$PageUrl
  $basePath = $u.AbsolutePath.TrimEnd('/')
  $seen = @{}
  foreach ($l in @(Get-Links -Html $Html -BaseUrl $PageUrl)) {
    if (-not $l.Url) { continue }
    try { $lu = [Uri]$l.Url } catch { continue }
    if ($lu.Host -ne $u.Host) { continue }
    $p = $lu.AbsolutePath.TrimEnd('/')
    if ($p -eq $basePath -or $p.Length -le 1) { continue }
    $isChild = $basePath.Length -gt 1 -and $p.StartsWith($basePath + '/')
    $looksEvent = $p -match '(?i)/(agenda|programma|events?|evenementen|evenement|activiteiten|activiteit|voorstellingen|voorstelling|concerten|concert|shows?|kalender|calendar)/[^/]+'
    if (-not ($isChild -or $looksEvent)) { continue }
    if ($p -match '(?i)/(page|pagina|categorie|category|categories|tag|tags|filter|zoeken|search|feed|wp-json|login|account|winkelwagen|cart)(/|$)|\.(jpe?g|png|gif|webp|pdf|ics|xml)$') { continue }
    if ($lu.Query -match '(?i)ical|page=|filter|sort=') { continue }
    $key = $lu.GetLeftPart([UriPartial]::Path)
    if ($seen.ContainsKey($key)) { continue }
    $seen[$key] = $true
    $key
  }
}

function Get-SourceEvents {
  param([datetime]$From, [datetime]$To)
  $url = ([string]$script:WebRow['url']).Trim() -replace '^webcal://', 'https://'
  if (-not (Test-GvUrl $url)) { throw "Geen geldige url in websites.csv: '$url'" }
  $soort = ConvertTo-GvKey $script:WebRow['soort']
  if (-not (Test-RobotsAllowed $url)) { throw 'robots.txt van deze website staat automatisch lezen niet toe' }
  $text = Invoke-Fetch -Url $url
  if ($text.TrimStart().StartsWith('BEGIN:VCALENDAR')) { return Get-WebICalEvents -Text $text -PageUrl $url -From $From -To $To }

  # 1. schema.org-evenementen op de agendapagina zelf
  $nodes = @()
  if ($soort -ne 'ical') { $nodes = @(Get-JsonLdEvents $text) }
  Write-SourceLog "JSON-LD: $($nodes.Count) evenementen op de pagina"

  # 2. een gelinkte iCal-agenda
  if ($nodes.Count -eq 0 -and $soort -ne 'jsonld') {
    $ics = Find-ICalLink $text $url
    if ($ics) {
      Write-SourceLog "iCal-link gevonden: $ics"
      if (-not (Test-RobotsAllowed $ics)) { throw "robots.txt staat het lezen van de agenda ($ics) niet toe" }
      $cal = Invoke-Fetch -Url $ics
      if ($cal.TrimStart().StartsWith('BEGIN:VCALENDAR')) { return Get-WebICalEvents -Text $cal -PageUrl $url -From $From -To $To }
    }
  }
  if ($soort -eq 'ical') { throw 'Geen iCal-agenda gevonden op dit adres.' }

  # 3. schema.org-evenementen op de losse evenementpagina's (eerste 25 links)
  if ($nodes.Count -eq 0) {
    $links = @(Get-WebDetailLinks $text $url | Select-Object -First 25)
    Write-SourceLog "Evenementpagina's om te bekijken: $($links.Count)"
    $list = [System.Collections.Generic.List[object]]::new()
    $seen = @{}
    $pagesWithData = 0
    $tried = 0
    foreach ($l in $links) {
      if ($pagesWithData -eq 0 -and $tried -ge 5) { Write-SourceLog 'Eerste 5 evenementpagina''s zonder schema.org-gegevens, gestopt'; break }
      if (-not (Test-RobotsAllowed $l)) { continue }
      $tried++
      try { $h = Invoke-Fetch -Url $l -TimeoutSec 25 } catch { Write-SourceLog "Overgeslagen: $l"; continue }
      $found = @(Get-JsonLdEvents $h)
      if ($found.Count) { $pagesWithData++ }
      foreach ($n in $found) {
        $k = [string](Get-Prop $n 'name') + '|' + [string](Get-Prop $n 'startDate')
        if ($seen.ContainsKey($k)) { continue }
        $seen[$k] = $true
        if (-not (Get-Prop $n 'url')) {
          # zonder eigen url: de pagina waar het op stond
          if ($n -is [System.Collections.IDictionary]) { $n['url'] = $l }
          else { $n | Add-Member -NotePropertyName url -NotePropertyValue $l -Force }
        }
        $list.Add($n)
      }
    }
    $nodes = $list.ToArray()
    Write-SourceLog "JSON-LD op evenementpagina's: $($nodes.Count) evenementen"
  }
  if ($nodes.Count -eq 0) {
    throw 'Geen agendagegevens gevonden: geen iCal-agenda en geen schema.org-evenementen op deze pagina of de evenementpagina''s. Voeg de evenementen los toe, of laat er een eigen bron voor maken.'
  }
  Get-WebJsonLdEvents -Nodes $nodes -PageUrl $url -From $From -To $To
}
