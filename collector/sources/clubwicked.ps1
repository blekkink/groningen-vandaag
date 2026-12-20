# sources/clubwicked.ps1 - Club Wicked, comedyclub (kelder van Wijck, Grote Markt 33; vanaf 2027 in Newscafe).
# De site (Vue-app) leest haar agenda uit een publieke Directus-API: https://wicked-backend.2rb.nl/items/Agenda
# Per show: Name, Description, datum (Nederlandse kloktijd), price, booking_url (Weeztix-shop), zichtbaar en
# status: available / laatste_kaarten / sold_out / presale / draft. De site toont met die status zelf de linten
# "Uitverkocht", "Bijna vol" en "Binnenkort" (presale = verkoop nog niet open). Die status is de beschikbaarheid.
# Locatie volgt dezelfde regel als de site: shows vanaf 1-1-2027 (of met "Newscafe" in de tekst) in Newscafe.
$Source = @{ Id = 'clubwicked'; Name = 'Club Wicked'; Url = 'https://clubwicked.nl/shows'; Priority = 10 }

$script:WkApi = 'https://wicked-backend.2rb.nl/items/Agenda?sort=datum&limit=-1&filter%5Bdatum%5D%5B_gte%5D=%24NOW(-1%20day)'
$script:WkVenue = 'Club Wicked'
$script:WkImage = 'https://clubwicked.nl/img/og-image.jpg'
$script:WkMoveDate = [datetime]'2027-01-01'

function Get-WkAvailability($Item) {
  # -> @(availability, note)
  $st = ([string](Get-Prop $Item 'status')).Trim().ToLowerInvariant()
  $last = Get-Prop $Item 'laatste_kaarten'
  switch -Regex ($st) {
    '^sold_?out$|uitverkocht' { return @('soldout', 'Uitverkocht') }
    'cancel|geannuleerd|afgelast' { return @('cancelled', 'Geannuleerd') }
    '^laatste_kaarten$|^last' { return @('limited', 'Bijna vol') }
    '^presale$' { return @('unknown', 'Kaartverkoop start binnenkort') }
    '^(available|published|beschikbaar)$' {
      if ($last -eq $true) { return @('limited', 'Bijna vol') }
      return @('available', $null)
    }
  }
  if ($last -eq $true) { return @('limited', 'Bijna vol') }
  $a = Get-AvailabilityFromText $st
  if ($a) { return @($a, $st) }
  return @('unknown', "Status '$st' onbekend")
}

function Get-WkPlace($Start, [string]$Text) {
  # -> @(adres, toelichting) ; zelfde regel als de site (Wijck tot 2027, daarna Newscafe; Noorderzon apart)
  $t = $Text.ToLowerInvariant()
  if ($t -match 'noorderzon') { return @($null, 'Op Noorderzon') }
  if ($Start -ge $script:WkMoveDate -or $t -match 'news\s?caf') { return @('Waagplein 5', 'In Newscafe') }
  return @('Grote Markt 33', 'In de kelder van Wijck')
}

function Get-SourceEvents {
  param([datetime]$From, [datetime]$To)

  $j = Invoke-FetchJson -Url $script:WkApi -Headers @{ 'Accept' = 'application/json' }
  $data = Get-Prop $j 'data'
  if ($null -eq $data) {
    $err = Get-PropPath $j 'errors.message'
    throw "Club Wicked: Directus-agenda niet leesbaar ($err)"
  }
  $items = @($data | Where-Object { $null -ne $_ })
  Write-SourceLog "Club Wicked: $($items.Count) komende shows in de API"

  foreach ($it in $items) {
    $name = Get-CleanText ([string](Get-Prop $it 'Name'))
    try {
      if ((Get-Prop $it 'zichtbaar') -eq $false) { continue }
      if (([string](Get-Prop $it 'status')) -eq 'draft') { continue }
      $start = ConvertFrom-IsoDate ([string](Get-Prop $it 'datum'))
      if (-not $start -or -not $name) { continue }
      if ($start -lt $From -or $start -ge $To) { continue }

      $desc = Get-CleanText ([string](Get-Prop $it 'Description'))
      $av = Get-WkAvailability $it
      $place = Get-WkPlace $start ($name + ' ' + $desc)
      $n = $name.ToLowerInvariant()
      $sub = if ($n -match 'open mic') { 'Open mic' } elseif ($n -match 'special') { 'Special' } else { 'Stand-up' }
      $lang = ([string](Get-Prop $it 'taal')).Trim().ToLowerInvariant()
      $txt = $name + ' ' + $desc
      if ($lang -match '^(en|eng|engels|english)$' -or $txt -match '(?i)\(eng\)|in english') { $sub += ' (Engelstalig)' }
      elseif ($lang -match '^(es|esp|spaans|spanish|espa.ol)$' -or $txt -match '(?i)\(esp\)|espa.ol') { $sub += ' (Spaanstalig)' }

      $price = $null
      $pn = ConvertTo-Number (Get-Prop $it 'price')
      if ($null -ne $pn) { $price = if ($pn -le 0) { 'Gratis' } else { Format-Price $pn } }

      $ev = @{
        Title = $name; Start = $start; Venue = $script:WkVenue; Category = 'comedy'; Subcategory = $sub
        Availability = $av[0]; Url = "https://clubwicked.nl/shows?show=$([string](Get-Prop $it 'id'))"; Image = $script:WkImage
      }
      if ($place[0]) { $ev.Address = $place[0] }
      if ($price) { $ev.Price = $price }
      if ($av[1]) { $ev.AvailabilityNote = $av[1] }
      $bu = ([string](Get-Prop $it 'booking_url')).Trim().TrimEnd('?')
      if ($bu) {
        # zoals de site: date/time in de Weeztix-link op de show zetten (de opgeslagen waarden zijn verouderd)
        if ($bu -notmatch '^https?://') { $bu = 'https://' + $bu }
        $parts = $bu.Split([char[]]'?', 2)
        $q = [System.Collections.Generic.List[string]]::new()
        if ($parts.Count -gt 1) { foreach ($p in $parts[1].Split('&')) { if ($p -and $p -notmatch '^(date|time)=') { $q.Add($p) } } }
        $q.Add('date=' + $start.ToString('yyyy-MM-dd', $script:Inv))
        $q.Add('time=' + [uri]::EscapeDataString($start.ToString('yyyy-MM-dd HH:mm', $script:Inv)))
        $ev.TicketUrl = $parts[0] + '?' + ($q.ToArray() -join '&')
      }
      $d = (($place[1] + '. ') + $desc).Trim()
      if ($d) { $ev.Description = $d }
      New-Event @ev
    }
    catch { Write-SourceLog "Club Wicked: fout bij '$name': $($_.Exception.Message)" }
  }
}
