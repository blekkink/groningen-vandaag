# sources/markten.ps1 - weekmarkten in de gemeente Groningen.
# Bron: de marktpagina van de gemeente (tabellen "Centrum Groningen" en "Wijken en dorpen" met dag,
# tijd, plaats en soort markt) plus de meldingsbalk bovenaan die pagina (bijv. "Op vrijdag 25 en
# zaterdag 26 december is er geen warenmarkt in de binnenstad ... extra marktdag op donderdag 24 december").
# Er komt alleen een item op dagen waarop de markt volgens die pagina staat. Op feestdagen uit de
# Winkeltijdenwet (Nieuwjaarsdag, 2e Paasdag, Koningsdag, Hemelvaart, 2e Pinksterdag, Kerst) kan de
# markt verplaatst worden: dan geen item, tenzij de pagina die dag uitdrukkelijk als marktdag noemt.
# Straatnamen bij de wijkmarkten komen uit het Marktreglement Groningen 2026 (art. 2, gecontroleerd 17-12-2026).
$Source = @{ Id = 'markten'; Name = 'Markten gemeente Groningen'; Url = 'https://gemeente.groningen.nl/markten-in-de-gemeente-groningen'; Priority = 10 }

$script:MkPageUrl = 'https://gemeente.groningen.nl/markten-in-de-gemeente-groningen'
$script:MkDays = @('zondag', 'maandag', 'dinsdag', 'woensdag', 'donderdag', 'vrijdag', 'zaterdag')
$script:MkMonths = @('januari', 'februari', 'maart', 'april', 'mei', 'juni', 'juli', 'augustus', 'september', 'oktober', 'november', 'december')
# plaats zoals op de gemeentepagina -> titel, locatie, adres (straat uit het Marktreglement 2026)
$script:MkPlaces = @{
  'ten boer'                 = @('Warenmarkt Ten Boer', 'Koopmansplein (Ten Boer)', 'Koopmansplein, Ten Boer')
  'overwinningsplein'        = @('Warenmarkt Overwinningsplein', 'Overwinningsplein', 'Overwinningsplein, Groningen')
  'lewenborg'                = @('Warenmarkt Lewenborg', 'Lijzijde (Lewenborg)', 'Lijzijde, Groningen')
  'reitdiephaven'            = @('Warenmarkt Reitdiephaven', 'Reitdiephaven', 'Reitdiephaven, Groningen')
  'korrewegwijk floresplein' = @('Warenmarkt Floresplein', 'Floresplein (Korrewegwijk)', 'Floresplein, Groningen')
  'beijum stoepemaheerd'     = @('Warenmarkt Beijum', 'Stoepemaheerd (Beijum)', 'Stoepemaheerd, Groningen')
  'hoogkerk'                 = @('Warenmarkt Hoogkerk', 'Suikerplein (Hoogkerk)', 'Suikerplein, Hoogkerk')
  'vinkhuizen'               = @('Warenmarkt Vinkhuizen', 'Siersteenlaan (Vinkhuizen)', 'Siersteenlaan, Groningen')
  'haren'                    = @('Warenmarkt Haren', 'Raadhuisplein (Haren)', 'Raadhuisplein, Haren')
}

function Get-MkEaster([int]$Year) {
  # Paaszondag (gregoriaans, algoritme van Meeus/Jones/Butcher)
  $a = $Year % 19; $b = [math]::Floor($Year / 100); $c = $Year % 100
  $d = [math]::Floor($b / 4); $e = $b % 4; $f = [math]::Floor(($b + 8) / 25)
  $g = [math]::Floor(($b - $f + 1) / 3); $h = (19 * $a + $b - $d - $g + 15) % 30
  $i = [math]::Floor($c / 4); $k = $c % 4; $l = (32 + 2 * $e + 2 * $i - $h - $k) % 7
  $m = [math]::Floor(($a + 11 * $h + 22 * $l) / 451)
  $month = [math]::Floor(($h + $l - 7 * $m + 114) / 31); $day = (($h + $l - 7 * $m + 114) % 31) + 1
  return New-Object DateTime($Year, [int]$month, [int]$day)
}

function Get-MkHolidays([int]$Year) {
  # Feestdagen uit art. 2 lid 1 onder b Winkeltijdenwet (dan kan de markt verplaatst worden)
  $e = Get-MkEaster $Year
  $kd = New-Object DateTime($Year, 4, 27)
  if ($kd.DayOfWeek -eq [DayOfWeek]::Sunday) { $kd = $kd.AddDays(-1) }
  return @(
    (New-Object DateTime($Year, 1, 1)), $e.AddDays(1), $kd, $e.AddDays(39), $e.AddDays(50),
    (New-Object DateTime($Year, 12, 25)), (New-Object DateTime($Year, 12, 26))
  )
}

function Get-MkNoticeDates([string]$Sentence, [datetime]$Today) {
  # "Op vrijdag 25 en zaterdag 26 december" -> 25-12 en 26-12 (jaar: het dichtstbijzijnde)
  $res = [System.Collections.Generic.List[object]]::new()
  $nums = [System.Collections.Generic.List[int]]::new()
  foreach ($tok in [regex]::Matches($Sentence.ToLowerInvariant(), '\b(\d{1,2})\b|\b(januari|februari|maart|april|mei|juni|juli|augustus|september|oktober|november|december)\b')) {
    if ($tok.Groups[1].Success) { $nums.Add([int]$tok.Groups[1].Value); continue }
    $mon = [array]::IndexOf($script:MkMonths, $tok.Groups[2].Value) + 1
    foreach ($n in $nums) {
      if ($n -lt 1 -or $n -gt 31) { continue }
      foreach ($y in @(($Today.Year - 1), $Today.Year, ($Today.Year + 1))) {
        if ($n -gt [DateTime]::DaysInMonth($y, $mon)) { continue }
        $dt = New-Object DateTime($y, $mon, $n)
        if ($dt -ge $Today.AddDays(-60) -and $dt -le $Today.AddDays(300)) { $res.Add($dt) }
      }
    }
    $nums.Clear()
  }
  return $res.ToArray()
}

function Get-MkRows([string]$Html) {
  # Rijen uit de tabellen, met het kopje (h2) waar de tabel onder staat.
  $rows = [System.Collections.Generic.List[object]]::new()
  foreach ($tm in [regex]::Matches($Html, '(?s)<table\b.*?</table>')) {
    $before = $Html.Substring(0, $tm.Index)
    $h2 = [regex]::Matches($before, '(?s)<h2\b[^>]*>(.*?)</h2>')
    $section = if ($h2.Count) { Get-CleanText $h2[$h2.Count - 1].Groups[1].Value } else { '' }
    foreach ($rm in [regex]::Matches($tm.Value, '(?s)<tr\b[^>]*>(.*?)</tr>')) {
      $cells = @([regex]::Matches($rm.Groups[1].Value, '(?s)<td\b[^>]*>(.*?)</td>') | ForEach-Object { Get-CleanText $_.Groups[1].Value })
      if ($cells.Count -lt 3) { continue }
      $kind = if ($cells.Count -ge 4) { $cells[3] } else { 'Warenmarkt' }
      $rows.Add([pscustomobject]@{ Section = $section; Day = $cells[0]; Time = $cells[1]; Place = $cells[2]; Kind = $kind })
    }
  }
  return $rows.ToArray()
}

function ConvertTo-MkMarket($Row) {
  # Tabelrij -> marktdefinitie (dagen, tijden, titel, locatie). $null als de rij niet te gebruiken is.
  $day = $Row.Day.ToLowerInvariant()
  $days = @($script:MkDays | Where-Object { $day -match "\b$_\b" } | ForEach-Object { [array]::IndexOf($script:MkDays, $_) })
  if (-not $days.Count) { Write-SourceLog "dag niet herkend: $($Row.Day)"; return $null }
  $first = $false
  if ($day -match '\(') {
    if ($day -match '\((1e|eerste)\b') { $first = $true }
    else { Write-SourceLog "dagregel niet ondersteund: $($Row.Day)"; return $null }
  }
  $tm = [regex]::Match($Row.Time, '(\d{1,2})[:.](\d{2})\s*-\s*(\d{1,2})[:.](\d{2})')
  if (-not $tm.Success) { Write-SourceLog "tijd niet herkend: $($Row.Time) ($($Row.Place))"; return $null }
  $kindMain = (($Row.Kind -split '\s+en\s+')[0]).Trim()
  if ($kindMain -notmatch '(?i)markt') { Write-SourceLog "geen markt (alleen $($Row.Kind)): $($Row.Place) $($Row.Day)"; return $null }
  $centre = $Row.Section -match '(?i)centrum'
  $plain = ($Row.Place -replace '\s*\([^)]*\)', '').Trim()
  $firstPlace = (($plain -split ',|\s+en\s+')[0]).Trim()
  $key = $plain.ToLowerInvariant()
  if ($centre) {
    $title = if ($first -and $days -contains 0) { "Zondagsmarkt $firstPlace" } else { "$kindMain $firstPlace" }
    $venue = $firstPlace; $address = "$firstPlace, Groningen"; $sub = 'Markt'
  }
  elseif ($script:MkPlaces.ContainsKey($key)) {
    $p = $script:MkPlaces[$key]
    $title = $p[0]; $venue = $p[1]; $address = $p[2]; $sub = 'Wijkmarkt'
  }
  else {
    $title = "Warenmarkt $plain"; $venue = $plain; $address = "$plain, Groningen"; $sub = 'Wijkmarkt'
  }
  $title = $title.Substring(0, 1).ToUpperInvariant() + $title.Substring(1)
  return [pscustomobject]@{
    Centre = $centre; Days = $days; FirstOfMonth = $first
    StartMin = [int]$tm.Groups[1].Value * 60 + [int]$tm.Groups[2].Value
    EndMin = [int]$tm.Groups[3].Value * 60 + [int]$tm.Groups[4].Value
    Hours = ('{0}.{1}-{2}.{3}' -f [int]$tm.Groups[1].Value, $tm.Groups[2].Value, [int]$tm.Groups[3].Value, $tm.Groups[4].Value)
    Title = $title; Venue = $venue; Address = $address; Subcategory = $sub
    Description = ('{0} ({1}), elke {2} van {3} uur.' -f $Row.Kind, $(if ($centre) { $Row.Place } else { $venue }), $Row.Day.ToLowerInvariant(), ($Row.Time -replace '\s*uur\s*$', ''))
  }
}

function Get-SourceEvents {
  param([datetime]$From, [datetime]$To)
  $today = Get-TodayNL
  $html = Invoke-Fetch -Url $script:MkPageUrl
  $rows = @(Get-MkRows $html)
  if ($rows.Count -lt 3) { throw "Markten: geen marktentabel gevonden op $($script:MkPageUrl) (pagina veranderd?)" }
  $markets = @($rows | ForEach-Object { ConvertTo-MkMarket $_ } | Where-Object { $_ })
  if (-not @($markets | Where-Object { $_.Centre }).Count) { throw 'Markten: geen markten in het centrum gevonden (pagina veranderd?)' }
  $plainPage = ConvertTo-PlainText $html
  $flowerMarket = $plainPage -match '(?i)Goede Vrijdag[^.\n]*Bloemetjesmarkt'

  # Meldingen bovenaan de pagina
  $noCentre = @{}; $noAll = @{}; $extra = @{}
  $alerts = [System.Collections.Generic.List[string]]::new()
  foreach ($am in [regex]::Matches($html, 'class="[^"]*notification[^"]*"\s+role="alert"[^>]*>')) {
    $chunk = $html.Substring($am.Index, [Math]::Min(4000, $html.Length - $am.Index))
    $cut = $chunk.IndexOf('</div></div></div>')
    if ($cut -gt 0) { $chunk = $chunk.Substring(0, $cut) }
    foreach ($pm in [regex]::Matches($chunk, '(?s)<p\b[^>]*>(.*?)</p>')) { $alerts.Add((Get-CleanText $pm.Groups[1].Value)) }
  }
  foreach ($text in $alerts) {
    foreach ($s in @($text -split '(?<=\.)\s+' | Where-Object { $_.Trim() })) {
      $dates = @(Get-MkNoticeDates $s $today)
      if (-not $dates.Count) { continue }
      $isCentre = $s -match '(?i)binnenstad|centrum|vismarkt|grote markt'
      if ($s -match '(?i)extra marktdag|extra markt\b') { foreach ($dt in $dates) { $extra[$dt.ToString('yyyy-MM-dd')] = $true } }
      elseif ($s -match '(?i)\bgeen\b[^.]*markt|verplaatst|vervalt|gaat niet door|afgelast') {
        foreach ($dt in $dates) { if ($isCentre) { $noCentre[$dt.ToString('yyyy-MM-dd')] = $true } else { $noAll[$dt.ToString('yyyy-MM-dd')] = $true } }
      }
      else { Write-SourceLog "melding niet verwerkt: $s" }
    }
    Write-SourceLog "melding: $text"
  }

  $holidays = @{}
  foreach ($y in @($From.Year, $To.Year) | Select-Object -Unique) {
    foreach ($hd in @(Get-MkHolidays $y)) { $holidays[$hd.ToString('yyyy-MM-dd')] = $true }
  }
  $main = @($markets | Where-Object { $_.Centre -and -not $_.FirstOfMonth } | Sort-Object { $_.Days.Count } -Descending)[0]

  for ($day = $From.Date; $day -lt $To; $day = $day.AddDays(1)) {
    $key = $day.ToString('yyyy-MM-dd')
    $dow = [int]$day.DayOfWeek
    $isExtra = $extra.ContainsKey($key)
    if ($holidays.ContainsKey($key) -and -not $isExtra) { Write-SourceLog "feestdag $key - geen markten uitgestuurd"; continue }
    if ($noAll.ContainsKey($key)) { Write-SourceLog "volgens melding geen markten op $key"; continue }
    $todays = [System.Collections.Generic.List[object]]::new()
    foreach ($mk in $markets) {
      if ($mk.Days -notcontains $dow) { continue }
      if ($mk.FirstOfMonth) {
        if ($day.Day -gt 7) { continue }
        # Marktreglement 2026 art. 2 lid 1 onder o: zondagsmarkt niet in januari en februari
        if ($day.Month -le 2) { continue }
      }
      if ($mk.Centre -and ($noCentre.ContainsKey($key) -or $isExtra)) { continue }
      $todays.Add([pscustomobject]@{ M = $mk; Note = 'Vrij toegankelijk'; Extra = $false })
    }
    if ($isExtra -and $main) { $todays.Add([pscustomobject]@{ M = $main; Note = 'Extra marktdag volgens de gemeente'; Extra = $true }) }
    foreach ($t in $todays) {
      try {
        $mk = $t.M
        $title = $mk.Title
        $desc = $mk.Description
        if ($t.Extra) { $desc = 'Extra marktdag volgens de gemeente: de grote warenmarkt op de vertrouwde plekken in de binnenstad.' }
        if ($mk -eq $main -and $flowerMarket -and $day -eq (Get-MkEaster $day.Year).AddDays(-2)) {
          $title = "$title en Bloemetjesmarkt"
          $desc = 'Op Goede Vrijdag worden de warenmarkt en de jaarlijkse Bloemetjesmarkt gecombineerd.'
        }
        New-Event -Title $title -Start $day.AddMinutes($mk.StartMin) -End $day.AddMinutes($mk.EndMin) -Hours $mk.Hours `
          -Venue $mk.Venue -Address $mk.Address -Category 'evenement' -Subcategory $mk.Subcategory -Free `
          -Availability 'walkin' -AvailabilityNote $t.Note -Url $script:MkPageUrl -Description $desc
      }
      catch { Write-SourceLog "FOUT bij $($t.M.Title) op ${key}: $($_.Exception.Message)" }
    }
  }
}
