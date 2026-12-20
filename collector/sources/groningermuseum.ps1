# sources/groningermuseum.ps1 - Groninger Museum (Museumeiland 1).
#   - Tentoonstellingen: /programma (Next.js; de ProgramItems met program_type EXHIBITION staan in de
#     self.__next_f-payload: titel, slug, from_date, to_date, afbeelding). Omschrijving van de detailpagina.
#   - Openingstijden: /plan-je-bezoek ("Dinsdag tot en met zondag 10-17 uur", "Maandag gesloten",
#     "gesloten op: Vrijdag 25 december ..."). Tentoonstellingen worden doorlopende events (AllDay) per reeks
#     aaneengesloten open dagen; vandaag telt niet meer mee na sluitingstijd.
#   - Activiteiten: /programma?type=EVENT. Op de detailpagina staan regels als
#     "Zaterdag 19 december: 14.00-15.30 uur, Workshop dromen" -> los event; per workshop staat
#     "Aanmelden: niet nodig, doorlopende inloop" (-> walkin) of "via het formulier" (-> unknown + toelichting).
#     Activiteiten zonder losse data (bijv. Toastie Cafe) worden doorlopend met hun eigen openingstijden.
#   Beschikbaarheid tentoonstellingen: 'available' (online tickets, geen tijdslots); gesloten dagen worden niet uitgegeven.
$Source = @{ Id = 'groningermuseum'; Name = 'Groninger Museum'; Url = 'https://www.groningermuseum.nl/programma'; Priority = 10 }

$script:GmBase = 'https://www.groningermuseum.nl'
$script:GmVenue = 'Groninger Museum'
$script:GmAddress = 'Museumeiland 1, Groningen'
$script:GmDefaultTicketUrl = 'https://tickets.groningermuseum.nl/nl/2025/tickets'
$script:GmDayNum = @{ 'maandag' = 1; 'dinsdag' = 2; 'woensdag' = 3; 'donderdag' = 4; 'vrijdag' = 5; 'zaterdag' = 6; 'zondag' = 7 }
$script:GmDayShort = @('', 'ma', 'di', 'wo', 'do', 'vr', 'za', 'zo')
$script:GmMonthShort = @('', 'jan', 'feb', 'mrt', 'apr', 'mei', 'jun', 'jul', 'aug', 'sep', 'okt', 'nov', 'dec')
$script:GmDash = '(?:-|' + [char]0x2013 + '|' + [char]0x2014 + '|tot|t/m)'

function Get-GmRscItems([string]$Html) {
  # Alle ProgramItem-objecten uit de Next.js-payload (self.__next_f.push([1,"..."])).
  $sb = New-Object System.Text.StringBuilder
  foreach ($m in [regex]::Matches($Html, 'self\.__next_f\.push\(\[1,"((?:[^"\\]|\\.)*)"\]\)')) {
    try { [void]$sb.Append([string](ConvertFrom-JsonSafe ('"' + $m.Groups[1].Value + '"'))) } catch { }
  }
  $rsc = $sb.ToString()
  $seen = @{}
  $idx = 0
  while (($idx = $rsc.IndexOf('{"__typename":"ProgramItem"', $idx)) -ge 0) {
    $raw = [GvText]::ExtractBalanced($rsc, $idx)
    $idx += 20
    if (-not $raw) { continue }
    try { $it = ConvertFrom-JsonSafe $raw } catch { continue }
    $id = [string](Get-Prop $it '_id')
    if (-not $id) { $id = [string](Get-Prop $it '_slug') }
    if (-not $id -or $seen.ContainsKey($id)) { continue }
    $seen[$id] = $true
    $it
  }
}

function Format-GmTime([string]$H, [string]$M) {
  $mm = if ($M) { $M } else { '00' }
  return ('{0}.{1}' -f [int]$H, $mm)
}

function Get-GmOpeningHours([string]$Text) {
  # Leest het blok "Openingstijden" van Plan je bezoek.
  $res = [pscustomobject]@{ Week = @{}; Closed = @{}; ExtraOpen = @{}; Summary = ''; Parsed = $false }
  $i = $Text.IndexOf('Openingstijden')
  if ($i -ge 0) {
    $block = $Text.Substring($i + 14, [Math]::Min(1500, $Text.Length - $i - 14))
    $stop = [regex]::Match($block, '(?i)entreeprijzen|photo:|foto:|museumwinkel')
    if ($stop.Success) { $block = $block.Substring(0, $stop.Index) }
    $days = 'maandag|dinsdag|woensdag|donderdag|vrijdag|zaterdag|zondag'
    $timeRx = '(\d{1,2})(?:[.:](\d{2}))?\s*' + $script:GmDash + '\s*(\d{1,2})(?:[.:](\d{2}))?\s*(?:uur|u\b)'
    $inClosed = $false
    foreach ($line in ($block -split "`n")) {
      $l = $line.Trim().ToLowerInvariant()
      if (-not $l) { continue }
      $tm = [regex]::Match($l, $timeRx)
      $hours = if ($tm.Success) { (Format-GmTime $tm.Groups[1].Value $tm.Groups[2].Value) + '-' + (Format-GmTime $tm.Groups[3].Value $tm.Groups[4].Value) } else { $null }
      $date = $null
      if ($l -match '\b\d{1,2}\s+(januari|februari|maart|april|mei|juni|juli|augustus|september|oktober|november|december|jan|feb|mrt|apr|jun|jul|aug|sep|okt|nov|dec)\b') { $date = ConvertFrom-DutchDate $l }
      if ($date) {
        $d = $date.Date
        if ($l -match 'gesloten' -or ($inClosed -and $l -notmatch '\b(open|geopend)\b')) { $res.Closed[$d] = $true }
        elseif ($l -match '\b(open|geopend)\b') { $res.ExtraOpen[$d] = $hours }
        continue
      }
      if ($l -match 'gesloten op|gesloten tijdens|gesloten:') { $inClosed = $true; continue }
      $rm = [regex]::Match($l, "^($days)\s+(?:tot en met|t/m|-|" + [char]0x2013 + ")\s+($days)\b")
      if ($rm.Success -and $hours) {
        $a = $script:GmDayNum[$rm.Groups[1].Value]; $b = $script:GmDayNum[$rm.Groups[2].Value]
        $n = $a
        for ($k = 0; $k -lt 7; $k++) {
          $res.Week[$n] = $hours
          if ($n -eq $b) { break }
          $n = ($n % 7) + 1
        }
        $res.Parsed = $true
        continue
      }
      $dm = [regex]::Matches($l, "\b($days)\b")
      if ($dm.Count -gt 0) {
        if ($l -match 'gesloten') { foreach ($x in $dm) { $res.Week[$script:GmDayNum[$x.Groups[1].Value]] = $null }; continue }
        if ($hours) { foreach ($x in $dm) { $res.Week[$script:GmDayNum[$x.Groups[1].Value]] = $hours }; $res.Parsed = $true }
      }
    }
  }
  if (-not $res.Parsed) {
    Write-SourceLog 'Openingstijden niet gevonden op Plan je bezoek; standaard di t/m zo 10.00-17.00 aangenomen'
    foreach ($n in 2..7) { $res.Week[$n] = '10.00-17.00' }
  }
  # Samenvatting, bijv. "di t/m zo 10.00-17.00"
  $parts = New-Object System.Collections.Generic.List[string]
  $n = 1
  while ($n -le 7) {
    $h = $res.Week[$n]
    if (-not $h) { $n++; continue }
    $e = $n
    while ($e -lt 7 -and $res.Week[$e + 1] -eq $h) { $e++ }
    if ($e -eq $n) { $parts.Add(('{0} {1}' -f $script:GmDayShort[$n], $h)) }
    elseif ($e -eq $n + 1) { $parts.Add(('{0} en {1} {2}' -f $script:GmDayShort[$n], $script:GmDayShort[$e], $h)) }
    else { $parts.Add(('{0} t/m {1} {2}' -f $script:GmDayShort[$n], $script:GmDayShort[$e], $h)) }
    $n = $e + 1
  }
  $res.Summary = $parts -join ', '
  return $res
}

function Get-GmDayHours($Hours, [datetime]$Date) {
  # Openingstijden van het museum op een datum, of $null als het dicht is.
  $d = $Date.Date
  if ($Hours.Closed.ContainsKey($d)) { return $null }
  if ($Hours.ExtraOpen.ContainsKey($d)) {
    $x = $Hours.ExtraOpen[$d]
    if ($x) { return $x }
  }
  $n = [int]$d.DayOfWeek
  if ($n -eq 0) { $n = 7 }
  $h = $Hours.Week[$n]
  if (-not $h -and $Hours.ExtraOpen.ContainsKey($d)) { $h = '10.00-17.00' }
  return $h
}

function Get-GmClosingTime([datetime]$Date, [string]$HoursText) {
  $m = [regex]::Match([string]$HoursText, '(\d{1,2})[.:](\d{2})\s*$')
  if (-not $m.Success) { return $Date.Date.AddHours(17) }
  return $Date.Date.AddHours([int]$m.Groups[1].Value).AddMinutes([int]$m.Groups[2].Value)
}

function Get-GmOpenRuns($Hours, [datetime]$From, [datetime]$To, $ItemFrom, $ItemTo, [string]$OwnHours) {
  # Reeksen aaneengesloten dagen waarop het museum open is (binnen bereik en looptijd van het item).
  # Vandaag telt niet meer mee als de sluitingstijd (van het museum of het item) al voorbij is.
  $now = Get-NowNL
  $runs = [System.Collections.Generic.List[object]]::new()
  $cur = $null
  for ($d = $From.Date; $d -lt $To; $d = $d.AddDays(1)) {
    $open = Get-GmDayHours $Hours $d
    $ok = [bool]$open
    if ($ok -and $ItemFrom -and $d -lt $ItemFrom) { $ok = $false }
    if ($ok -and $ItemTo -and $d -gt $ItemTo) { $ok = $false }
    if ($ok -and $d -eq $now.Date) {
      $closeText = if ($OwnHours) { $OwnHours } else { $open }
      if ($now -ge (Get-GmClosingTime $d $closeText)) { $ok = $false }
    }
    if (-not $ok) { $cur = $null; continue }
    if ($null -eq $cur) { $cur = [pscustomobject]@{ First = $d; Last = $d }; $runs.Add($cur) } else { $cur.Last = $d }
  }
  return $runs.ToArray()
}

function Format-GmDate([datetime]$D) {
  $n = [int]$D.DayOfWeek
  if ($n -eq 0) { $n = 7 }
  return ('{0} {1} {2}' -f $script:GmDayShort[$n], $D.Day, $script:GmMonthShort[$D.Month])
}

function Get-GmHoursText($Hours, [datetime]$First, [datetime]$Last) {
  # "di t/m zo 10.00-17.00" plus afwijkende dagen binnen de reeks.
  $txt = $Hours.Summary
  $extra = @(foreach ($k in $Hours.ExtraOpen.Keys) { if ($k -ge $First -and $k -le $Last) { $k } }) | Sort-Object
  if ($extra.Count) { $txt += '; ook open ' + (($extra | ForEach-Object { Format-GmDate $_ }) -join ', ') }
  return $txt
}

function Get-GmPageLines([string]$Html) {
  # Inhoudsregels van een pagina (tussen de kopnavigatie en de voettekst).
  $t = ConvertTo-PlainText $Html
  $lines = @($t -split "`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ })
  $start = 0
  for ($i = 0; $i -lt [Math]::Min($lines.Count, 40); $i++) { if ($lines[$i] -eq 'Tickets') { $start = $i + 1; break } }
  $end = $lines.Count
  for ($i = $start; $i -lt $lines.Count; $i++) {
    if ($lines[$i] -eq 'Plan je bezoek' -and $i + 1 -lt $lines.Count -and $lines[$i + 1] -match '^Groepen') { $end = $i; break }
  }
  if ($end -le $start) { return @() }
  return @($lines[$start..($end - 1)])
}

function Get-GmFirstSentences([string]$Text, [int]$Max = 260) {
  $t = Get-CleanText $Text
  if (-not $t) { return $null }
  $res = ''
  $n = 0
  foreach ($s in [regex]::Split($t, '(?<=[.!?])\s+')) {
    if ($res -and ($res.Length + $s.Length + 1) -gt $Max) { break }
    $res = ($res + ' ' + $s).Trim()
    $n++
    if ($n -ge 2) { break }
  }
  if (-not $res) { $res = $t }
  return $res
}

function Get-GmIntro([string[]]$Lines) {
  # Eerste echte alinea (geen fotobijschrift); bij tentoonstellingen die na "OVER DE TENTOONSTELLING".
  for ($i = 0; $i -lt $Lines.Count; $i++) {
    if ($Lines[$i] -match '(?i)^over de tentoonstelling') {
      for ($j = $i + 1; $j -lt $Lines.Count; $j++) { if ($Lines[$j].Length -ge 80) { return (Get-GmFirstSentences $Lines[$j]) } }
    }
  }
  foreach ($l in $Lines) {
    if ($l.Length -lt 90) { continue }
    if ($l -match '(?i)photo:|foto:|courtesy|\xA9|collectie groninger museum|exhibition view') { continue }
    return (Get-GmFirstSentences $l)
  }
  return $null
}

function Get-SourceEvents {
  param([datetime]$From, [datetime]$To)
  $now = Get-NowNL

  # 1. Programma: tentoonstellingen (+ educatie) en activiteiten
  $html = Invoke-Fetch -Url ($script:GmBase + '/programma')
  $items = [System.Collections.Generic.List[object]]::new()
  foreach ($x in @(Get-GmRscItems $html)) { $items.Add($x) }
  if (-not @($items | Where-Object { (Get-Prop $_ 'program_type') -eq 'EXHIBITION' }).Count) {
    throw 'Groninger Museum: geen tentoonstellingen (ProgramItem/EXHIBITION) gevonden op /programma'
  }
  $ticketUrl = $script:GmDefaultTicketUrl
  $tm = [regex]::Match($html, 'href="(https://tickets\.groningermuseum\.nl/[^"]+)"')
  if ($tm.Success) { $ticketUrl = [System.Net.WebUtility]::HtmlDecode($tm.Groups[1].Value) }
  try {
    $evHtml = Invoke-Fetch -Url ($script:GmBase + '/programma?type=EVENT')
    $ids = @{}
    foreach ($x in $items) { $ids[[string](Get-Prop $x '_id')] = $true }
    foreach ($x in @(Get-GmRscItems $evHtml)) { if (-not $ids.ContainsKey([string](Get-Prop $x '_id'))) { $items.Add($x) } }
  }
  catch { Write-SourceLog "Activiteiten niet opgehaald: $($_.Exception.Message)" }

  # 2. Openingstijden en entreeprijs
  $hours = $null
  $price = $null
  try {
    $visitText = ConvertTo-PlainText (Invoke-Fetch -Url ($script:GmBase + '/plan-je-bezoek'))
    $hours = Get-GmOpeningHours $visitText
    $pm = [regex]::Match($visitText, '(?i)volwassenen\s*\S?\s*(\d{1,3}[,.]\d{2})')
    if ($pm.Success) {
      $price = Format-Price (ConvertTo-Number $pm.Groups[1].Value)
      if ($visitText -match '(?i)t/m 18 jaar') { $price += ' (t/m 18 jaar gratis)' }
    }
  }
  catch {
    Write-SourceLog "Plan je bezoek niet opgehaald: $($_.Exception.Message)"
    $hours = Get-GmOpeningHours ''
  }
  Write-SourceLog ("Openingstijden: {0}; gesloten: {1}" -f $hours.Summary, ((@($hours.Closed.Keys) | Sort-Object | ForEach-Object { $_.ToString('yyyy-MM-dd') }) -join ', '))

  foreach ($it in $items) {
    $type = [string](Get-Prop $it 'program_type')
    $slug = [string](Get-Prop $it '_slug')
    $title = Get-CleanText ([string](Get-Prop $it 'title'))
    if (-not $title -or -not $slug) { continue }
    try {
      $itFrom = ConvertFrom-IsoDate ([string](Get-Prop $it 'from_date'))
      $itTo = ConvertFrom-IsoDate ([string](Get-Prop $it 'to_date'))
      if ($itFrom -and $itFrom -ge $To) { continue }
      if ($itTo -and $itTo -lt $From.Date) { continue }
      $url = '{0}/{1}' -f $script:GmBase, $slug
      $img = [string](Get-PropPath $it 'image.url')
      $subtitle = Get-CleanText ([string](Get-Prop $it 'subtitle'))

      if ($type -eq 'EXHIBITION') {
        $runs = @(Get-GmOpenRuns $hours $From $To $itFrom $itTo $null)
        if (-not $runs.Count) { continue }
        $desc = $null
        try { $desc = Get-GmIntro (Get-GmPageLines (Invoke-Fetch -Url $url)) } catch { Write-SourceLog "Detail $slug niet opgehaald: $($_.Exception.Message)" }
        if (-not $desc) { $desc = $subtitle }
        elseif ($subtitle) { $desc = $subtitle + '. ' + $desc }
        $note = $null
        if ($itTo -and $itTo -lt $To) { $note = 'Laatste dagen: t/m ' + (Format-GmDate $itTo) }
        foreach ($run in $runs) {
          New-Event -Title $title -Start $run.First -End $run.Last -AllDay -Hours (Get-GmHoursText $hours $run.First $run.Last) `
            -Venue $script:GmVenue -Address $script:GmAddress -Category 'expo' -Subcategory 'Tentoonstelling' -Price $price `
            -Availability 'available' -AvailabilityNote $note -Url $url -TicketUrl $ticketUrl -Image $img -Description $desc
        }
        continue
      }
      if ($type -ne 'EVENT') { continue }   # EDUCATION = vooral schoolprogramma's / mediatours, geen los uitje

      # Activiteit: detailpagina met losse data, of doorlopend met eigen tijden
      $lines = @(Get-GmPageLines (Invoke-Fetch -Url $url))
      $intro = Get-GmIntro $lines
      $rx = '^(?:(?:maandag|dinsdag|woensdag|donderdag|vrijdag|zaterdag|zondag)\s+)?(\d{1,2}\s+[a-z]+(?:\s+\d{4})?)\s*:\s*(\d{1,2})[.:](\d{2})\s*' + $script:GmDash + '\s*(\d{1,2})[.:](\d{2})\s*uur\s*,?\s*(.*)$'
      $progLines = [System.Collections.Generic.List[object]]::new()
      $lastProg = -1
      for ($i = 0; $i -lt $lines.Count; $i++) {
        $m = [regex]::Match($lines[$i], $rx, 'IgnoreCase')
        if (-not $m.Success) { continue }
        $d = ConvertFrom-DutchDate $m.Groups[1].Value
        if (-not $d) { continue }
        $progLines.Add([pscustomobject]@{
            Start = $d.Date.AddHours([int]$m.Groups[2].Value).AddMinutes([int]$m.Groups[3].Value)
            End   = $d.Date.AddHours([int]$m.Groups[4].Value).AddMinutes([int]$m.Groups[5].Value)
            Name  = (Get-CleanText $m.Groups[6].Value)
          })
        $lastProg = $i
      }
      if ($progLines.Count) {
        $names = @($progLines | ForEach-Object { $_.Name } | Where-Object { $_ } | Select-Object -Unique)
        foreach ($pl in $progLines) {
          if ($pl.Start -lt $From -or $pl.Start -ge $To -or $pl.End -lt $now) { continue }
          if (-not (Get-GmDayHours $hours $pl.Start)) { Write-SourceLog "Activiteit op gesloten dag overgeslagen: $($pl.Name) $($pl.Start)"; continue }
          # Bijbehorende sectie: kop die met de naam begint, met omschrijving en "Aanmelden:"
          $head = $null; $sdesc = $null; $reg = $null
          for ($i = $lastProg + 1; $i -lt $lines.Count; $i++) {
            if ($pl.Name -and $lines[$i].StartsWith($pl.Name, [StringComparison]::OrdinalIgnoreCase)) {
              $head = $lines[$i]
              for ($j = $i + 1; $j -lt $lines.Count; $j++) {
                $lj = $lines[$j]
                if (@($names | Where-Object { $_ -ne $pl.Name -and $lj.StartsWith($_, [StringComparison]::OrdinalIgnoreCase) }).Count) { break }
                if (-not $sdesc -and $lj.Length -ge 60 -and $lj -notmatch '^(?i)(aantal|locatie|aanmelden)') { $sdesc = $lj }
                if ($lj -match '^(?i)aanmelden\s*:') { $reg = $lj }
              }
              break
            }
          }
          $evTitle = if ($head -and $head.Length -le 80) { $head } else { $pl.Name }
          if (-not $evTitle) { $evTitle = $title }
          $avail = 'unknown'; $note = $null; $tUrl = $url
          if ($reg -match '(?i)niet nodig|inloop|binnenlopen' -or (-not $reg -and $pl.Name -match '(?i)inloop')) {
            $avail = 'walkin'; $note = 'Vrije inloop, wel museumticket nodig (t/m 18 jaar gratis)'; $tUrl = $ticketUrl
          }
          elseif ($reg -match '(?i)formulier|aanmeld|via') { $note = 'Vooraf aanmelden via het formulier op de site' }
          $cat = if (($evTitle + ' ' + $title) -match '(?i)\d+\+|t/m \d+ jaar|kind|kids|familie|junior|jeugd|playing house') { 'familie' } else { 'workshop' }
          $d2 = if ($sdesc) { Get-GmFirstSentences $sdesc } else { $intro }
          New-Event -Title $evTitle -Start $pl.Start -End $pl.End -Venue $script:GmVenue -Address $script:GmAddress -Category $cat `
            -Subcategory 'Workshop' -Availability $avail -AvailabilityNote $note -Url $url -TicketUrl $tUrl -Image $img -Description $d2
        }
        continue
      }
      # Doorlopende activiteit (eigen openingstijden uit "Openingstijden: 11.30-14.30 uur" of het datumlabel)
      $own = $null
      foreach ($l in @($lines) + @([string](Get-Prop $it 'date_label'))) {
        $m = [regex]::Match($l, '(\d{1,2})[.:](\d{2})\s*' + $script:GmDash + '\s*(\d{1,2})[.:](\d{2})')
        if ($m.Success -and ($l -match '(?i)openingstijden|uur|^\d')) { $own = (Format-GmTime $m.Groups[1].Value $m.Groups[2].Value) + '-' + (Format-GmTime $m.Groups[3].Value $m.Groups[4].Value); break }
      }
      $runs = @(Get-GmOpenRuns $hours $From $To $itFrom $itTo $own)
      foreach ($run in $runs) {
        $h = if ($own) { $own } else { Get-GmHoursText $hours $run.First $run.Last }
        New-Event -Title $title -Start $run.First -End $run.Last -AllDay -Hours $h -Venue $script:GmVenue -Address $script:GmAddress `
          -Category 'expo' -Subcategory 'Activiteit' -Price $price -Availability 'available' `
          -AvailabilityNote 'Met museumticket' -Url $url -TicketUrl $ticketUrl -Image $img -Description $intro
      }
    }
    catch { Write-SourceLog "FOUT item '$title': $($_.Exception.Message)" }
  }
}
