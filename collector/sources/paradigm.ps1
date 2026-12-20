# sources/paradigm.ps1 - Paradigm (techno-club, Het Zeefgebouw, Suikerlaan 2).
# Agenda: paradigm050.com/events/ (microdata per evenement: startDate, locatie, naam, beschrijving).
# Per evenement in het bereik de detailpagina: eindtijd, line-up en de knop (BUY TICKETS / SOLD OUT).
# Beschikbaarheid volgt die knop op de site: de Weeztix-ticketshop zelf is een JavaScript-app met
# botbescherming en wordt niet uitgelezen.
$Source = @{ Id = 'paradigm'; Name = 'Paradigm'; Url = 'https://paradigm050.com/events/'; Priority = 10 }

$script:ParBase = 'https://paradigm050.com'
$script:ParAddress = 'Suikerlaan 2'

function ConvertFrom-ParDate([string]$Content) {
  # "2026-12-31GMT+020022:00" of "31-12-2026GMT+020022:00" -> lokale tijd (de GMT-aanduiding klopt niet en wordt genegeerd)
  $m = [regex]::Match($Content, '^(\d{4})-(\d{1,2})-(\d{1,2})GMT[+-]\d{4}(\d{1,2}):(\d{2})')
  if ($m.Success) { $y = $m.Groups[1].Value; $mo = $m.Groups[2].Value; $d = $m.Groups[3].Value; $h = $m.Groups[4].Value; $mi = $m.Groups[5].Value }
  else {
    $m = [regex]::Match($Content, '^(\d{1,2})-(\d{1,2})-(\d{4})GMT[+-]\d{4}(\d{1,2}):(\d{2})')
    if (-not $m.Success) { return $null }
    $d = $m.Groups[1].Value; $mo = $m.Groups[2].Value; $y = $m.Groups[3].Value; $h = $m.Groups[4].Value; $mi = $m.Groups[5].Value
  }
  return ConvertFrom-IsoDate ('{0}-{1:00}-{2:00}T{3:00}:{4}:00' -f $y, [int]$mo, [int]$d, [int]$h, $mi)
}

function Get-ParItems([string]$Html) {
  $parts = [regex]::Split($Html, '<div class="agenda-item(?![\w-])')
  for ($i = 1; $i -lt $parts.Count; $i++) {
    $p = $parts[$i]
    $url = [regex]::Match($p, '<a href="([^"]+)" itemprop="url"').Groups[1].Value
    $start = ConvertFrom-ParDate ([regex]::Match($p, 'itemprop="startDate" content="([^"]+)"').Groups[1].Value)
    if (-not $url -or -not $start) { continue }
    [pscustomobject]@{
      Url         = $url
      Start       = $start
      Title       = Get-CleanText ([regex]::Match($p, '<h2 itemprop="name">(.*?)</h2>', 'Singleline').Groups[1].Value)
      Location    = Get-CleanText ([regex]::Match($p, 'itemprop="location".*?<span itemprop="name">(.*?)</span>', 'Singleline').Groups[1].Value)
      Description = Get-CleanText ([regex]::Match($p, '<div itemprop="description">(.*?)</div>', 'Singleline').Groups[1].Value)
      Image       = [regex]::Match($p, 'background:\s*url\(([^)]+)\)').Groups[1].Value
    }
  }
}

function Get-SourceEvents {
  param([datetime]$From, [datetime]$To)

  $html = Invoke-Fetch -Url ($script:ParBase + '/events/')
  $items = @(Get-ParItems $html)
  if ($items.Count -eq 0) { throw 'Paradigm: geen evenementen in de agenda gevonden (opmaak veranderd?)' }

  foreach ($it in $items) {
    try {
      if ($it.Start -lt $From.AddDays(-1) -or $it.Start -ge $To) { continue }
      $end = $null; $cta = ''; $lineup = $null; $ticketUrl = $null
      try {
        $d = Invoke-Fetch -Url $it.Url
        $end = ConvertFrom-ParDate ([regex]::Match($d, 'itemprop="endDate" content="([^"]+)"').Groups[1].Value)
        $ctaHtml = [regex]::Match($d, '<div class="cta-block">(.*?)</div>', 'Singleline').Groups[1].Value
        $cta = Get-CleanText $ctaHtml
        $th = [regex]::Match($ctaHtml, '<a href="([^"]+)"[^>]*>\s*(?:BUY )?TICKETS', 'IgnoreCase').Groups[1].Value
        if ($th) { $ticketUrl = Resolve-Url $it.Url $th }
        $content = Get-CleanText ([regex]::Match($d, 'itemprop="description">(.*?)<div class="cta-block">', 'Singleline').Groups[1].Value)
        $lm = [regex]::Match($content, '(?i)line-?up(?:\s*\(a-z\))?\s*:?\s*(.+)$')
        if ($lm.Success) { $lineup = $lm.Groups[1].Value.Trim(); $content = $content.Substring(0, $lm.Index).Trim() }
        if ($content.Length -gt ($it.Description -replace '\s*\[\S*\]\s*$', '').Length) { $it.Description = $content }
      }
      catch { Write-SourceLog "Paradigm-detail niet gelezen ($($it.Url)): $($_.Exception.Message)" }
      if ($end -and $end -le $it.Start) { $end = $null }
      if (-not (Test-InRange -Start $it.Start -End $end -From $From -To $To)) { continue }

      $all = ($it.Title + ' ' + $it.Description + ' ' + $cta)
      $avail = 'unknown'; $note = $null
      if ($all -match '(?i)cancel+ed|geannuleerd|afgelast|postponed|verplaatst') { $avail = 'cancelled' }
      elseif ($cta -match '(?i)sold ?out|uitverkocht') { $avail = 'soldout'; $ticketUrl = $null }
      elseif ($all -match '(?i)tickets will become available|available (again )?soon|kaartverkoop (start|volgt)') { $note = 'Kaartverkoop nog niet open' }
      elseif ($ticketUrl) { $avail = 'available'; $note = 'Volgens de ticketknop op de site' }
      else { $note = 'Geen ticketknop op de site' }

      $venue = $it.Location
      if (-not $venue) { $venue = 'Paradigm' }
      if ($venue -match '(?i)zeefgebouw') { $venue = 'Het Zeefgebouw (Paradigm)' }
      $sub = 'Techno'
      if ($it.Title -match '(?i)festival|planet paradigm') { $sub = 'Festival' }

      $desc = $it.Description
      if ($desc -match '(?i)more info soon') { $desc = ($desc -replace '(?i)\s*more info soon!?', '').Trim() }
      if ($it.Title -notmatch '(?i)paradigm') { $desc = ('Paradigm-clubnacht. ' + $desc).Trim() }
      if ($lineup -and $desc -notmatch [regex]::Escape($lineup.Substring(0, [Math]::Min(20, $lineup.Length)))) { $desc = ($desc + ' Line-up: ' + $lineup).Trim() }

      New-Event -Title $it.Title -Start $it.Start -End $end -Venue $venue -Address $script:ParAddress `
        -Category 'uitgaan' -Subcategory $sub -Availability $avail -AvailabilityNote $note `
        -Url $it.Url -TicketUrl $ticketUrl -Image $it.Image -Description $desc
    }
    catch { Write-SourceLog "Paradigm-evenement '$($it.Title)' overgeslagen: $($_.Exception.Message)" }
  }
}
