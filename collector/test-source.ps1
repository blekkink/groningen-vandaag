# Test een enkele bron los: laadt lib.ps1 + sources\<Id>.ps1, draait Get-SourceEvents en toont een overzicht.
# Gebruik:
#   powershell -NoProfile -ExecutionPolicy Bypass -File collector\test-source.ps1 -Id spot
#   ... -Id spot -Days 2 -Show 60 -ShowLog
#   ... -File C:\pad\naar\proefbron.ps1
#   ... -Website https://voorbeeld.stager.co/shop/agenda [-Soort ical] [-Categorie muziek]
#       (test een website zoals die in toevoegen\websites.csv zou staan)
# De volledige uitvoer komt in JSON in -OutDir (standaard %TEMP%\gv-test\<id>.json).
param(
  [string]$Id,
  [string]$File,
  [string]$Website,
  [string]$Soort,
  [string]$Categorie,
  [string]$Beschikbaarheid,
  [int]$Days = 7,
  [int]$Show = 30,
  [switch]$ShowLog,
  [string]$OutDir = (Join-Path ([IO.Path]::GetTempPath()) 'gv-test')
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lib.ps1')
$script:EchoLog = [bool]$ShowLog

if ($Website) {
  $SourceArgs = @{ _id = 'web-test'; naam = 'Website (test)'; url = $Website; soort = $Soort; categorie = $Categorie; beschikbaarheid = $Beschikbaarheid }
  $File = Join-Path $PSScriptRoot 'sources\_website.ps1'
}
if (-not $File) {
  if (-not $Id) { throw 'Geef -Id <bron> of -File <pad>' }
  $File = Join-Path $PSScriptRoot "sources\$Id.ps1"
}
if (-not (Test-Path -LiteralPath $File)) { throw "Bronbestand niet gevonden: $File" }

$bytes = [IO.File]::ReadAllBytes($File)
$nonAscii = @($bytes | Where-Object { $_ -gt 127 }).Count
if ($nonAscii) { Write-Warning "$File bevat $nonAscii niet-ASCII bytes: PowerShell 5.1 leest die verkeerd. Gebruik [char]0x.. of \u.... in regex." }

. $File
if (-not $Source -or -not $Source.Id) { throw "Het bronbestand zet geen `$Source = @{ Id = ...; Name = ... }" }

$from = Get-TodayNL
$to = $from.AddDays($Days)
Write-Host ("Bron {0} ({1}) - bereik {2:yyyy-MM-dd} t/m {3:yyyy-MM-dd}" -f $Source.Id, $Source.Name, $from, $to.AddDays(-1))
$sw = [Diagnostics.Stopwatch]::StartNew()
$events = @()
$err = $null
try { $events = @(Get-SourceEvents -From $from -To $to) }
catch { $err = $_ }
$ms = $sw.ElapsedMilliseconds

if ($err) {
  Write-Host "FOUT: $($err.Exception.Message)" -ForegroundColor Red
  Write-Host $err.InvocationInfo.PositionMessage
  Write-Host $err.ScriptStackTrace
}

$problems = New-Object System.Collections.Generic.List[string]
$valid = [System.Collections.Generic.List[object]]::new()
foreach ($e in $events) {
  if ($null -eq $e) { $problems.Add('Leeg object ($null) in de uitvoer'); continue }
  if (-not $e.PSObject.Properties['id'] -or -not $e.PSObject.Properties['availability']) { $problems.Add("Geen New-Event-object: $(($e | Out-String).Trim())"); continue }
  $valid.Add($e)
  if (-not $e.PSObject.Properties['url'] -and -not $e.PSObject.Properties['ticketUrl']) { $problems.Add("Geen url/ticketUrl: $($e.title)") }
  if (-not $e.PSObject.Properties['venue']) { $problems.Add("Geen venue: $($e.title)") }
  $s = ConvertFrom-IsoDate $e.start
  $en = if ($e.PSObject.Properties['end']) { ConvertFrom-IsoDate $e.end } else { $s }
  if ($e.PSObject.Properties['allDay'] -and $en) { $en = $en.AddDays(1).AddSeconds(-1) }
  if (-not $s) { $problems.Add("Ongeldige start '$($e.start)': $($e.title)") }
  elseif ($s -ge $to -or $en -lt $from) { $problems.Add("Buiten bereik ($($e.start)): $($e.title)") }
}
$dupes = @($valid | Group-Object id | Where-Object { $_.Count -gt 1 })
foreach ($g in $dupes) { $problems.Add("Dubbel id $($g.Name) ($($g.Count)x): $($g.Group[0].title)") }

Write-Host ''
Write-Host ("Evenementen: {0}   tijd: {1:N1} s   requests: {2}" -f $valid.Count, ($ms / 1000), $script:FetchCount)
if ($valid.Count) {
  Write-Host ('Per dag:          ' + (($valid | Group-Object { if ($_.PSObject.Properties['allDay']) { 'doorlopend' } else { $_.start.Substring(0, 10) } } | Sort-Object Name | ForEach-Object { "$($_.Name)=$($_.Count)" }) -join '  '))
  Write-Host ('Beschikbaarheid:  ' + (($valid | Group-Object availability | Sort-Object Count -Descending | ForEach-Object { "$($_.Name)=$($_.Count)" }) -join '  '))
  Write-Host ('Categorie:        ' + (($valid | Group-Object category | Sort-Object Count -Descending | ForEach-Object { "$($_.Name)=$($_.Count)" }) -join '  '))
  $withPrice = @($valid | Where-Object { $_.PSObject.Properties['price'] }).Count
  $withTicket = @($valid | Where-Object { $_.PSObject.Properties['ticketUrl'] }).Count
  $withImg = @($valid | Where-Object { $_.PSObject.Properties['image'] }).Count
  $withSess = @($valid | Where-Object { $_.PSObject.Properties['sessions'] }).Count
  Write-Host ("Met prijs: {0}   met ticketUrl: {1}   met afbeelding: {2}   met sessies: {3}" -f $withPrice, $withTicket, $withImg, $withSess)
  Write-Host ''
  $valid | Sort-Object start | Select-Object -First $Show | ForEach-Object {
    $when = if ($_.PSObject.Properties['allDay']) { ($_.start + ' (dag)') } else { $_.start.Substring(0, 16).Replace('T', ' ') }
    $extra = @()
    if ($_.PSObject.Properties['price']) { $extra += $_.price }
    if ($_.PSObject.Properties['sessions']) { $extra += ("{0} sessies" -f @($_.sessions).Count) }
    $link = if ($_.PSObject.Properties['ticketUrl']) { $_.ticketUrl } elseif ($_.PSObject.Properties['url']) { $_.url } else { '' }
    $venue = if ($_.PSObject.Properties['venue']) { $_.venue } else { '?' }
    Write-Host ("{0,-17} {1,-9} {2,-9} {3} | {4} | {5} | {6}" -f $when, $_.availability, $_.category, $_.title, $venue, ($extra -join ', '), $link)
  }
}
if ($problems.Count) {
  Write-Host ''
  Write-Host "Problemen ($($problems.Count)):" -ForegroundColor Yellow
  $problems | Select-Object -First 25 | ForEach-Object { Write-Host "  - $_" }
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$outFile = Join-Path $OutDir ("{0}.json" -f $Source.Id)
$json = ConvertTo-Json @($valid.ToArray()) -Depth 8
[IO.File]::WriteAllText($outFile, $json, $script:Utf8NoBom)
$logFile = Join-Path $OutDir ("{0}.log" -f $Source.Id)
[IO.File]::WriteAllText($logFile, ($script:SourceLog -join "`r`n"), $script:Utf8NoBom)
Write-Host ''
Write-Host "JSON: $outFile"
Write-Host "Log:  $logFile"
Remove-Item -LiteralPath $script:WorkDir -Recurse -Force -ErrorAction SilentlyContinue
if ($err) { exit 1 }
