# sources/pathe-biosagenda.ps1 - RESERVE voor Pathe Groningen: de speeltijden via biosagenda.nl.
#   Waarom: pathe.nl weigert verzoeken van de servers van GitHub (HTTP 403). Die blokkade omzeilen we niet.
#   Biosagenda (robots.txt: alles toegestaan) toont dezelfde voorstellingen, met per voorstelling de
#   boekingslink van Pathe (s.pathe.nl/.../booking).
#   Een request: https://www.biosagenda.nl/films-bioscoop_pathe-groningen_128.html
#     per film een blok (schema.org ScreeningEvent) met titel, poster, genres, korte omschrijving en per
#     voorstelling <span itemprop="startDate" content="jjjj-mm-ddThh:mm"><a href="...booking">.
#   Biosagenda zegt niets over uitverkochte voorstellingen: beschikbaarheid 'unknown', dus in de app
#   standaard verborgen (besluit Alex, 2026-12-20).
#   FallbackFor = 'pathe': collect.ps1 gebruikt deze items alleen als de bron pathe in dezelfde run
#   faalt of niets vindt. Werkt pathe.nl wel (zoals vanaf de pc), dan blijft deze bron reserve.
$Source = @{
  Id = 'pathe-biosagenda'; Name = ('Path' + [char]0xE9 + ' Groningen (via Biosagenda)')
  Url = 'https://www.biosagenda.nl/films-bioscoop_pathe-groningen_128.html'; Priority = 1; FallbackFor = 'pathe'
}

# Zelfde plek als sources\pathe.ps1, zodat dubbelingen worden herkend
$script:BaVenue = 'Path' + [char]0xE9 + ' Groningen'
$script:BaAddress = 'Gedempte Zuiderdiep 78, Groningen'
$script:BaNote = 'Of er nog plaats is, zie je bij het boeken bij Path' + [char]0xE9

function Get-SourceEvents {
  param([datetime]$From, [datetime]$To)
  $now = Get-NowNL
  $html = Invoke-Fetch -Url $Source.Url
  $parts = [regex]::Split($html, 'itemtype="https?://schema\.org/ScreeningEvent"')
  if ($parts.Length -lt 2) { throw 'Biosagenda: geen films (ScreeningEvent) op de pagina gevonden' }
  Write-SourceLog ('{0} films op de pagina' -f ($parts.Length - 1))

  for ($k = 1; $k -lt $parts.Length; $k++) {
    $p = $parts[$k]
    $title = '?'
    try {
      $title = Get-CleanText ([regex]::Match($p, '(?s)<h3\b[^>]*itemprop="name"[^>]*>(.*?)</h3>').Groups[1].Value)
      if (-not $title) { continue }
      $info = Get-Attr ([regex]::Match($p, '<a\b[^>]*itemprop="url"[^>]*>').Value) 'href'
      $img = Get-Attr ([regex]::Match($p, '<img\b[^>]*itemprop="image"[^>]*>').Value) 'src'
      $desc = Get-CleanText ([regex]::Match($p, '(?s)<span itemprop="description">(.*?)</span>').Groups[1].Value)
      # "Actie, Avontuur, Science Fiction, 2026" -> genres zonder jaartal
      $genres = Get-CleanText ([regex]::Match($p, '(?s)<div class="content_padding fade no_pad_top">(.*?)<br').Groups[1].Value)
      $genres = ($genres -replace ',?\s*\b(19|20)\d{2}\s*$', '').Trim(' ', ',')

      # Voorstellingen, per dag gegroepeerd
      $byDay = [ordered]@{}
      foreach ($m in [regex]::Matches($p, 'itemprop="startDate" content="([^"]+)"\s*>\s*(?:<a\b([^>]*)>)?')) {
        $start = ConvertFrom-IsoDate $m.Groups[1].Value
        if ($null -eq $start -or $start.Date -lt $From.Date -or $start -ge $To) { continue }
        if ($start -lt $now) { continue }
        $ticket = $null
        if ($m.Groups[2].Success) {
          $href = Get-Attr ('<a ' + $m.Groups[2].Value + '>') 'href'
          if ($href -match '^https://([a-z0-9-]+\.)*pathe\.nl/') { $ticket = $href }
        }
        $dk = $start.ToString('yyyy-MM-dd', $script:Inv)
        if (-not $byDay.Contains($dk)) { $byDay[$dk] = [System.Collections.Generic.List[object]]::new() }
        $byDay[$dk].Add([pscustomobject]@{ Start = $start; TicketUrl = $ticket })
      }

      foreach ($dk in @($byDay.Keys)) {
        $sorted = @($byDay[$dk] | Sort-Object Start)
        $sess = @(foreach ($s in $sorted) { New-Session -Start $s.Start -TicketUrl $s.TicketUrl -Availability 'unknown' })
        New-Event -Title $title -Start $sorted[0].Start -Venue $script:BaVenue -Address $script:BaAddress `
          -Category 'film' -Subcategory $genres -Availability 'unknown' -AvailabilityNote $script:BaNote `
          -Url $info -TicketUrl $sorted[0].TicketUrl -Image $img -Description $desc -Sessions $sess
      }
    }
    catch { Write-SourceLog "FOUT film '$title': $($_.Exception.Message)" }
  }
}
