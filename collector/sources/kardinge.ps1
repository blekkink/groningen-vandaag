# sources/kardinge.ps1 - Sportcentrum Kardinge (Sport050): vrij schaatsen, recreatief zwemmen, banen zwemmen en
# bijzondere publieksactiviteiten (bijv. WinterFun) per dag, met de echte tijdsblokken als sessies.
# Rooster: JSON-API achter sport050.nl/sportlocaties/intern/sportcentrum-kardinge/openingstijden:
#   GET https://sport050.nl/api/get_location_events/?days=<n>&page=244&start_datum=<dd-MM-yyyy>
#   -> events[] { datum, special_day, items[] { start_tijd, eind_tijd, naam, extra_info (bad/baan), open } }.
#   Gesloten dagen (Kerst, Nieuwjaar) ontbreken gewoon; open=false-blokken worden overgeslagen; dweilpauzes komen
#   in de toelichting. Groepslessen/zwemles (inschrijving nodig) worden overgeslagen.
# Beschikbaarheid: walkin - losse kaartjes aan de balie of online (mijn.sport050.nl), geen reservering of
#   capaciteitsinformatie per tijdsblok. Prijzen (losse kaart) van de activiteitpagina's van sport050.nl.
$Source = @{ Id = 'kardinge'; Name = 'Sportcentrum Kardinge'; Url = 'https://sport050.nl/sportlocaties/intern/sportcentrum-kardinge/openingstijden'; Priority = 10 }

$script:KarVenue = 'Sportcentrum Kardinge'
$script:KarAddress = 'Kardingerplein 1, 9735 AA Groningen'
$script:KarPageId = 244
$script:KarBase = 'https://sport050.nl/sportlocaties/intern/sportcentrum-kardinge/activiteiten/'

function Get-KarPageInfo([string]$Slug) {
  # Prijs (losse kaart, laag-hoog) en og:image van een activiteitpagina. Fouten -> lege info.
  $info = @{ Price = $null; Image = $null }
  try {
    $html = Invoke-Fetch -Url ($script:KarBase + $Slug)
    $text = ConvertTo-PlainText $html
    $m = [regex]::Match($text, '(?im)^\s*losse kaart\b(.*)$')
    if ($m.Success) {
      $nums = New-Object System.Collections.Generic.List[double]
      foreach ($pm in [regex]::Matches($m.Groups[1].Value, '(\d+[.,]\d{2})')) {
        $n = ConvertTo-Number $pm.Groups[1].Value
        if ($null -ne $n -and $n -gt 0) { $nums.Add($n) }
      }
      if ($nums.Count) {
        $info.Price = Format-Price (($nums | Measure-Object -Minimum).Minimum) (($nums | Measure-Object -Maximum).Maximum)
      }
    }
    $og = [regex]::Match($html, '<meta[^>]+property="og:image"[^>]+content="([^"]+)"')
    if (-not $og.Success) { $og = [regex]::Match($html, '<meta[^>]+content="([^"]+)"[^>]+property="og:image"') }
    if ($og.Success) { $info.Image = [System.Net.WebUtility]::HtmlDecode($og.Groups[1].Value) }
  }
  catch { Write-SourceLog "Activiteitpagina $Slug niet gelezen: $($_.Exception.Message)" }
  return $info
}

function ConvertTo-KarTime([datetime]$Day, [string]$Text) {
  $m = [regex]::Match([string]$Text, '^\s*(\d{1,2}):(\d{2})')
  if (-not $m.Success) { return $null }
  return $Day.Date.AddHours([int]$m.Groups[1].Value).AddMinutes([int]$m.Groups[2].Value)
}

function Get-KarGroup([string]$Name) {
  # Indeling van een roosterregel; $null = overslaan.
  if ($Name -match '(?i)dweilpauze') { return 'dweil' }
  if ($Name -match '(?i)^recreatief schaatsen') { return 'schaatsen' }
  if ($Name -match '(?i)^recreatief ijshockey') { return 'ijshockey' }
  if ($Name -match '(?i)^banen ?zwemmen') { return 'banen' }
  if ($Name -match '(?i)zwemmen recreatief|recreatief zwemmen|gezins\w* zwemmen|vrij zwemmen') { return 'zwemmen' }
  if ($Name -match '(?i)groepsles|zwemles|schaatsles|les\b|cursus|clinic|aquasport|aquafit|aquajog|aquatech|training|schoolzwemmen|schoolschaatsen|reserver|besloten|verhuur|vereniging|wedstrijdzwemmen') { return $null }
  return 'special'
}

function Format-KarSlots($Slots) {
  # "09:00-16:00, 20:45-22:15". Let op: @($lijst) op een List[object] geeft in PS 5.1 (26100) een fout; daarom pipen.
  return (($Slots | Sort-Object Start | ForEach-Object { $_.Start.ToString('HH:mm') + '-' + $_.End.ToString('HH:mm') }) -join ', ')
}

function Get-SourceEvents {
  param([datetime]$From, [datetime]$To)

  $days = [int][math]::Ceiling(($To - $From.Date).TotalDays)
  if ($days -lt 1) { $days = 1 }
  if ($days -gt 31) { $days = 31 }
  $startText = $From.ToString('dd-MM-yyyy', $script:Inv)
  $apiFmt = 'https://sport050.nl/api/get_location_events/?days={0}&page={1}&start_datum={2}'
  $data = $null
  try { $data = Invoke-FetchJson -Url ($apiFmt -f $days, $script:KarPageId, $startText) }
  catch { Write-SourceLog "Rooster-API (pagina $($script:KarPageId)) faalde: $($_.Exception.Message)" }
  if ($null -eq $data -or @(Get-Prop $data 'events').Count -eq 0) {
    # Het pagina-id (Wagtail-id van de openingstijdenpagina) kan veranderd zijn: opnieuw uitlezen.
    $page = Invoke-Fetch -Url $Source.Url
    $pm = [regex]::Match($page, 'pageID\\?":\s*(\d+)')
    if ($pm.Success -and [int]$pm.Groups[1].Value -ne $script:KarPageId) {
      Write-SourceLog "Ander pagina-id gevonden: $($pm.Groups[1].Value)"
      $data = Invoke-FetchJson -Url ($apiFmt -f $days, [int]$pm.Groups[1].Value, $startText)
    }
  }
  if ($null -eq $data -or $null -eq (Get-Prop $data 'events')) { throw 'Rooster van Kardinge niet leesbaar (geen events uit sport050.nl/api/get_location_events)' }
  $dayList = @(Get-Prop $data 'events')
  Write-SourceLog ("Rooster: {0} dagen met activiteiten" -f $dayList.Count)
  if ($dayList.Count -eq 0) { Write-SourceLog 'Geen roosterdagen in dit venster (gesloten?)'; return }

  $skate = Get-KarPageInfo 'recreatief-schaatsen'
  $swim = Get-KarPageInfo 'recreatief-zwemmen'
  $walkNote = 'Losse kaartjes aan de balie of online via mijn.sport050.nl; geen reservering nodig'

  foreach ($d in $dayList) {
    try {
      $day = ConvertFrom-DutchDate ([string](Get-Prop $d 'datum'))
      if (-not $day) { Write-SourceLog "Onbekende datum '$(Get-Prop $d 'datum')'"; continue }
      $day = $day.Date
      $special = Get-Prop $d 'special_day'
      $specialText = ''
      if ($special -is [string]) { $specialText = $special }
      elseif ($null -ne $special) {
        foreach ($k in @('naam', 'name', 'titel', 'title', 'omschrijving', 'description')) {
          $v = [string](Get-Prop $special $k)
          if ($v) { $specialText = $v; break }
        }
      }
      if ($specialText) { $specialText = (Get-CleanText $specialText) + '. ' }

      $groups = @{}
      foreach ($it in @(Get-Prop $d 'items')) {
        if ($null -eq $it) { continue }
        if ((Get-Prop $it 'open') -eq $false) { continue }
        $name = Get-CleanText ([string](Get-Prop $it 'naam'))
        $where = Get-CleanText ([string](Get-Prop $it 'extra_info'))
        $grp = Get-KarGroup $name
        if (-not $grp) { continue }
        $st = ConvertTo-KarTime $day ([string](Get-Prop $it 'start_tijd'))
        $en = ConvertTo-KarTime $day ([string](Get-Prop $it 'eind_tijd'))
        if (-not $st) { continue }
        if (-not $en -or $en -le $st) { $en = $st.AddHours(1) }
        $key = if ($grp -eq 'special') { 'special|' + $name } else { $grp }
        if (-not $groups.ContainsKey($key)) { $groups[$key] = [System.Collections.Generic.List[object]]::new() }
        $groups[$key].Add([pscustomobject]@{ Start = $st; End = $en; Name = $name; Plek = $where })
      }

      $dweil = if ($groups.ContainsKey('dweil')) { Format-KarSlots $groups['dweil'] } else { '' }

      foreach ($key in @($groups.Keys)) {
        if ($key -eq 'dweil') { continue }
        $slots = @($groups[$key].ToArray() | Sort-Object Start, Plek)
        $first = ($slots | Measure-Object -Property Start -Minimum).Minimum
        $last = ($slots | Measure-Object -Property End -Maximum).Maximum
        if (-not (Test-InRange -Start $first -End $last -From $From -To $To)) { continue }

        # Sessies: een per begintijd; banen/baden met dezelfde begintijd samen in het label.
        $sessions = [System.Collections.Generic.List[object]]::new()
        foreach ($sg in @($slots | Group-Object { $_.Start.ToString('HHmm') } | Sort-Object Name)) {
          $s0 = $sg.Group[0]
          $endMax = ($sg.Group | Measure-Object -Property End -Maximum).Maximum
          $places = (@($sg.Group | ForEach-Object { $w = $_.Plek; if ($_.Name -match '\(([^)]*)\)') { $w = $w + ' (' + $matches[1] + ')' }; $w } | Where-Object { $_ } | Select-Object -Unique) -join ' + ')
          $label = ('tot {0}' -f ([datetime]$endMax).ToString('HH:mm'))
          if ($places) { $label = $places + ', ' + $label }
          $sessions.Add((New-Session -Start $s0.Start -Availability 'walkin' -Label $label))
        }

        # Openingstijden per baan/bad als tekst.
        $hoursParts = @()
        foreach ($wg in @($slots | Group-Object Plek | Sort-Object Name)) {
          $nm = if ($wg.Name) { $wg.Name } else { 'Open' }
          $hoursParts += ($nm + ' ' + (Format-KarSlots $wg.Group))
        }
        $hours = $hoursParts -join '; '

        switch -Regex ($key) {
          '^schaatsen$' {
            $title = 'Vrij schaatsen'; $sub = 'Schaatsen'; $price = $skate.Price; $img = $skate.Image
            $url = $script:KarBase + 'recreatief-schaatsen'; $ticket = 'https://mijn.sport050.nl/recreatief-schaatsen'
            $desc = $specialText + 'Recreatief schaatsen in Sportcentrum Kardinge: ' + $hours + '.'
            if ($dweil) { $desc = $desc + ' Dweilpauzes 400-meterbaan: ' + $dweil + '.' }
            $desc = $desc + ' Handschoenen verplicht; schaatsen te huur.'
          }
          '^ijshockey$' {
            $title = 'Vrij ijshockey'; $sub = 'IJshockey'; $price = $skate.Price; $img = $skate.Image
            $url = $script:KarBase + 'recreatief-schaatsen'; $ticket = 'https://mijn.sport050.nl/recreatief-schaatsen'
            $desc = $specialText + 'Recreatief ijshockey (vaak op een deel van de baan) in Sportcentrum Kardinge: ' + $hours + '. Met een gewoon schaatskaartje.'
          }
          '^zwemmen$' {
            $title = 'Recreatief zwemmen'; $sub = 'Zwemmen'; $price = $swim.Price; $img = $swim.Image
            $url = $script:KarBase + 'recreatief-zwemmen'; $ticket = 'https://mijn.sport050.nl/zwembad-kardinge'
            $desc = $specialText + 'Vrij zwemmen in Sportcentrum Kardinge: ' + $hours + '.'
            if (@($slots | Where-Object { $_.Name -match '(?i)gezin' }).Count) { $desc = $desc + ' Met gezinsochtend.' }
          }
          '^banen$' {
            $title = 'Banen zwemmen'; $sub = 'Zwemmen'; $price = $swim.Price; $img = $swim.Image
            $url = $script:KarBase + 'banen-zwemmen'; $ticket = 'https://mijn.sport050.nl/zwembad-kardinge'
            $desc = $specialText + 'Baantjes zwemmen in Sportcentrum Kardinge: ' + $hours + '.'
          }
          default {
            $nm = $slots[0].Name
            $title = if ($nm -match '(?i)^winterfun') { 'WinterFun Kardinge' } else { $nm }
            $onIce = @($slots | Where-Object { $_.Plek -match '(?i)baan|hal|ijs' }).Count -gt 0
            $sub = if ($onIce) { 'Schaatsen' } else { 'Zwemmen' }
            $price = if ($onIce) { $skate.Price } else { $swim.Price }
            $img = if ($onIce) { $skate.Image } else { $swim.Image }
            $url = if ($nm -match '(?i)winterfun') { $script:KarBase + 'winterfun-kardinge' } else { $Source.Url }
            $ticket = if ($onIce) { 'https://mijn.sport050.nl/recreatief-schaatsen' } else { 'https://mijn.sport050.nl/zwembad-kardinge' }
            $desc = $specialText + $title + ' in Sportcentrum Kardinge: ' + $hours + '.'
            if ($nm -match '(?i)winterfun') { $desc = $desc + ' De ijsbaanregels gaan los: sleetjes, opblaasbanden en driewielers mogen mee het ijs op; met een gewoon schaatskaartje.' }
          }
        }

        $sessArr = $sessions.ToArray()
        if ($sessArr.Count -le 1) { $sessArr = $null }
        New-Event -Title $title -Start $first -End $last -Venue $script:KarVenue -Address $script:KarAddress `
          -Category 'actief' -Subcategory $sub -Price $price -Availability 'walkin' -AvailabilityNote $walkNote `
          -Url $url -TicketUrl $ticket -Image $img -Description $desc -Hours $hours -Sessions $sessArr
      }
    }
    catch { Write-SourceLog "Dag $(Get-Prop $d 'datum') overgeslagen: $($_.Exception.Message) (regel $($_.InvocationInfo.ScriptLineNumber))" }
  }
}
