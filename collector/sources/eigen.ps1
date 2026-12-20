# sources/eigen.ps1 - de eigen lijsten in de map toevoegen/ (zelf aan te vullen, zie toevoegen/README.md):
#   evenementen.csv  losse en terugkerende evenementen
#   plekken.csv      plekken met openingstijden: een dagitem per open dag
# websites.csv hoort hier niet bij: collect.ps1 maakt van elke regel een eigen bron (_website.ps1).
#
# Beschikbaarheid: staat er een ticketlink, dan wordt die pagina gecontroleerd (schema.org-gegevens,
# anders de paginatekst). Uitverkocht of geannuleerd op die pagina wint altijd van de lijst.
# Leeg of "controleer": wat de pagina zegt; niets te vinden -> gratis = vrij toegankelijk, anders onbekend.
$Source = @{ Id = 'eigen'; Name = 'Eigen lijst'; Url = $null; Priority = 10 }

$script:EigenChecks = 0
$script:EigenMaxChecks = 40

function Get-EigenAvailability {
  # Combineert wat in de lijst staat met wat de ticket- of infopagina zegt.
  param([hashtable]$Row, [string]$Title, [string]$Default, [string]$Price)
  $explicit = ConvertTo-GvAvailability $Row['beschikbaarheid']
  $note = $null
  $checked = $null
  $ticket = if (Test-GvUrl $Row['ticketlink']) { $Row['ticketlink'] } else { $null }
  $info = if (Test-GvUrl $Row['link']) { $Row['link'] } else { $null }
  if ($explicit -ne 'soldout' -and $explicit -ne 'cancelled' -and ($ticket -or $info)) {
    if ($script:EigenChecks -lt $script:EigenMaxChecks) {
      $script:EigenChecks++
      if ($ticket) { $checked = Get-UrlAvailability -Url $ticket -Title $Title -UseText }
      if (-not $checked -and $info -and $info -ne $ticket) { $checked = Get-UrlAvailability -Url $info -Title $Title }
    }
    else { Write-SourceLog "Maximaal aantal controles bereikt, niet gecontroleerd: $Title" }
  }
  $a = $null
  if ($checked -eq 'soldout' -or $checked -eq 'cancelled') { $a = $checked }
  elseif ($explicit) {
    $a = $explicit
    if ($explicit -eq 'available' -and $checked -eq 'limited') { $a = 'limited' }
  }
  elseif ($checked) { $a = $checked }
  elseif ($Default) { $a = $Default }
  elseif ($Price -match '^(?i)gratis|^free|^vrij') { $a = 'walkin' }
  else { $a = 'unknown' }
  if ($checked -and $a -eq $checked) { $note = 'Gecontroleerd op de ' + $(if ($ticket) { 'ticketpagina' } else { 'website' }) }
  return @{ Availability = $a; Note = $note }
}

function Get-EigenEvents([datetime]$From, [datetime]$To, [string]$Path) {
  $rows = @(Import-GvCsv $Path)
  Write-SourceLog "evenementen.csv: $($rows.Count) regels"
  foreach ($row in $rows) {
    try {
      if (-not (Test-GvEnabled $row['aan'])) { continue }
      $title = $row['titel']
      if (-not $title) { Write-SourceLog "evenementen.csv regel $($row._regel): geen titel"; continue }
      $date = Get-GvDate $row['datum']
      if (-not $date) { Write-SourceLog "evenementen.csv regel $($row._regel) ($title): datum '$($row['datum'])' niet begrepen"; continue }
      $t1 = Get-GvTime $row['begintijd']
      $t2 = Get-GvTime $row['eindtijd']
      $until = if ($row['tot_datum']) { Get-GvDate $row['tot_datum'] $date } else { $null }
      if ($row['tot_datum'] -and -not $until) { Write-SourceLog "evenementen.csv regel $($row._regel) ($title): tot_datum '$($row['tot_datum'])' niet begrepen" }
      if ($until -and $until -lt $date) { $until = $null }
      $repeat = ConvertTo-GvRepeatDays $row['herhaling']
      if ($repeat -lt 0) { Write-SourceLog "evenementen.csv regel $($row._regel) ($title): herhaling '$($row['herhaling'])' niet begrepen, eenmalig genomen"; $repeat = 0 }

      # Welke keren vallen in de periode?
      $occ = [System.Collections.Generic.List[object]]::new()
      if ($repeat -eq 0 -and $until) {
        # doorlopend (markt, festival, expositie): een item van datum t/m tot_datum
        if (Test-InRange -Start $date -End $until.AddDays(1).AddSeconds(-1) -From $From -To $To) { $occ.Add(@{ Start = $date; End = $until; AllDay = $true }) }
      }
      else {
        $d = $date
        if ($repeat -gt 0 -and $d -lt $From.Date.AddDays(-1)) {
          $steps = [math]::Ceiling(($From.Date.AddDays(-1) - $d).Days / $repeat)
          $d = $d.AddDays($steps * $repeat)
        }
        $guard = 0
        while ($d -lt $To -and $guard -lt 400) {
          $guard++
          if ($until -and $d -gt $until) { break }
          if ($t1) {
            $s = $d.Add($t1)
            $e = $null
            if ($t2) { $e = $d.Add($t2); if ($e -le $s) { $e = $e.AddDays(1) } }
            if (Test-InRange -Start $s -End $e -From $From -To $To) { $occ.Add(@{ Start = $s; End = $e; AllDay = $false }) }
          }
          elseif (Test-InRange -Start $d -End $d.AddDays(1).AddSeconds(-1) -From $From -To $To) { $occ.Add(@{ Start = $d; End = $d; AllDay = $true }) }
          if ($repeat -le 0) { break }
          $d = $d.AddDays($repeat)
        }
      }
      if ($occ.Count -eq 0) { continue }

      $price = ConvertTo-GvPrice $row['prijs']
      $av = Get-EigenAvailability -Row $row -Title $title -Price $price
      $venue = if ($row['locatie']) { $row['locatie'] } else { $row['adres'] }
      $hours = $null
      if ($t1) { $hours = $t1.ToString('hh\:mm'); if ($t2) { $hours += '-' + $t2.ToString('hh\:mm') } }
      foreach ($o in $occ) {
        $p = @{
          Title = $title; Start = $o.Start; Venue = $venue; Address = $row['adres']
          Category = (ConvertTo-GvCategory $row['categorie']); Subcategory = $row['subcategorie']; Price = $price
          Availability = $av.Availability; AvailabilityNote = $av.Note; Description = $row['omschrijving']
        }
        if ($o.End) { $p.End = $o.End }
        if ($o.AllDay) { $p.AllDay = $true; if ($hours) { $p.Hours = $hours } }
        if (Test-GvUrl $row['link']) { $p.Url = $row['link'] }
        if (Test-GvUrl $row['ticketlink']) { $p.TicketUrl = $row['ticketlink'] }
        if (Test-GvUrl $row['afbeelding']) { $p.Image = $row['afbeelding'] }
        New-Event @p
      }
    }
    catch { Write-SourceLog "evenementen.csv regel $($row._regel) overgeslagen: $($_.Exception.Message)" }
  }
}

function Get-EigenPlaces([datetime]$From, [datetime]$To, [string]$Path) {
  $rows = @(Import-GvCsv $Path)
  Write-SourceLog "plekken.csv: $($rows.Count) regels"
  $dayCols = @('zondag', 'maandag', 'dinsdag', 'woensdag', 'donderdag', 'vrijdag', 'zaterdag')
  foreach ($row in $rows) {
    try {
      if (-not (Test-GvEnabled $row['aan'])) { continue }
      $name = $row['naam']
      if (-not $name) { Write-SourceLog "plekken.csv regel $($row._regel): geen naam"; continue }
      $anyDay = @($dayCols | Where-Object { $row[$_] }).Count -gt 0
      $days = [System.Collections.Generic.List[object]]::new()
      for ($d = $From.Date; $d -lt $To; $d = $d.AddDays(1)) {
        if (-not (Test-GvSeason $d $row['vanaf'] $row['tot'])) { continue }
        if (Test-GvClosedOn $d $row['gesloten_op']) { continue }
        $hours = ''
        if ($anyDay) {
          $hours = ConvertTo-GvHours $row[$dayCols[[int]$d.DayOfWeek]]
          if ($null -eq $hours) { continue }
        }
        $days.Add(@{ Day = $d; Hours = $hours })
      }
      if ($days.Count -eq 0) { continue }

      $price = ConvertTo-GvPrice $row['prijs']
      $av = Get-EigenAvailability -Row $row -Title $name -Default 'walkin' -Price $price
      foreach ($x in $days) {
        $p = @{
          Title = $name; Start = $x.Day; End = $x.Day; AllDay = $true; Venue = $row['locatie']; Address = $row['adres']
          Category = (ConvertTo-GvCategory $row['categorie'] 'actief'); Subcategory = $row['subcategorie']; Price = $price
          Availability = $av.Availability; AvailabilityNote = $av.Note; Description = $row['omschrijving']
        }
        if ($x.Hours) { $p.Hours = $x.Hours }
        if (Test-GvUrl $row['link']) { $p.Url = $row['link'] }
        if (Test-GvUrl $row['ticketlink']) { $p.TicketUrl = $row['ticketlink'] }
        New-Event @p
      }
    }
    catch { Write-SourceLog "plekken.csv regel $($row._regel) overgeslagen: $($_.Exception.Message)" }
  }
}

function Get-SourceEvents {
  param([datetime]$From, [datetime]$To)
  $dir = Get-ToevoegenDir
  if (-not (Test-Path -LiteralPath $dir)) { Write-SourceLog "Map $dir bestaat niet"; return }
  Get-EigenEvents -From $From -To $To -Path (Join-Path $dir 'evenementen.csv')
  Get-EigenPlaces -From $From -To $To -Path (Join-Path $dir 'plekken.csv')
}
