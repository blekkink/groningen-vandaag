# sources/hanze.ps1 - Hanze hogeschool: publieke activiteiten van hanze.nl (lectorinstallaties, onderzoekslabs,
# presentaties), het Prins Claus Conservatorium (concerten, PCC Presents, masterclasses) en Academie Minerva.
# Werking: de drie sites gebruiken hetzelfde CMS met een JSON-lijst (services/...events-facetednavigation, met
# paginering). Studievoorlichting (open dagen, meeloopdagen, webinars, proefcolleges), congressen/symposia,
# leergangen, promoties, residencies en items buiten de stad worden weggefilterd. Voor elk item binnen het bereik
# wordt de detailpagina gelezen (blok 'event-facts': datum, tijden, locatie; daarna de tekst).
# Beschikbaarheid uit die tekst: 'gratis entree, reserveren is niet nodig' -> walkin; 'meld je aan', formulier,
# 'tickets' -> available (een aanmelddeadline die voorbij is -> soldout 'Aanmelding gesloten'); 'uitverkocht',
# 'vol', 'wachtlijst' -> soldout; 'geannuleerd' -> cancelled; 'aanmelden nog niet mogelijk' -> unknown.
# Staat er een kaartverkooplink naar een externe site (bijv. SPOT Groningen), dan bepaalt de JSON-LD van die
# pagina (offers.availability, prijs) de beschikbaarheid.
$Source = @{ Id = 'hanze'; Name = 'Hanze, Prins Claus Conservatorium en Academie Minerva'; Url = 'https://www.hanze.nl/nl/evenementen'; Priority = 10 }

$script:HzSites = @(
  @{ Key = 'hanze'; Org = 'Hanze'; Base = 'https://www.hanze.nl'; Api = 'https://www.hanze.nl/services/events-facetednavigation?language=nl&overview=1&mountalias=hanze-nl' },
  @{ Key = 'pcc'; Org = 'Prins Claus Conservatorium'; Base = 'https://www.prinsclausconservatorium.nl'; Api = 'https://www.prinsclausconservatorium.nl/nl/services/arts-events-facetednavigation?language=nl&overview=1&mountalias=pcc-new-nl' },
  @{ Key = 'minerva'; Org = 'Academie Minerva'; Base = 'https://www.academieminerva.nl'; Api = 'https://www.academieminerva.nl/nl/services/arts-events-facetednavigation?language=nl&overview=1&mountalias=minerva-new-nl' }
)
$script:HzMaxDetails = 70
$script:HzDash = '[-' + [char]0x2013 + [char]0x2014 + ']'
$script:HzMonths = '(jan(?:uari)?|feb(?:ruari)?|mrt|maart|apr(?:il)?|mei|jun(?:i)?|jul(?:i)?|aug(?:ustus)?|sep(?:t(?:ember)?)?|okt(?:ober)?|nov(?:ember)?|dec(?:ember)?)'

function Get-HzListItems($Site) {
  $out = [System.Collections.Generic.List[object]]::new()
  $page = 1; $pages = 1
  do {
    $url = $Site.Api
    if ($page -gt 1) { $url += "&page=$page" }
    $j = Invoke-FetchJson -Url $url
    if ($null -eq $j) { throw "geen JSON van $url" }
    $tp = Get-Prop $j 'totalPages'
    if ($tp) { $pages = [Math]::Min([int]$tp, 8) }
    foreach ($r in @(Get-Prop $j 'results')) { $out.Add($r) }
    $page++
  } while ($page -le $pages)
  return $out.ToArray()
}

function ConvertFrom-HzDate([string]$Text, $Reference) {
  if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
  $t = $Text.Trim()
  if ($t -match '^\d{4}-\d{2}-\d{2}') { return ConvertFrom-IsoDate $t }
  $m = [regex]::Match($t, '^(\d{2})-(\d{2})-(\d{4})$')   # PCC/Minerva-detail: MM-dd-yyyy
  if ($m.Success) { return ConvertFrom-IsoDate ('{0}-{1}-{2}' -f $m.Groups[3].Value, $m.Groups[1].Value, $m.Groups[2].Value) }
  if ($Reference) { return ConvertFrom-DutchDate $t -Reference $Reference }
  return ConvertFrom-DutchDate $t
}

function Test-HzExcluded([string]$Title, [string]$Url, [string]$Location, [string]$Text) {
  if ($Url -match '(?i)/studeren/|/voorlichtingen?/|/samenwerken/|/opleidingen/') { return 'studievoorlichting/samenwerking' }
  $study = "(?i)open ?dag|open avond|online|webinar|meeloopdag|voorlichting|informatieavond|informatiebijeenkomst|proefcollege|proefstuderen|masterweek|studiekeuze|keuzecollege|hanzexperience|minorenmarkt|girls'? ?day|ori(e|\xEB)ntatie|toelating|auditie|audition"
  if ($Title -match $study) { return 'studievoorlichting' }
  if ($Title -match '(?i)leergang|leergemeenschap|promotie|congres|symposium|conferentie|conference|research ?dag|kunstvak|artist in residence|residency|alumni|netwerkbijeenkomst|training|cursus') { return 'vakbijeenkomst/cursus' }
  if ($Location -match '(?i)leeuwarden|drachten|assen|zwolle|utrecht|amsterdam|rotterdam|den haag|emmen|meppel|heerenveen|sneek|hoogeveen|delfzijl|winschoten|veendam|stadskanaal|^\s*online\s*$|diverse locaties') { return 'buiten Groningen of geen vaste plek' }
  if ($Text -match '(?i)alleen voor (medewerkers|studenten|genodigden|leden)|op uitnodiging|besloten bijeenkomst|uitsluitend voor|only for (staff|students)|by invitation') { return 'intern' }
  return $null
}

function Get-HzDetail([string]$Url) {
  # Leest het event-facts-blok en de inhoud van een detailpagina.
  $html = Invoke-Fetch -Url $Url
  $i = $html.IndexOf('event-facts')
  if ($i -lt 0) { return $null }
  $e = $html.IndexOf('</main>', $i)
  if ($e -lt 0) { $e = $html.Length }
  $seg = $html.Substring($i, $e - $i)
  $k = $seg.IndexOf('section-tags-bottom')
  if ($k -gt 0) { $seg = $seg.Substring(0, $k) }
  $fe = $seg.IndexOf('</section>')
  $facts = if ($fe -gt 0) { $seg.Substring(0, $fe) } else { $seg }
  $content = if ($fe -gt 0) { $seg.Substring($fe) } else { '' }
  $r = @{ StartDate = $null; EndDate = $null; StartTime = $null; EndTime = $null; Location = $null; Tags = @(); Text = ''; ContentHtml = $content; Lead = '' }
  foreach ($m in [regex]::Matches($facts, '<time\b[^>]*datetime="([^"]+)"[^>]*>.*?</time>\s*<p>\s*([^<]+?)\s*</p>', 'Singleline')) {
    $v = $m.Groups[1].Value.Trim(); $lab = $m.Groups[2].Value.Trim().ToLowerInvariant()
    if ($lab -match 'eindtijd|end time') { $r.EndTime = $v }
    elseif ($lab -match 'starttijd|tijd|start time|time') { $r.StartTime = $v }
    elseif ($lab -match 'einddatum|end date') { $r.EndDate = $v }
    elseif ($lab -match 'datum|date') { $r.StartDate = $v }
  }
  $lm = [regex]::Match($facts, '<p\s+class="title"[^>]*>(.*?)</p>', 'Singleline')
  if ($lm.Success) { $r.Location = Get-CleanText $lm.Groups[1].Value }
  $r.Tags = @([regex]::Matches($seg, '<span class="label__text">(.*?)</span>', 'Singleline') | ForEach-Object { Get-CleanText $_.Groups[1].Value })
  $r.Text = ((ConvertTo-PlainText $content) -replace '[ \t]+', ' ').Trim()
  $lead = [regex]::Match($content, '<p class="markup--lead">(.*?)</p>', 'Singleline')
  if ($lead.Success) { $r.Lead = Get-CleanText $lead.Groups[1].Value }
  return $r
}

function Get-HzPlace([string]$Location, [string]$Text, [string]$SiteKey) {
  # Geeft @(venue, adres)
  $loc = Get-CleanText $Location
  $street = "([A-Z][A-Za-z\.'\- ]*?(?:straat|weg|plein|laan|singel|kade|dijk|markt|park|steeg|pad|wal|brink|hof|diep|plantsoen)\s+\d+[a-zA-Z]?)"
  if ((-not $loc -or $loc -notmatch '\d') -and $Text) {
    $tm = [regex]::Match($Text, '(?im)^\s*Locatie:\s*(.+?)\s*$')
    if ($tm.Success -and $tm.Groups[1].Value -match '\d') { $loc = $tm.Groups[1].Value.Trim() }
  }
  if (-not $loc) {
    if ($SiteKey -eq 'pcc') { return @('Prins Claus Conservatorium', 'Meeuwerderweg 1, Groningen') }
    if ($SiteKey -eq 'minerva') { return @('Academie Minerva', $null) }
    return @('Hanze', $null)
  }
  if ($loc -match '(?i)prins claus conservatorium|jazz ?club|andrea elkenbracht|kamermuziekzaal' -and $loc -notmatch '(?i)kunstpunt|oosterpoort|spot\b|forum') {
    $room = ($loc -replace '(?i),?\s*prins claus conservatorium\s*,?', '' -replace '(?i)groningen', '').Trim(' ', ',', '-')
    $venue = 'Prins Claus Conservatorium' + $(if ($room) { " ($room)" } else { '' })
    return @($venue, 'Meeuwerderweg 1, Groningen')
  }
  if ($loc -match '(?i)van olstborg') { return @('Hanze Van OlstBorg', 'Zernikeplein 7, Groningen') }
  $sm = [regex]::Match($loc, $street)
  $address = $null
  if ($sm.Success) { $address = $sm.Groups[1].Value.Trim(); if ($loc -notmatch '(?i)groningen') { $address += ', Groningen' } else { $address += ', Groningen' } }
  $parts = @([regex]::Split($loc, '\s+-\s+|\s*,\s*') | Where-Object { $_ -and $_ -notmatch '(?i)^groningen$' })
  $venue = if ($parts.Count) { $parts[0] } else { $loc }
  if ($parts.Count -gt 1 -and $parts[1] -notmatch '\d' -and $parts[1].Length -le 30) { $venue = "$venue ($($parts[1]))" }
  if ($venue -match '(?i)^tumult\b') { $venue = $venue -replace '(?i)\(groene zaal\)', '(Groene Zaal)' }
  return @($venue, $address)
}

function Get-HzAvailability([string]$Title, [string]$Text, [datetime]$Start) {
  # Geeft @(availability, note)
  $t = ("$Title`n$Text").ToLowerInvariant()
  if ($Title -match '(?i)geannuleerd|afgelast|verplaatst|gaat niet door|cancelled|canceled|postponed') { return @('cancelled', 'Geannuleerd of verplaatst') }
  if ($t -match 'gaat niet door|is geannuleerd|is afgelast|is verplaatst|wordt verplaatst|has been cancelled|is cancelled|has been postponed') { return @('cancelled', 'Geannuleerd of verplaatst') }
  if ($t -match 'uitverkocht|sold out|volgeboekt|fully booked|\bis vol\b|\bzit vol\b|aanmelding is gesloten|inschrijving is gesloten|registration (is )?closed|wachtlijst|waiting ?list') { return @('soldout', 'Vol of aanmelding gesloten') }
  $deadline = $null
  $dl = [regex]::Match($t, '(?:aanmelden|aanmelding|meld (?:je|u)|registr\w*|inschrijv\w*|sign up)[^.]{0,60}?(?:v[o\xF3]{2}r|uiterlijk|before|by|until)\s+((?:[a-z]+dag\s+)?\d{1,2}\s+[a-z]+(?:\s+\d{4})?)')
  if ($dl.Success) {
    $deadline = ConvertFrom-DutchDate $dl.Groups[1].Value -Reference $Start
    if ($deadline -and $deadline.Date -lt (Get-TodayNL)) { return @('soldout', 'Aanmelding gesloten') }
  }
  if ($t -match 'nog niet mogelijk om (je|u) aan te melden|aanmelden is nog niet mogelijk|aanmelding (opent|volgt)|meer informatie over de mogelijkheid tot aanmelding volgt|kaartverkoop (start|begint)|registration opens') { return @('unknown', 'Aanmelden kan nog niet') }
  $free = $t -match 'gratis|vrije toegang|vrij toegankelijk|free entrance|free admission|free entry|admission is free|toegang is gratis|entree is gratis|geen entree'
  $noReg = $t -match 'reserveren is niet nodig|reserveren niet nodig|aanmelden is niet nodig|aanmelden niet nodig|geen aanmelding|zonder aanmelding|vrije inloop|loop (gerust )?binnen|no registration|no need to register|registration is not required|toehoorders zijn welkom'
  $reg = $t -match 'aanmelden|aanmelding|meld (je|u)|inschrijven|registreren|registratie|reserveren|reserveer|tickets?\b|kaarten|kaartjes'
  $dlNote = if ($deadline) { ' (uiterlijk ' + $deadline.Day + ' ' + @('jan', 'feb', 'mrt', 'apr', 'mei', 'jun', 'jul', 'aug', 'sep', 'okt', 'nov', 'dec')[$deadline.Month - 1] + ')' } else { '' }
  if ($noReg) { return @('walkin', $(if ($free) { 'Gratis, reserveren niet nodig' } else { 'Reserveren niet nodig' })) }
  if ($reg) { return @('available', $(if ($free) { 'Gratis, aanmelden verplicht' + $dlNote } else { 'Kaartje of aanmelding vooraf' + $dlNote })) }
  if ($free) { return @('walkin', 'Gratis toegankelijk') }
  return @('unknown', $null)
}

function Get-HzPrice([string]$Title, [string]$Text) {
  $euro = [string][char]0x20AC
  $t = [string]$Text
  if ($t -match '(?i)gratis (entree|toegang)|entree is gratis|toegang is gratis|gratis toegankelijk|vrij toegankelijk|vrije toegang|free (entrance|admission|entry)|kosteloos|geen kosten') { return 'Gratis' }
  $m = [regex]::Match($t, '(?:' + $euro + '|EUR|euro)\s*(\d+(?:[.,]\d{1,2})?)', 'IgnoreCase')
  if ($m.Success) {
    $v = ConvertTo-Number $m.Groups[1].Value
    if ($null -ne $v -and $v -gt 0) { return (Format-Price $v) }
  }
  if ($t -match '(?i)\bgratis\b' -and $t -notmatch '(?i)gratis voor studenten|studenten gratis') { return 'Gratis' }
  if ($Title -match '(?i)lectorinstallatie|lectorale rede|oratie') { return 'Gratis' }
  return $null
}

function Get-HzLinks([string]$ContentHtml, [string]$Base) {
  # Geeft @{ Ticket = externe kaartverkooplink; Register = aanmeldlink }
  $r = @{ Ticket = $null; Register = $null }
  foreach ($l in @(Get-Links -Html $ContentHtml -BaseUrl $Base)) {
    $u = [string]$l.Url
    if (-not $u -or $u -match '(?i)^mailto:') { continue }
    if (-not $r.Ticket -and ($u -match '(?i)spotgroningen\.nl/programma/|stager\.co|eventbrite\.|ticketmaster\.|ticketkantoor|tickets?\.|/tickets?/|forum\.nl/|oosterpoort' -or ($l.Text -match '(?i)tickets?|kaarten|kaartjes|bestel' -and $u -notmatch '(?i)hanze\.nl|prinsclausconservatorium\.nl|academieminerva\.nl'))) { $r.Ticket = $u; continue }
    if (-not $r.Register -and ($u -match '(?i)formdesk|forms\.office|forms\.gle|aanmeld|inschrijf|register|registr' -or $l.Text -match '(?i)meld (je|u)|aanmeld|inschrijv|registr|sign up')) { $r.Register = $u }
  }
  return $r
}

function Get-HzExternal([string]$Url, [datetime]$Day) {
  # Beschikbaarheid en prijs uit de JSON-LD van een externe kaartverkooppagina: @(availability, price) of $null.
  try {
    $html = Invoke-Fetch -Url $Url -AllowHttpError
    if ($script:LastStatus -ge 400 -or -not $html) { return $null }
    $evs = @(Get-JsonLdEvents $html)
    if (-not $evs.Count) { return $null }
    $pick = $null
    foreach ($n in $evs) {
      $sd = ConvertFrom-IsoDate ([string](Get-Prop $n 'startDate'))
      if ($sd -and $sd.Date -eq $Day.Date) { $pick = $n; break }
    }
    if (-not $pick -and $evs.Count -eq 1) { $pick = $evs[0] }
    if (-not $pick) { return $null }
    return @((Get-SchemaAvailability $pick), (Get-SchemaPrice $pick))
  }
  catch { Write-SourceLog "Kaartpagina niet leesbaar ($Url): $($_.Exception.Message)"; return $null }
}

function Get-HzCategory([string]$Title, [string[]]$Tags, [string]$SiteKey) {
  $all = $Title + ' | ' + ($Tags -join ' | ')
  if ($Title -match '(?i)lectorinstallatie|lectorale rede|oratie|afscheidsrede') { return @('lezing', 'Lectorinstallatie') }
  if ($all -match '(?i)expositie|tentoonstelling|exhibition|eindexamen|graduation show|expo\b') { return @('expo', 'Expositie') }
  if ($all -match '(?i)masterclass|conducting') { return @('muziek', 'Masterclass') }
  if ($Title -match '(?i)workshop|\blab\b|research lab') { return @('workshop', 'Workshop') }
  if ($Title -match '(?i)onderzoek|research|lezing|lecture|talk|presentatie') { return @('lezing', 'Presentatie') }
  if ($SiteKey -eq 'pcc' -or $all -match '(?i)concert|jazz|klassiek|muziek|band|koor|ensemble|showcase') { return @('muziek', 'Concert') }
  if ($Title -match '(?i)festival') { return @('evenement', 'Festival') }
  if ($SiteKey -eq 'minerva') { return @('expo', 'Kunst') }
  return @('lezing', 'Bijeenkomst')
}

function Get-HzOccurrences([datetime]$Start, $End, [string]$Text) {
  # Meerdaagse items met tijden: per dag een voorstelling (tijden per dag uit de tekst als die er staan).
  $list = [System.Collections.Generic.List[object]]::new()
  if (-not $End -or ([datetime]$End).Date -eq $Start.Date -or (([datetime]$End).Date - $Start.Date).TotalDays -gt 7) {
    $list.Add(@($Start, $End)); return $list.ToArray()
  }
  $End = [datetime]$End
  $per = @{}
  $rx = '(\d{1,2})\s+' + $script:HzMonths + '(?:\s+(\d{4}))?\s*[(,]?\s*(?:van\s+)?(\d{1,2})[:.](\d{2})\s*(?:u|uur)?\s*(?:' + $script:HzDash + '|tot)\s*(\d{1,2})[:.](\d{2})'
  foreach ($m in [regex]::Matches([string]$Text, $rx, 'IgnoreCase')) {
    $d = ConvertFrom-DutchDate ('{0} {1} {2}' -f $m.Groups[1].Value, $m.Groups[2].Value, $m.Groups[3].Value).Trim() -Reference $Start
    if (-not $d -or $d.Date -lt $Start.Date -or $d.Date -gt $End.Date) { continue }
    $s = $d.Date.AddHours([int]$m.Groups[4].Value).AddMinutes([int]$m.Groups[5].Value)
    $e = $d.Date.AddHours([int]$m.Groups[6].Value).AddMinutes([int]$m.Groups[7].Value)
    $key = $d.Date.ToString('yyyyMMdd', $script:Inv)
    if ($per.ContainsKey($key)) {
      if ($s -lt $per[$key][0]) { $per[$key][0] = $s }
      if ($e -gt $per[$key][1]) { $per[$key][1] = $e }
    }
    else { $per[$key] = @($s, $e) }
  }
  if ($per.Count) {
    foreach ($k in ($per.Keys | Sort-Object)) { $list.Add($per[$k]) }
    return $list.ToArray()
  }
  $d = $Start.Date
  while ($d -le $End.Date) {
    $s = $d.Add($Start.TimeOfDay)
    $e = if ($End.TimeOfDay -gt $Start.TimeOfDay) { $d.Add($End.TimeOfDay) } else { $null }
    $list.Add(@($s, $e))
    $d = $d.AddDays(1)
  }
  return $list.ToArray()
}

function Get-HzDescription([string]$Lead, [string]$Text) {
  $src = if ($Lead) { $Lead } else { $Text }
  $src = ($src -replace '\s+', ' ').Trim()
  $sents = @([regex]::Split($src, '(?<=[.!?])\s+') | Where-Object { $_ })
  $d = ''
  foreach ($s in $sents) {
    if (($d + ' ' + $s).Length -gt 280 -and $d) { break }
    $d = ($d + ' ' + $s).Trim()
    if ($d.Length -gt 120) { break }
  }
  return $d
}

function Get-SourceEvents {
  param([datetime]$From, [datetime]$To)

  $cands = [System.Collections.Generic.List[object]]::new()
  $okSites = 0
  foreach ($site in $script:HzSites) {
    try {
      $items = @(Get-HzListItems $site)
      $okSites++
      Write-SourceLog ('{0}: {1} items in de lijst' -f $site.Key, $items.Count)
      foreach ($r in $items) {
        try {
          $title = Get-CleanText ([string](Get-Prop $r 'title'))
          $rel = [string](Get-Prop $r 'url')
          if (-not $title -or -not $rel) { continue }
          $sText = [string](Get-PropPath $r 'date.start')
          $eText = [string](Get-PropPath $r 'date.end')
          $start = ConvertFrom-HzDate $sText
          if (-not $start) { continue }
          $end = $null
          if ($eText) {
            if ($eText -notmatch '\d{4}' -and $sText -match '\d{4}') { $eText = $eText }
            $end = ConvertFrom-HzDate $eText $start
          }
          # hanze.nl: '09 mrt' - '18 mrt 2027' -> startjaar volgt het eindjaar
          if ($sText -notmatch '\d{4}' -and $end -and $start -gt $end) { $start = $start.AddYears(-1) }
          $cands.Add([pscustomobject]@{
              Site = $site; Title = $title; Url = (Resolve-Url ($site.Base + '/') $rel); Start = $start; End = $end
              HasTime = ($sText -match 'T\d{2}:\d{2}' -and $sText -notmatch 'T00:00'); Image = [string](Get-PropPath $r 'image.url')
            })
        }
        catch { Write-SourceLog "Lijstitem overgeslagen: $($_.Exception.Message)" }
      }
    }
    catch { Write-SourceLog "Lijst van $($site.Key) niet leesbaar: $($_.Exception.Message)" }
  }
  if ($okSites -eq 0) { throw 'Geen enkele Hanze/PCC/Minerva-evenementenlijst kon worden gelezen' }

  $seenUrl = @{}
  $seenKey = @{}
  $details = 0
  foreach ($c in $cands) {
    try {
      $endDay = if ($c.End) { $c.End.Date } else { $c.Start.Date }
      if ($c.Start.Date -ge $To -or $endDay -lt $From.Date) { continue }
      $why = Test-HzExcluded $c.Title $c.Url '' ''
      if ($why) { Write-SourceLog "Overgeslagen ($why): $($c.Title)"; continue }
      $multi = ($endDay -gt $c.Start.Date)
      $isExpo = ($c.Title -match '(?i)expositie|tentoonstelling|exhibition|eindexamen|graduation show|\bexpo\b')
      if ($multi -and -not $c.HasTime -and -not $isExpo -and $c.Site.Key -ne 'hanze') { Write-SourceLog "Overgeslagen (overkoepelend/doorlopend): $($c.Title)"; continue }
      if ($c.Title -match '(?i)\d+ dagen') { Write-SourceLog "Overgeslagen (overkoepelend programma): $($c.Title)"; continue }
      $nu = $c.Url.ToLowerInvariant()
      if ($seenUrl.ContainsKey($nu)) { continue }
      $seenUrl[$nu] = $true

      $det = $null
      if ($details -lt $script:HzMaxDetails) {
        $details++
        try { $det = Get-HzDetail $c.Url }
        catch { Write-SourceLog "Detailpagina mislukt ($($c.Url)): $($_.Exception.Message)" }
      }
      $text = if ($det) { $det.Text } else { '' }
      $loc = if ($det) { $det.Location } else { '' }
      $why = Test-HzExcluded $c.Title $c.Url $loc $text
      if ($why) { Write-SourceLog "Overgeslagen na detail ($why): $($c.Title)"; continue }

      # start/eind: lijst (PCC/Minerva hebben tijden), anders detailpagina (hanze.nl)
      $start = $c.Start; $end = $c.End
      if (-not $c.HasTime -and $det) {
        $sd = if ($det.StartDate) { ConvertFrom-HzDate $det.StartDate $c.Start } else { $null }
        if (-not $sd) { $sd = $c.Start.Date }
        $ed = if ($det.EndDate) { ConvertFrom-HzDate $det.EndDate $c.Start } elseif ($c.End) { $c.End.Date } else { $sd.Date }
        if ($det.StartTime -match '^(\d{1,2}):(\d{2})') {
          $start = $sd.Date.AddHours([int]$Matches[1]).AddMinutes([int]$Matches[2])
          $end = $null
          if ($det.EndTime -match '^(\d{1,2}):(\d{2})') { $end = $ed.Date.AddHours([int]$Matches[1]).AddMinutes([int]$Matches[2]) }
          elseif ($ed.Date -gt $sd.Date) { $end = $ed.Date }
        }
      }
      $allDay = ($start.TimeOfDay.TotalMinutes -eq 0 -and (-not $end -or ([datetime]$end).TimeOfDay.TotalMinutes -eq 0))

      $place = Get-HzPlace $loc $text $c.Site.Key
      $tags = if ($det) { @($det.Tags) } else { @() }
      $cat = Get-HzCategory $c.Title $tags $c.Site.Key
      if ($text -match '(?i)in het engels|in english|english spoken|engelstalig') { $cat[1] = $cat[1] + ' (Engels)' }
      $av = Get-HzAvailability $c.Title $text $start
      $price = Get-HzPrice $c.Title $text
      $links = if ($det) { Get-HzLinks $det.ContentHtml $c.Url } else { @{ Ticket = $null; Register = $null } }
      $ticket = if ($links.Ticket) { $links.Ticket } else { $links.Register }
      if ($links.Ticket -and $av[0] -ne 'cancelled') {
        $ext = Get-HzExternal $links.Ticket $start
        if ($ext -and $ext[0]) {
          $note = switch ($ext[0]) { 'soldout' { 'Uitverkocht' } 'limited' { 'Nog enkele kaarten' } 'cancelled' { 'Geannuleerd' } default { 'Kaarten via ' + ([uri]$links.Ticket).Host } }
          $av = @($ext[0], $note)
          if ($ext[1] -and -not $price) { $price = $ext[1] }
        }
        elseif ($av[0] -eq 'unknown' -or $av[0] -eq 'available') { $av = @($av[0], 'Kaarten via ' + ([uri]$links.Ticket).Host) }
      }
      if ($av[0] -eq 'available' -and -not $ticket -and $av[1] -match 'aanmelden' -and $text -match '(?i)e-?mail') { $av = @('available', $av[1] + ' (per e-mail)') }
      $desc = if ($det) { Get-HzDescription $det.Lead $det.Text } else { '' }
      $title = $c.Title

      if ($allDay) {
        $key = $title + '|' + $start.ToString('yyyyMMdd', $script:Inv) + '|' + $place[0]
        if ($seenKey.ContainsKey($key)) { continue }
        $seenKey[$key] = $true
        New-Event -Title $title -Start $start.Date -End $(if ($end) { ([datetime]$end).Date } else { $null }) -AllDay -Venue $place[0] -Address $place[1] `
          -Category $cat[0] -Subcategory $cat[1] -Price $price -Availability $av[0] -AvailabilityNote $av[1] -Url $c.Url -TicketUrl $ticket -Image $c.Image -Description $desc
        continue
      }
      foreach ($occ in @(Get-HzOccurrences $start $end $text)) {
        $s = [datetime]$occ[0]; $e = $occ[1]
        if (-not (Test-InRange -Start $s -End $e -From $From -To $To)) { continue }
        $t2 = $title
        $key = $t2 + '|' + $s.ToString('yyyyMMddHHmm', $script:Inv) + '|' + $place[0]
        if ($seenKey.ContainsKey($key)) { $t2 = "$title (2)"; $key = $t2 + '|' + $s.ToString('yyyyMMddHHmm', $script:Inv) + '|' + $place[0] }
        if ($seenKey.ContainsKey($key)) { continue }
        $seenKey[$key] = $true
        New-Event -Title $t2 -Start $s -End $e -Venue $place[0] -Address $place[1] -Category $cat[0] -Subcategory $cat[1] `
          -Price $price -Availability $av[0] -AvailabilityNote $av[1] -Url $c.Url -TicketUrl $ticket -Image $c.Image -Description $desc
      }
    }
    catch { Write-SourceLog "Item overgeslagen ($($c.Title)): $($_.Exception.Message)" }
  }
}
