# sources/binnenstad.ps1 - koopavonden en extra koopmomenten in de binnenstad van Groningen.
# Bron: de pagina "Koopmomenten" van de Groningen City Club (vereniging van binnenstadondernemers).
#  - vaste koopavond: "Op donderdagavond is het koopavond in Groningen ... de meeste winkels tot 21:00 uur open"
#  - extra koopmomenten (Sinterklaas/Kerst): regels als "Woensdag 23 december extra koopavond" en
#    "Zaterdag 26 december (2e Kerstdag) geopend van 12-17u"; de weekdag moet bij de datum passen
#    (anders is het een oude lijst en wordt de regel overgeslagen).
#  - geen vaste koopavond op feestdagen, 24 en 31 december en op dagen die de pagina noemt als
#    "mogelijk om 17.00 uur of eerder sluiten".
# Grote sales staan op geen enkele betrouwbare, actuele pagina; die levert deze bron dus niet.
$Source = @{ Id = 'binnenstad'; Name = 'Groningen City Club (koopmomenten)'; Url = 'https://www.groningencityclub.nl/koopmomenten/'; Priority = 10 }

$script:BsUrl = 'https://www.groningencityclub.nl/koopmomenten/'
$script:BsDays = @('zondag', 'maandag', 'dinsdag', 'woensdag', 'donderdag', 'vrijdag', 'zaterdag')
$script:BsMonths = @('januari', 'februari', 'maart', 'april', 'mei', 'juni', 'juli', 'augustus', 'september', 'oktober', 'november', 'december')

function Get-BsEaster([int]$Year) {
  $a = $Year % 19; $b = [math]::Floor($Year / 100); $c = $Year % 100
  $d = [math]::Floor($b / 4); $e = $b % 4; $f = [math]::Floor(($b + 8) / 25)
  $g = [math]::Floor(($b - $f + 1) / 3); $h = (19 * $a + $b - $d - $g + 15) % 30
  $i = [math]::Floor($c / 4); $k = $c % 4; $l = (32 + 2 * $e + 2 * $i - $h - $k) % 7
  $m = [math]::Floor(($a + 11 * $h + 22 * $l) / 451)
  $month = [math]::Floor(($h + $l - 7 * $m + 114) / 31); $day = (($h + $l - 7 * $m + 114) % 31) + 1
  return New-Object DateTime($Year, [int]$month, [int]$day)
}

function Get-BsNoKoopavond([int]$Year) {
  # Geen vaste koopavond: feestdagen (Winkeltijdenwet), Goede Vrijdag/4 mei niet nodig (geen donderdag-regel), 24 en 31 december
  $e = Get-BsEaster $Year
  $kd = New-Object DateTime($Year, 4, 27)
  if ($kd.DayOfWeek -eq [DayOfWeek]::Sunday) { $kd = $kd.AddDays(-1) }
  return @(
    (New-Object DateTime($Year, 1, 1)), $e.AddDays(1), $kd, $e.AddDays(39), $e.AddDays(50),
    (New-Object DateTime($Year, 12, 24)), (New-Object DateTime($Year, 12, 25)),
    (New-Object DateTime($Year, 12, 26)), (New-Object DateTime($Year, 12, 31))
  )
}

function Get-BsDates([string]$Text, [datetime]$Today) {
  # "5 december en 31 december" / "vrijdag 25 en zaterdag 26 december" -> datums (dichtstbijzijnde jaar)
  $res = [System.Collections.Generic.List[object]]::new()
  $nums = [System.Collections.Generic.List[int]]::new()
  foreach ($tok in [regex]::Matches($Text.ToLowerInvariant(), '\b(\d{1,2})\b|\b(januari|februari|maart|april|mei|juni|juli|augustus|september|oktober|november|december)\b')) {
    if ($tok.Groups[1].Success) { $nums.Add([int]$tok.Groups[1].Value); continue }
    $mon = [array]::IndexOf($script:BsMonths, $tok.Groups[2].Value) + 1
    foreach ($n in $nums) {
      foreach ($y in @(($Today.Year - 1), $Today.Year, ($Today.Year + 1))) {
        if ($n -lt 1 -or $n -gt [DateTime]::DaysInMonth($y, $mon)) { continue }
        $dt = New-Object DateTime($y, $mon, $n)
        if ($dt -ge $Today.AddDays(-60) -and $dt -le $Today.AddDays(300)) { $res.Add($dt) }
      }
    }
    $nums.Clear()
  }
  return $res.ToArray()
}

function Get-SourceEvents {
  param([datetime]$From, [datetime]$To)
  $today = Get-TodayNL
  $html = Invoke-Fetch -Url $script:BsUrl
  $text = ConvertTo-PlainText $html
  $flat = [regex]::Replace($text, '\s+', ' ')
  if ($flat -notmatch '(?i)koopmomenten|koopavond') { throw "Binnenstad: pagina koopmomenten niet herkend ($($script:BsUrl))" }

  # Vaste koopavond
  $weekly = $null
  $km = [regex]::Match($flat, '(?i)Op (maandag|dinsdag|woensdag|donderdag|vrijdag|zaterdag)avond is het koopavond[^.]*\.\s*[^.]*?tot (\d{1,2})[:.](\d{2}) uur')
  if ($km.Success) {
    $weekly = [pscustomobject]@{ Dow = [array]::IndexOf($script:BsDays, $km.Groups[1].Value.ToLowerInvariant()); EndH = [int]$km.Groups[2].Value; EndM = [int]$km.Groups[3].Value }
  }
  else { Write-SourceLog 'vaste koopavond niet gevonden op de pagina' }
  $closeH = if ($weekly) { $weekly.EndH } else { 21 }
  $closeM = if ($weekly) { $weekly.EndM } else { 0 }

  # Dagen waarop winkels vroeg sluiten
  $early = @{}
  foreach ($em in [regex]::Matches($flat, '(?i)winkels op ([^.]{3,80}?) mogelijk om \d{1,2}[.:]\d{2} uur of eerder sluiten')) {
    foreach ($dt in @(Get-BsDates $em.Groups[1].Value $today)) { $early[$dt.ToString('yyyy-MM-dd')] = $true }
  }
  $skip = @{}
  foreach ($y in @($From.Year, $To.Year) | Select-Object -Unique) {
    foreach ($dt in @(Get-BsNoKoopavond $y)) { $skip[$dt.ToString('yyyy-MM-dd')] = $true }
  }

  # Extra koopmomenten
  $extra = [System.Collections.Generic.List[object]]::new()
  $xi = $text.IndexOf('extra koopmomenten', [StringComparison]::OrdinalIgnoreCase)
  $hm = [regex]::Match($text, '(?i)extra koopmomenten (\d{4})')
  if ($hm.Success) {
    $year = [int]$hm.Groups[1].Value
    $block = $text.Substring($hm.Index, [Math]::Min(900, $text.Length - $hm.Index))
    $stop = $block.IndexOf('Dit is een advies')
    if ($stop -gt 0) { $block = $block.Substring(0, $stop) }
    $label = ''
    foreach ($line in @($block -split "`n" | Select-Object -Skip 1)) {
      $line = $line.Trim()
      if (-not $line) { continue }
      $lm = [regex]::Match($line, '^([A-Za-z0-9 ]{2,30}?)\s*:\s*(.*)$')
      if ($lm.Success) { $label = $lm.Groups[1].Value.Trim(); $line = $lm.Groups[2].Value }
      $dm = [regex]::Match($line, '(?i)\b(maandag|dinsdag|woensdag|donderdag|vrijdag|zaterdag|zondag)\s+(\d{1,2})\s+(januari|februari|maart|april|mei|juni|juli|augustus|september|oktober|november|december)\b')
      if (-not $dm.Success) { continue }
      $mon = [array]::IndexOf($script:BsMonths, $dm.Groups[3].Value.ToLowerInvariant()) + 1
      $dn = [int]$dm.Groups[2].Value
      if ($dn -gt [DateTime]::DaysInMonth($year, $mon)) { continue }
      $dt = New-Object DateTime($year, $mon, $dn)
      if ([int]$dt.DayOfWeek -ne [array]::IndexOf($script:BsDays, $dm.Groups[1].Value.ToLowerInvariant())) {
        Write-SourceLog "weekdag past niet bij datum (oude lijst?): $line"; continue
      }
      $paren = [regex]::Match($line, '\(([^)]{2,30})\)')
      $tag = if ($paren.Success) { $paren.Groups[1].Value } else { $label }
      $om = [regex]::Match($line, '(?i)geopend van (\d{1,2})(?:[.:](\d{2}))?\s*-\s*(\d{1,2})(?:[.:](\d{2}))?')
      if ($line -match '(?i)koopavond') {
        $extra.Add([pscustomobject]@{ Date = $dt; Title = "Extra koopavond binnenstad ($tag)"; StartMin = 18 * 60; EndMin = $closeH * 60 + $closeM; Sub = 'Extra koopavond'; Line = $line })
      }
      elseif ($om.Success) {
        $s = [int]$om.Groups[1].Value * 60 + $(if ($om.Groups[2].Success) { [int]$om.Groups[2].Value } else { 0 })
        $e = [int]$om.Groups[3].Value * 60 + $(if ($om.Groups[4].Success) { [int]$om.Groups[4].Value } else { 0 })
        $extra.Add([pscustomobject]@{ Date = $dt; Title = "Winkels open in de binnenstad ($tag)"; StartMin = $s; EndMin = $e; Sub = 'Extra koopmoment'; Line = $line })
      }
      else { Write-SourceLog "regel niet begrepen: $line" }
    }
  }
  elseif ($xi -ge 0) { Write-SourceLog 'extra koopmomenten zonder jaartal - overgeslagen' }

  $note = 'Advies van de Groningen City Club: niet elke winkel doet mee'
  foreach ($x in $extra) {
    if ($x.Date -lt $From.Date -or $x.Date -ge $To) { continue }
    try {
      $h = '{0}.{1:00}-{2}.{3:00}' -f [math]::Floor($x.StartMin / 60), ($x.StartMin % 60), [math]::Floor($x.EndMin / 60), ($x.EndMin % 60)
      New-Event -Title $x.Title -Start $x.Date.AddMinutes($x.StartMin) -End $x.Date.AddMinutes($x.EndMin) -Hours $h `
        -Venue 'Binnenstad Groningen' -Address 'Binnenstad, Groningen' -Category 'sale' -Subcategory $x.Sub -Free `
        -Availability 'walkin' -AvailabilityNote $note -Url $script:BsUrl `
        -Description ("Extra koopmoment in de Groningse binnenstad volgens de Groningen City Club: {0}." -f $x.Line.Trim().TrimEnd('.'))
    }
    catch { Write-SourceLog "FOUT bij $($x.Title): $($_.Exception.Message)" }
  }

  if (-not $weekly) { return }
  for ($day = $From.Date; $day -lt $To; $day = $day.AddDays(1)) {
    if ([int]$day.DayOfWeek -ne $weekly.Dow) { continue }
    $key = $day.ToString('yyyy-MM-dd')
    if ($skip.ContainsKey($key) -or $early.ContainsKey($key)) { Write-SourceLog "geen vaste koopavond op $key (feestdag/vroege sluiting)"; continue }
    if (@($extra | Where-Object { $_.Date -eq $day }).Count) { continue }
    try {
      New-Event -Title 'Koopavond binnenstad' -Start $day.AddHours(18) -End $day.AddHours($weekly.EndH).AddMinutes($weekly.EndM) `
        -Hours ('tot {0}.{1:00}' -f $weekly.EndH, $weekly.EndM) -Venue 'Binnenstad Groningen' -Address 'Binnenstad, Groningen' `
        -Category 'sale' -Subcategory 'Koopavond' -Free -Availability 'walkin' `
        -AvailabilityNote ('De meeste winkels zijn open tot {0}.{1:00} uur' -f $weekly.EndH, $weekly.EndM) -Url $script:BsUrl `
        -Description ('Koopavond in de Groningse binnenstad: de meeste winkels zijn open tot {0}.{1:00} uur.' -f $weekly.EndH, $weekly.EndM)
    }
    catch { Write-SourceLog "FOUT bij koopavond ${key}: $($_.Exception.Message)" }
  }
}
