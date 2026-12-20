# sources/gijs.ps1 - GIJS Marne Groningen (ijshockey, eredivisie): thuiswedstrijden in Sportcentrum Kardinge.
# Programma: gijsgroningen.nl/gijs-eredivisie/ - server-gerenderd blok 'ijnl-programma' (plugin van IJshockey Nederland):
#   <h3 class="ijnl-dag">zaterdag 19 december</h3> + <li class="ijnl-wedstrijd ijnl-staat-gepland"> met tijd, teams
#   (eigen team = 'ijnl-eigen', eerst genoemd = thuis), 'Eredivisie - locatie' en een 'Koop tickets'-link (Ticketpoint).
#   Status 'afgelast/uitgesteld' -> cancelled.
# Beschikbaarheid: per thuiswedstrijd in het venster de Ticketpoint-shop (<wedstrijd>-ijn.shop.ticketpoint.nl):
#   JSON-LD Event.offers.availability (InStock/SoldOut) + tekstcheck, prijzen uit 'available_product_types'.
$Source = @{ Id = 'gijs'; Name = 'GIJS Marne Groningen'; Url = 'https://gijsgroningen.nl/gijs-eredivisie/'; Priority = 10 }

$script:GijsVenue = 'Sportcentrum Kardinge'
$script:GijsAddress = 'Kardingerplein 1, 9735 AA Groningen'

function Get-GijsProgram([string]$Html) {
  $bm = [regex]::Match($Html, '<div class="ijnl ijnl-programma">(.*?)</div>', 'Singleline')
  if (-not $bm.Success) { return }
  foreach ($d in [regex]::Matches($bm.Groups[1].Value, '<h3 class="ijnl-dag">(.*?)</h3>\s*<ul class="ijnl-wedstrijden">(.*?)</ul>', 'Singleline')) {
    $dayText = Get-CleanText $d.Groups[1].Value
    foreach ($li in [regex]::Matches($d.Groups[2].Value, '<li class="([^"]*)">(.*?)</li>', 'Singleline')) {
      try {
        $cls = $li.Groups[1].Value
        $body = $li.Groups[2].Value
        $timeText = Get-CleanText ([regex]::Match($body, '<span class="ijnl-tijd">(.*?)</span>', 'Singleline').Groups[1].Value)
        $hasTime = $timeText -match '^\d{1,2}[:.]\d{2}$'
        $start = if ($hasTime) { ConvertFrom-DutchDate ($dayText + ' ' + $timeText) } else { ConvertFrom-DutchDate $dayText }
        if (-not $start) { Write-SourceLog "Datum niet leesbaar: '$dayText $timeText'"; continue }
        $teams = @([regex]::Matches($body, '<span class="ijnl-teamnaam( ijnl-eigen)?">(.*?)</span>', 'Singleline'))
        if ($teams.Count -lt 2) { continue }
        $logoAway = [regex]::Match($teams[1].Groups[2].Value, '<img[^>]*\ssrc="([^"]+)"')
        $state = ([regex]::Match($cls, 'ijnl-staat-([\w-]+)')).Groups[1].Value
        $tk = [regex]::Match($body, '<a class="ijnl-knop ijnl-tickets" href="([^"]+)"')
        [pscustomobject]@{
          Start    = $start
          HasTime  = $hasTime
          Home     = Get-CleanText $teams[0].Groups[2].Value
          Away     = Get-CleanText $teams[1].Groups[2].Value
          IsHome   = [bool]$teams[0].Groups[1].Success
          AwayLogo = $(if ($logoAway.Success) { $logoAway.Groups[1].Value } else { $null })
          Info     = Get-CleanText ([regex]::Match($body, '<span class="ijnl-info">(.*?)</span>', 'Singleline').Groups[1].Value)
          State    = $state
          Ticket   = $(if ($tk.Success) { ([System.Net.WebUtility]::HtmlDecode($tk.Groups[1].Value)) -replace '^http://', 'https://' } else { $null })
        }
      }
      catch { Write-SourceLog "Wedstrijd overgeslagen: $($_.Exception.Message)" }
    }
  }
}

function Get-GijsTicketInfo([string]$Url) {
  # Ticketpoint-shoppagina: beschikbaarheid (JSON-LD) en prijzen. Geeft $null als het niet lukt.
  try {
    $html = Invoke-Fetch -Url $Url -AllowHttpError
    if ($script:LastStatus -ge 400) { Write-SourceLog "Ticketpoint gaf HTTP $($script:LastStatus) voor $Url"; return $null }
    $avail = $null
    $price = $null
    foreach ($n in @(Get-JsonLdEvents $html)) {
      $a = Get-SchemaAvailability $n
      if ($a) { $avail = $a }
      if (-not $price) { $price = Get-SchemaPrice $n }
    }
    $types = Get-JsonAfter $html 'var available_product_types ='
    $prices = New-Object System.Collections.Generic.List[double]
    if ($types) {
      foreach ($p in $types.PSObject.Properties) {
        $v = ConvertTo-Number (Get-Prop $p.Value 'price')
        if ($null -ne $v -and $v -gt 0) { $prices.Add($v) }
      }
    }
    if ($prices.Count) {
      $min = ($prices | Measure-Object -Minimum).Minimum
      $max = ($prices | Measure-Object -Maximum).Maximum
      $price = Format-Price $min $max
    }
    $text = ConvertTo-PlainText $html
    $textAvail = $null
    if ($text -match '(?i)uitverkocht|sold ?out|geen tickets (meer )?beschikbaar|verkoop (is )?gesloten|niet meer beschikbaar') { $textAvail = 'soldout' }
    return [pscustomobject]@{ Availability = $avail; TextAvailability = $textAvail; Price = $price; HasTypes = ($prices.Count -gt 0) }
  }
  catch {
    Write-SourceLog "Ticketpoint niet gelezen ($Url): $($_.Exception.Message)"
    return $null
  }
}

function Get-SourceEvents {
  param([datetime]$From, [datetime]$To)

  $html = Invoke-Fetch -Url $Source.Url
  if ($html -notmatch 'ijnl-programma') { throw 'Programmablok (ijnl-programma) niet gevonden op gijsgroningen.nl' }
  $program = @(Get-GijsProgram $html)
  $homeGames = @($program | Where-Object { $_.IsHome })
  Write-SourceLog ("Programma: {0} wedstrijden, {1} thuis" -f $program.Count, $homeGames.Count)
  if ($program.Count -eq 0) { Write-SourceLog 'Geen geplande wedstrijden (buiten het seizoen?)'; return }

  foreach ($g in $homeGames) {
    try {
      if (-not (Test-InRange -Start $g.Start -End $g.Start.AddHours(2.5) -From $From -To $To)) { continue }
      $avail = 'unknown'; $note = $null; $price = $null
      if ($g.State -match '(?i)afgelast|uitgesteld|geannuleerd|vervallen|verplaatst') {
        $avail = 'cancelled'; $note = 'Wedstrijd ' + $g.State
      }
      elseif ($g.Ticket) {
        $ti = Get-GijsTicketInfo $g.Ticket
        if ($ti) {
          $price = $ti.Price
          if ($ti.Availability -eq 'soldout' -or $ti.Availability -eq 'cancelled') { $avail = $ti.Availability; $note = 'Volgens Ticketpoint' }
          elseif ($ti.TextAvailability -eq 'soldout') { $avail = 'soldout'; $note = 'Ticketpoint meldt uitverkocht/gesloten' }
          elseif ($ti.Availability) { $avail = $ti.Availability; $note = 'Online te koop via Ticketpoint' }
          elseif ($ti.HasTypes) { $avail = 'available'; $note = 'Tickettypes te koop via Ticketpoint' }
          else { $avail = 'unknown'; $note = 'Ticketpoint gaf geen duidelijk signaal' }
        }
        else { $note = 'Ticketshop niet bereikbaar' }
      }
      else { $note = 'Geen ticketlink gevonden; mogelijk kaarten aan de kassa' }

      $comp = ($g.Info -split '\s+\S\s+', 2)[0]
      $sub = if ($comp -match '(?i)beker|cup') { 'IJshockey beker' } elseif ($comp -match '(?i)play') { 'IJshockey play-offs' } else { 'IJshockey' }
      $title = $g.Home + ' - ' + $g.Away
      $desc = ('{0}: {1} speelt thuis tegen {2} in Sportcentrum Kardinge.' -f $(if ($comp) { $comp } else { 'IJshockey' }), $g.Home, $g.Away)
      New-Event -Title $title -Start $g.Start -End $g.Start.AddHours(2.5) -Venue $script:GijsVenue -Address $script:GijsAddress `
        -Category 'sport' -Subcategory $sub -Price $price -Availability $avail -AvailabilityNote $note `
        -Url $Source.Url -TicketUrl $g.Ticket -Image $g.AwayLogo -Description $desc
    }
    catch { Write-SourceLog "Wedstrijd overgeslagen ($($g.Home) - $($g.Away)): $($_.Exception.Message)" }
  }
}
