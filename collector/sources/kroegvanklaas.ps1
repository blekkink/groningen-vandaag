# sources/kroegvanklaas.ps1 - Kroeg van Klaas (Oosterweg 26): live muziek in een bruin cafe.
# De concertagenda op kroegvanklaas.nl bestaat uit posters met de datum als bestandsnaam
# (posters/2026-12-19.png). Band en aanvangstijd staan alleen op de poster (afbeelding), dus:
# een dagitem per posterdatum met de poster als afbeelding. Cafe-optredens zonder kaartverkoop -> walkin.
# Posters zonder datum in de naam (feestdagen, wk, ...) zijn mededelingen en worden overgeslagen.
$Source = @{ Id = 'kroegvanklaas'; Name = 'Kroeg van Klaas'; Url = 'https://www.kroegvanklaas.nl/'; Priority = 10 }

$script:KvkBase = 'https://www.kroegvanklaas.nl/'

function Get-SourceEvents {
  param([datetime]$From, [datetime]$To)

  $html = Invoke-Fetch -Url $script:KvkBase
  if ($html -notmatch '(?i)agenda') { throw 'Kroeg van Klaas: agendapagina niet herkend (opmaak veranderd?)' }
  $posters = @([regex]::Matches($html, '<img[^>]*src="([^"]*posters/(\d{4})-(\d{2})-(\d{2})[^"/]*\.(?:png|jpe?g|gif|webp))"', 'IgnoreCase'))
  if ($posters.Count -eq 0) { Write-SourceLog 'Geen posters met een datum gevonden'; return }

  $seen = @{}
  foreach ($m in $posters) {
    try {
      $iso = $m.Groups[2].Value + '-' + $m.Groups[3].Value + '-' + $m.Groups[4].Value
      if ($seen.ContainsKey($iso)) { continue }
      $seen[$iso] = $true
      $day = ConvertFrom-IsoDate ($iso + 'T00:00:00')
      if (-not $day -or $day -lt $From.Date -or $day -ge $To) { continue }
      $img = Resolve-Url $script:KvkBase $m.Groups[1].Value
      $cafe = 'caf' + [char]0xE9
      New-Event -Title 'Live muziek in Kroeg van Klaas' -Start $day -End $day -AllDay -Hours 'zie poster' `
        -Venue 'Kroeg van Klaas' -Address 'Oosterweg 26' -Category 'muziek' -Subcategory ('Live muziek (' + $cafe + ')') `
        -Availability 'walkin' -AvailabilityNote ($cafe.Substring(0, 1).ToUpperInvariant() + $cafe.Substring(1) + '-optreden zonder kaartverkoop; entree staat op de poster') -Url $script:KvkBase -Image $img `
        -Description ('Optreden in het bruine buurt' + $cafe + ' Kroeg van Klaas in de Oosterpoortwijk. Band en aanvangstijd staan op de poster.')
    }
    catch { Write-SourceLog "Poster overgeslagen: $($_.Exception.Message)" }
  }
}
