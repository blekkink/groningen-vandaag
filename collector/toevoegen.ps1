# =====================================================================
# toevoegen.ps1 - zet een nieuw evenement, een nieuwe plek of een nieuwe agenda-website in de
# lijsten in toevoegen\ (de achterkant). Na de volgende verzamelronde staat het voor iedereen in
# de app; de app zelf heeft geen toevoegknop.
# =====================================================================
# Gebruik (vanuit GroningenVandaag\, of laat Claude Code het doen; zie CLAUDE.md):
#   powershell -NoProfile -ExecutionPolicy Bypass -File collector\toevoegen.ps1 -Soort evenement `
#     -Titel 'Kerstconcert' -Datum 24-12-2026 -Begintijd 20:00 -Locatie Martinikerk -Categorie Muziek `
#     -Ticketlink https://... -Controleer
#   (zonder -Controleer wordt het ook echt toegevoegd)
#
#   -Soort plek     -Naam -Locatie -Maandag 10-17 ... -Zondag dicht [-Vanaf 1-11 -Tot 31-3 -GeslotenOp '25-12 1-1']
#   -Soort website  -Naam -Url https://... [-SoortAgenda ical|jsonld] [-Categorie] [-Beschikbaarheid]
#
# Doet:
#  1. Controleert de invoer (datum, tijden, links, verplichte velden) en of het er al in staat.
#  2. Proefdraait het nieuwe item over de komende twee weken: op welke dagen het in de app komt en
#     wat de ticketpagina over de beschikbaarheid zegt. Bij een website: of er agendagegevens zijn.
#  3. Voegt de regel toe aan evenementen.csv, plekken.csv of websites.csv (niet bij -Controleer).
# Exitcode: 0 = goed (toegevoegd of gecontroleerd), 1 = fout in de invoer, 2 = stond er al in.
# =====================================================================
param(
  [Parameter(Mandatory = $true)][ValidateSet('evenement', 'plek', 'website')][string]$Soort,
  [string]$Titel, [string]$Naam,
  [string]$Datum, [string]$Begintijd, [string]$Eindtijd, [string]$TotDatum, [string]$Herhaling,
  [string]$Locatie, [string]$Adres, [string]$Categorie, [string]$Subcategorie, [string]$Prijs,
  [string]$Beschikbaarheid, [string]$Link, [string]$Ticketlink, [string]$Afbeelding, [string]$Omschrijving,
  [string]$Maandag, [string]$Dinsdag, [string]$Woensdag, [string]$Donderdag, [string]$Vrijdag, [string]$Zaterdag, [string]$Zondag,
  [string]$Vanaf, [string]$Tot, [string]$GeslotenOp,
  [string]$Url, [string]$SoortAgenda,
  [switch]$Controleer,
  [string]$Dir
)
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
. (Join-Path $here 'lib.ps1')
if (-not $Dir) { $Dir = Get-ToevoegenDir }

$availLabel = @{
  available = 'Kaarten beschikbaar'; limited = 'Laatste kaarten'; walkin = 'Vrij toegankelijk'
  unknown = 'Onbekend (in de app standaard verborgen)'; soldout = 'Uitverkocht (wordt niet getoond)'; cancelled = 'Geannuleerd (wordt niet getoond)'
}

# parameters -> kolommen (geen formules voor Excel, geen onzichtbare tekens)
$f = @{}
$map = [ordered]@{
  titel = $Titel; naam = $Naam; datum = $Datum; begintijd = $Begintijd; eindtijd = $Eindtijd; tot_datum = $TotDatum; herhaling = $Herhaling
  locatie = $Locatie; adres = $Adres; categorie = $Categorie; subcategorie = $Subcategorie; prijs = $Prijs; beschikbaarheid = $Beschikbaarheid
  link = $Link; ticketlink = $Ticketlink; afbeelding = $Afbeelding; omschrijving = $Omschrijving
  maandag = $Maandag; dinsdag = $Dinsdag; woensdag = $Woensdag; donderdag = $Donderdag; vrijdag = $Vrijdag; zaterdag = $Zaterdag; zondag = $Zondag
  vanaf = $Vanaf; tot = $Tot; gesloten_op = $GeslotenOp; url = $Url; soort = $SoortAgenda
}
foreach ($k in $map.Keys) {
  $v = ([string]$map[$k]).Trim()
  $v = [regex]::Replace($v, '\p{Cf}', '')
  $v = $v -replace '^[=@]+', ''
  $f[$k] = $v
}

$errors = [System.Collections.Generic.List[string]]::new()
$notes = [System.Collections.Generic.List[string]]::new()
$status = 'fout'
$row = @{}

# ---------------------------------------------------------------------
# Controleren
# ---------------------------------------------------------------------
foreach ($k in @('link', 'ticketlink', 'afbeelding')) {
  if ($f[$k] -and -not (Test-GvUrl $f[$k])) { $errors.Add("-$k moet met https:// beginnen.") }
}
if ($f['categorie'] -and (ConvertTo-GvCategory $f['categorie'] '?') -eq '?') { $errors.Add("Categorie '$($f['categorie'])' ken ik niet. Kies uit: $($script:Categories -join ', ').") }
if ($f['beschikbaarheid'] -and -not (ConvertTo-GvAvailability $f['beschikbaarheid']) -and $f['beschikbaarheid'] -notmatch '(?i)controle|automatisch') { $errors.Add("Beschikbaarheid '$($f['beschikbaarheid'])' ken ik niet.") }

switch ($Soort) {
  'evenement' {
    $kind = 'evenementen'
    if (-not $f['titel']) { $errors.Add('-Titel ontbreekt.') }
    $d = Get-GvDate $f['datum']
    if (-not $d) { $errors.Add("Datum '$($f['datum'])' begrijp ik niet. Schrijf bijvoorbeeld 24-12-2026.") }
    foreach ($k in @('begintijd', 'eindtijd')) { if ($f[$k] -and -not (Get-GvTime $f[$k])) { $errors.Add("Tijd '$($f[$k])' bij $k begrijp ik niet. Schrijf bijvoorbeeld 20:00.") } }
    if ($f['eindtijd'] -and -not $f['begintijd']) { $errors.Add('Er is een eindtijd maar geen begintijd.') }
    $until = $null
    if ($f['tot_datum']) {
      $until = Get-GvDate $f['tot_datum'] $d
      if (-not $until) { $errors.Add("Tot-datum '$($f['tot_datum'])' begrijp ik niet.") }
      elseif ($d -and $until -lt $d) { $errors.Add('De tot-datum ligt voor de datum.') }
    }
    $rep = ConvertTo-GvRepeatDays $f['herhaling']
    if ($rep -lt 0) { $errors.Add("Herhaling '$($f['herhaling'])' begrijp ik niet (eenmalig, elke dag, elke week, elke twee weken).") }
    if ($d -and $rep -le 0) {
      $last = if ($until) { $until } else { $d }
      if ($last -lt (Get-TodayNL)) { $errors.Add('Deze datum ligt in het verleden.') }
    }
    if (-not $f['locatie'] -and -not $f['adres']) { $errors.Add('Geef -Locatie of -Adres.') }
    foreach ($c in $script:GvColumns.evenementen) { if ($f[$c]) { $row[$c] = $f[$c] } }
    if ($d) { $row['datum'] = $d.ToString('yyyy-MM-dd') }
    if ($until) { $row['tot_datum'] = $until.ToString('yyyy-MM-dd') }
    if ($rep -eq 0) { $row.Remove('herhaling') }
    foreach ($k in @('begintijd', 'eindtijd')) { $t = Get-GvTime $f[$k]; if ($t) { $row[$k] = $t.ToString('hh\:mm') } }
  }
  'plek' {
    $kind = 'plekken'
    if (-not $f['naam']) { $errors.Add('-Naam ontbreekt.') }
    if (-not $f['locatie'] -and -not $f['adres']) { $errors.Add('Geef -Locatie of -Adres.') }
    foreach ($k in @('vanaf', 'tot')) { if ($f[$k] -and -not (Get-GvMonthDay $f[$k])) { $errors.Add("Seizoensdatum '$($f[$k])' begrijp ik niet. Schrijf bijvoorbeeld 1-11 of 1-11-2026.") } }
    foreach ($c in $script:GvColumns.plekken) { if ($f[$c]) { $row[$c] = $f[$c] } }
    foreach ($day in @('maandag', 'dinsdag', 'woensdag', 'donderdag', 'vrijdag', 'zaterdag', 'zondag')) {
      if ($f[$day]) { $h = ConvertTo-GvHours $f[$day]; $row[$day] = if ($null -eq $h) { 'dicht' } elseif ($h -eq '') { 'open' } else { $h } }
    }
  }
  'website' {
    $kind = 'websites'
    $u = $f['url'] -replace '^webcal://', 'https://'
    if (-not (Test-GvUrl $u)) { $errors.Add('-Url (de agendapagina of .ics-link) moet met https:// beginnen.') }
    foreach ($c in $script:GvColumns.websites) { if ($f[$c]) { $row[$c] = $f[$c] } }
    $row['url'] = $u
    if (-not $row['naam'] -and (Test-GvUrl $u)) { $row['naam'] = ([Uri]$u).Host -replace '^www\.', '' }
    $s = ConvertTo-GvKey $f['soort']
    if ($s -match 'ical|ics') { $row['soort'] = 'ical' } elseif ($s -match 'schema|json') { $row['soort'] = 'jsonld' } else { $row.Remove('soort') }
  }
}
if ($row.ContainsKey('beschikbaarheid') -and ([string]$row['beschikbaarheid']) -match '(?i)controle|automatisch') { $row.Remove('beschikbaarheid') }

# ---------------------------------------------------------------------
# Staat het er al in?
# ---------------------------------------------------------------------
$file = Join-Path $Dir "$kind.csv"
if (-not $errors.Count) {
  foreach ($old in @(Import-GvCsv $file)) {
    $same = switch ($kind) {
      'evenementen' { (ConvertTo-GvKey $old['titel']) -eq (ConvertTo-GvKey $row['titel']) -and "$(Get-GvDate $old['datum'])" -eq "$(Get-GvDate $row['datum'])" -and "$(Get-GvTime $old['begintijd'])" -eq "$(Get-GvTime $row['begintijd'])" }
      'plekken' { (ConvertTo-GvKey $old['naam']) -eq (ConvertTo-GvKey $row['naam']) -and (ConvertTo-GvKey $old['locatie']) -eq (ConvertTo-GvKey $row['locatie']) }
      'websites' { ([string]$old['url']).TrimEnd('/') -eq ([string]$row['url']).TrimEnd('/') }
    }
    if ($same) { $status = 'bestaat'; $notes.Add("Staat al in toevoegen\$kind.csv (regel $($old._regel)); niets veranderd."); break }
  }
}

# ---------------------------------------------------------------------
# Proefdraaien over de komende twee weken
# ---------------------------------------------------------------------
$preview = [System.Collections.Generic.List[string]]::new()
if (-not $errors.Count -and $status -ne 'bestaat') {
  $from = Get-TodayNL
  $to = $from.AddDays(14)
  try {
    if ($kind -eq 'websites') {
      $SourceArgs = $row.Clone()
      $SourceArgs['_id'] = 'web-proef'
      . (Join-Path $here 'sources\_website.ps1')
      $evs = @(Get-SourceEvents -From $from -To $to | Where-Object { $_ -and $_.PSObject.Properties['id'] })
      $notes.Add("Proefronde: $($evs.Count) evenementen in de komende twee weken.")
      if ($evs.Count -eq 0) { $notes.Add('De agenda is leesbaar, maar er staat de komende twee weken niets in.') }
      foreach ($e in @($evs | Sort-Object start | Select-Object -First 8)) {
        $when = if ($e.PSObject.Properties['allDay']) { $e.start } else { $e.start.Substring(0, 16).Replace('T', ' ') }
        $venue = if ($e.PSObject.Properties['venue']) { " @ $($e.venue)" } else { '' }
        $preview.Add("  $when  $($e.title)$venue  [$($availLabel[$e.availability])]")
      }
    }
    else {
      $tmp = Join-Path $script:WorkDir 'proef'
      New-Item -ItemType Directory -Force -Path $tmp | Out-Null
      Export-GvCsv -Path (Join-Path $tmp "$kind.csv") -Columns $script:GvColumns[$kind] -Rows @($row)
      $env:GV_TOEVOEGEN_DIR = $tmp
      . (Join-Path $here 'sources\eigen.ps1')
      $evs = @(Get-SourceEvents -From $from -To $to | Where-Object { $_ -and $_.PSObject.Properties['id'] })
      $env:GV_TOEVOEGEN_DIR = $null
      if ($evs.Count) {
        $a = $evs[0].availability
        $n = if ($evs[0].PSObject.Properties['availabilityNote']) { ' (' + $evs[0].availabilityNote + ')' } else { '' }
        $notes.Add("Beschikbaarheid: $($availLabel[$a])$n.")
        if ($a -eq 'soldout' -or $a -eq 'cancelled') { $notes.Add('Let op: zo komt het niet in de app.') }
        if ($a -eq 'unknown') { $notes.Add('Let op: onbekend wordt in de app standaard verborgen. Geef -Beschikbaarheid of een -Ticketlink die te controleren is.') }
        foreach ($e in @($evs | Sort-Object start | Select-Object -First 8)) {
          $when = if ($e.PSObject.Properties['allDay']) { $e.start + $(if ($e.PSObject.Properties['hours']) { ' (' + $e.hours + ')' } else { ' (hele dag)' }) } else { $e.start.Substring(0, 16).Replace('T', ' ') + $(if ($e.PSObject.Properties['end']) { ' - ' + $e.end.Substring(11, 5) } else { '' }) }
          $price = if ($e.PSObject.Properties['price']) { "  $($e.price)" } else { '' }
          $preview.Add("  $when  $($e.title) @ $($e.venue)$price  [$($e.category)]")
        }
        if ($evs.Count -gt 8) { $preview.Add("  ... en nog $($evs.Count - 8) keer") }
      }
      else { $notes.Add('Valt niet in de komende twee weken; het verschijnt vanzelf in de app zodra het dichterbij komt.') }
    }
  }
  catch { $errors.Add("Proefronde mislukt: $($_.Exception.Message)") }
}

# ---------------------------------------------------------------------
# Toevoegen en verslag
# ---------------------------------------------------------------------
if (-not $errors.Count -and $status -ne 'bestaat') {
  if ($Controleer) { $status = 'gecontroleerd' }
  else { Add-GvCsvRow -Path $file -Kind $kind -Row $row; $status = 'toegevoegd' }
}

switch ($status) {
  'toegevoegd' { Write-Host "TOEGEVOEGD aan toevoegen\$kind.csv" -ForegroundColor Green }
  'gecontroleerd' { Write-Host "GOED - nog niet toegevoegd (-Controleer). Zonder -Controleer komt het in toevoegen\$kind.csv." -ForegroundColor Green }
  'bestaat' { Write-Host 'NIET TOEGEVOEGD' -ForegroundColor Yellow }
  default { Write-Host 'NIET TOEGEVOEGD - fouten:' -ForegroundColor Red; foreach ($e in $errors) { Write-Host "  - $e" } }
}
foreach ($n in $notes) { Write-Host $n }
if ($preview.Count) { Write-Host 'In de app (komende twee weken):'; foreach ($p in $preview) { Write-Host $p } }
Write-Host 'Regel:'
foreach ($c in $script:GvColumns[$kind]) { if ($row[$c]) { Write-Host ('  {0,-15} {1}' -f $c, (([string]$row[$c]) -replace '\r?\n', ' / ')) } }

Remove-Item -LiteralPath $script:WorkDir -Recurse -Force -ErrorAction SilentlyContinue
if ($status -eq 'fout') { exit 1 }
if ($status -eq 'bestaat') { exit 2 }
exit 0
