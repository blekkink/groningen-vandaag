# =====================================================================
# lib.ps1 - gedeelde hulpfuncties voor de verzamelaar van "Vandaag in Groningen"
# =====================================================================
# Draait op Windows PowerShell 5.1: lokaal op de pc en op GitHub Actions (windows-latest).
# collect.ps1 start per bron een eigen runspace met:  . lib.ps1 ; . sources\<id>.ps1
# en roept daarna  Get-SourceEvents -From <datum> -To <datum>  aan.
#
# Afspraken voor een bronbestand (sources\<id>.ps1):
#   $Source = @{ Id = '<id>'; Name = '<naam>'; Url = '<agenda-url>'; Priority = 10 }
#       Priority: 10 = eigen site van locatie/organisator (leidend bij dubbelingen),
#                  5 = ticketplatform,  1 = verzamelagenda.
#       Optioneel FallbackFor = '<id>': reservebron, alleen gebruikt als bron <id> in dezelfde run faalt.
#   function Get-SourceEvents { param([datetime]$From, [datetime]$To) ... }
#       Geeft New-Event-objecten voor alles wat (deels) in [From, To) valt, Nederlandse tijd.
#   - Alle HTTP via Invoke-Fetch / Invoke-FetchJson (curl.exe, cache, beleefde pauzes).
#   - Tijden NOOIT via Get-Date of [datetime]::Parse op tekst: gebruik ConvertFrom-IsoDate,
#     ConvertFrom-DutchDate, ConvertFrom-UnixTime en ConvertTo-NLTime (de runner draait in UTC).
#   - Beschikbaarheid zo goed mogelijk bepalen (Get-SchemaAvailability, Get-AvailabilityFromText).
#   - .ps1-bestanden zijn puur ASCII (PowerShell 5.1 leest ze anders verkeerd in):
#     schrijf niet-ASCII als [char]0x20AC of in een regex als \xE9 (nooit backslash-u-codes via de Write-tool: die worden echte tekens).
#   - Functies die lijsten teruggeven, altijd aanroepen als @(Functie ...).
# =====================================================================

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$script:UserAgent = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36'
$script:NLZone = [TimeZoneInfo]::FindSystemTimeZoneById('W. Europe Standard Time')
$script:Inv = [Globalization.CultureInfo]::InvariantCulture
$script:Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$script:FetchCache = @{}
$script:FetchCount = 0
$script:MaxFetches = 250
$script:MinHostGapMs = 300
$script:HostLastHit = @{}
$script:LastStatus = 0
$script:SourceLog = New-Object System.Collections.Generic.List[string]
if ($null -eq $script:EchoLog) { $script:EchoLog = $false }
$script:WorkDir = Join-Path ([IO.Path]::GetTempPath()) ('gv-' + [guid]::NewGuid().ToString('N').Substring(0, 10))
[void](New-Item -ItemType Directory -Force -Path $script:WorkDir)

# Toegestane categorieen (de app toont hiervoor Nederlandse labels):
#   theater   theater, dans, musical, opera, jeugdtheater
#   muziek    concerten (pop, klassiek, jazz, koor, orgel), live muziek in cafe's
#   comedy    stand-up comedy en cabaret
#   film      bioscoop en filmhuis
#   sport     wedstrijden en sportevenementen om te kijken of aan mee te doen
#   lezing    lezingen, debatten, talks, rondleidingen met spreker
#   uitgaan   clubnachten, feesten, dj's
#   evenement markten, festivals, buitenevenementen op pleinen en in parken
#   expo      tentoonstellingen en musea
#   workshop  workshops, cursussen, proeflessen
#   familie   speciaal voor kinderen en gezinnen
#   actief    zelf sporten/bewegen: schaatsen, zwemmen, klimmen (vrije uren)
#   sale      winkelen: sales, koopzondagen, braderieen
#   overig    al het andere
$script:Categories = @('theater', 'muziek', 'comedy', 'film', 'sport', 'lezing', 'uitgaan', 'evenement', 'expo', 'workshop', 'familie', 'actief', 'sale', 'overig')

# Beschikbaarheid:
#   available  kaarten/plaatsen te koop of te reserveren
#   limited    laatste kaarten / bijna uitverkocht
#   soldout    uitverkocht of alleen nog wachtlijst  (wordt NIET getoond)
#   cancelled  geannuleerd, afgelast of verplaatst    (wordt NIET getoond)
#   walkin     geen kaartje nodig: vrije toegang, binnenlopen
#   unknown    niet vast te stellen (app toont "check de site")
$script:Availabilities = @('available', 'limited', 'soldout', 'cancelled', 'walkin', 'unknown')

if (-not ('GvText' -as [type])) {
  Add-Type -TypeDefinition @'
public static class GvText {
  // Geeft het gebalanceerde JSON-object of -array terug dat op index start begint ('{' of '[').
  public static string ExtractBalanced(string s, int start) {
    if (s == null || start < 0 || start >= s.Length) return null;
    int depth = 0; bool inStr = false; char quote = '\0'; bool esc = false;
    for (int i = start; i < s.Length; i++) {
      char c = s[i];
      if (inStr) {
        if (esc) esc = false;
        else if (c == '\\') esc = true;
        else if (c == quote) inStr = false;
        continue;
      }
      if (c == '"') { inStr = true; quote = c; continue; }
      if (c == '{' || c == '[') depth++;
      else if (c == '}' || c == ']') { depth--; if (depth == 0) return s.Substring(start, i - start + 1); }
    }
    return null;
  }
}
'@
}

# ---------------------------------------------------------------------
# Logboek
# ---------------------------------------------------------------------
function Write-SourceLog([string]$Message) {
  $line = '{0} {1}' -f ([DateTime]::UtcNow.ToString('HH:mm:ss')), $Message
  $script:SourceLog.Add($line)
  if ($script:EchoLog) { Write-Host $line }
}

# ---------------------------------------------------------------------
# Tijd (alles in Nederlandse tijd, DateTimeKind.Unspecified)
# ---------------------------------------------------------------------
function ConvertTo-NLTime([datetime]$Date) {
  # Zet elke DateTime om naar Nederlandse kloktijd (Kind = Unspecified).
  # Utc en Local worden omgerekend; Unspecified wordt al als Nederlandse tijd gezien.
  if ($Date.Kind -eq [DateTimeKind]::Utc) { $d = [TimeZoneInfo]::ConvertTimeFromUtc($Date, $script:NLZone) }
  elseif ($Date.Kind -eq [DateTimeKind]::Local) { $d = [TimeZoneInfo]::ConvertTime($Date, $script:NLZone) }
  else { $d = $Date }
  return [datetime]::SpecifyKind($d, [DateTimeKind]::Unspecified)
}

function Get-NowNL { return ConvertTo-NLTime ([DateTime]::UtcNow) }
function Get-TodayNL { return (Get-NowNL).Date }

function ConvertTo-IsoNL([datetime]$Date) {
  # "2026-12-17T20:15:00+01:00"
  $d = ConvertTo-NLTime $Date
  $off = $script:NLZone.GetUtcOffset($d)
  $sign = if ($off -lt [TimeSpan]::Zero) { '-' } else { '+' }
  return $d.ToString('yyyy-MM-ddTHH:mm:ss', $script:Inv) + $sign + $off.ToString('hh\:mm')
}

function ConvertFrom-IsoDate([string]$Text) {
  # ISO-datum of -datumtijd naar Nederlandse tijd. Met offset of Z: omgerekend.
  # Zonder offset: wordt als Nederlandse kloktijd gezien. Geeft $null bij ongeldige invoer.
  if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
  $t = $Text.Trim()
  try {
    if ($t -match '^\d{4}-\d{2}-\d{2}$') { return [datetime]::ParseExact($t, 'yyyy-MM-dd', $script:Inv) }
    if ($t -match '(Z|[+-]\d{2}:?\d{2})$') {
      $dto = [DateTimeOffset]::Parse($t, $script:Inv)
      return ConvertTo-NLTime $dto.UtcDateTime
    }
    $d = [datetime]::Parse($t, $script:Inv, [Globalization.DateTimeStyles]::None)
    return [datetime]::SpecifyKind($d, [DateTimeKind]::Unspecified)
  }
  catch { return $null }
}

function ConvertFrom-UnixTime([double]$Value) {
  # Unix-tijd in seconden of milliseconden naar Nederlandse tijd.
  if ($Value -gt 100000000000) { $Value = $Value / 1000 }
  $utc = (New-Object DateTime(1970, 1, 1, 0, 0, 0, [DateTimeKind]::Utc)).AddSeconds($Value)
  return ConvertTo-NLTime $utc
}

$script:MonthMap = @{
  'jan' = 1; 'januari' = 1; 'january' = 1
  'feb' = 2; 'februari' = 2; 'february' = 2
  'mrt' = 3; 'maart' = 3; 'mar' = 3; 'march' = 3
  'apr' = 4; 'april' = 4
  'mei' = 5; 'may' = 5
  'jun' = 6; 'juni' = 6; 'june' = 6
  'jul' = 7; 'juli' = 7; 'july' = 7
  'aug' = 8; 'augustus' = 8; 'august' = 8
  'sep' = 9; 'sept' = 9; 'september' = 9
  'okt' = 10; 'oktober' = 10; 'oct' = 10; 'october' = 10
  'nov' = 11; 'november' = 11
  'dec' = 12; 'december' = 12
}

function Get-TimeFromText([string]$Text) {
  # Eerste kloktijd in een tekst: "20:15", "20.15", "20u15", "om 20 uur", "8 pm". Geeft [TimeSpan] of $null.
  if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
  $t = $Text.ToLowerInvariant()
  $m = [regex]::Match($t, '(?<![\d.:/-])([01]?\d|2[0-3])\s?[:.u]\s?([0-5]\d)(?::[0-5]\d)?(?!\d|[.:/-]\d)')
  if ($m.Success) { return New-Object TimeSpan([int]$m.Groups[1].Value, [int]$m.Groups[2].Value, 0) }
  $m = [regex]::Match($t, '\b(1[0-2]|0?[1-9])(?::([0-5]\d))?\s?(am|pm)\b')
  if ($m.Success) {
    $h = [int]$m.Groups[1].Value % 12
    if ($m.Groups[3].Value -eq 'pm') { $h += 12 }
    $min = if ($m.Groups[2].Success) { [int]$m.Groups[2].Value } else { 0 }
    return New-Object TimeSpan($h, $min, 0)
  }
  $m = [regex]::Match($t, '\b(?:om|vanaf|aanvang|start|begint om)\s+([01]?\d|2[0-3])\s?(?:uur|u)\b')
  if ($m.Success) { return New-Object TimeSpan([int]$m.Groups[1].Value, 0, 0) }
  return $null
}

function ConvertFrom-DutchDate {
  # Leest een Nederlandse (of Engelse) datum met optionele tijd uit tekst, bijv.
  # "do 17 dec", "17 december 2026 20:15", "17-12-2026 om 20.00 uur", "2026-12-17", "December 17, 2026 8 pm".
  # Zonder jaartal: het jaar dat het dichtst bij -Reference (standaard vandaag) ligt.
  # Geeft [datetime] (Nederlandse tijd; 00:00 als er geen tijd staat) of $null.
  param([string]$Text, $Reference)
  if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
  if ($Text.Trim() -match '^\d{4}-\d{2}-\d{2}([T ]\d{2}:\d{2}(:\d{2}(\.\d+)?)?(Z|[+-]\d{2}:?\d{2})?)?$') { return ConvertFrom-IsoDate $Text.Trim() }
  $ref = if ($Reference) { ([datetime]$Reference).Date } else { Get-TodayNL }
  $t = ([regex]::Replace($Text, '\s+', ' ')).Trim().ToLowerInvariant()
  $day = 0; $month = 0; $year = 0; $used = ''

  $m = [regex]::Match($t, '\b(\d{4})-(\d{1,2})-(\d{1,2})')
  if ($m.Success) { $year = [int]$m.Groups[1].Value; $month = [int]$m.Groups[2].Value; $day = [int]$m.Groups[3].Value; $used = $m.Value }
  if (-not $month) {
    $m = [regex]::Match($t, '\b(\d{1,2})[-/.](\d{1,2})[-/.](\d{4}|\d{2})\b')
    if ($m.Success) {
      $day = [int]$m.Groups[1].Value; $month = [int]$m.Groups[2].Value; $year = [int]$m.Groups[3].Value
      if ($year -lt 100) { $year += 2000 }
      $used = $m.Value
    }
  }
  if (-not $month) {
    foreach ($m in [regex]::Matches($t, '\b(\d{1,2})(?:e|ste|de|st|nd|rd|th)?\s+([a-z]{3,9})\.?(?:,?\s+(\d{4}))?')) {
      $mm = $script:MonthMap[$m.Groups[2].Value]
      if ($mm) {
        $day = [int]$m.Groups[1].Value; $month = $mm
        if ($m.Groups[3].Success) { $year = [int]$m.Groups[3].Value }
        $used = $m.Value
        break
      }
    }
  }
  if (-not $month) {
    foreach ($m in [regex]::Matches($t, '\b([a-z]{3,9})\.?\s+(\d{1,2})(?:st|nd|rd|th)?\b(?:,?\s+(\d{4}))?')) {
      $mm = $script:MonthMap[$m.Groups[1].Value]
      if ($mm) {
        $month = $mm; $day = [int]$m.Groups[2].Value
        if ($m.Groups[3].Success) { $year = [int]$m.Groups[3].Value }
        $used = $m.Value
        break
      }
    }
  }
  if (-not $month -or -not $day -or $month -gt 12 -or $day -gt 31) { return $null }
  if (-not $year) {
    $year = $ref.Year
    try { $cand = New-Object DateTime($year, $month, $day) } catch { return $null }
    if ($cand -lt $ref.AddDays(-60)) { $year++ }
    elseif ($cand -gt $ref.AddDays(305)) { $year-- }
  }
  try { $d = New-Object DateTime($year, $month, $day) } catch { return $null }
  $rest = if ($used) { $t.Replace($used, ' ') } else { $t }
  $time = Get-TimeFromText $rest
  if ($time) { $d = $d.Add($time) }
  return $d
}

function Test-InRange {
  # Valt (een deel van) [Start, End] binnen [From, To)?
  param([datetime]$Start, $End, [datetime]$From, [datetime]$To)
  $s = ConvertTo-NLTime $Start
  $e = if ($End) { ConvertTo-NLTime ([datetime]$End) } else { $s }
  return ($s -lt $To -and $e -ge $From)
}

# ---------------------------------------------------------------------
# HTTP
# ---------------------------------------------------------------------
function Invoke-Fetch {
  # Haalt een URL op via curl.exe (volgt redirects, gzip/br, TLS 1.3) en geeft de tekst (UTF-8) terug.
  # Gooit een fout bij HTTP >= 400, tenzij -AllowHttpError (zie dan $script:LastStatus).
  # Resultaten worden per bron gecachet; -NoCache om dat te omzeilen.
  param(
    [Parameter(Mandatory = $true)][string]$Url,
    [string]$Method = 'GET',
    [hashtable]$Headers,
    [string]$Body,
    [string]$ContentType,
    [int]$TimeoutSec = 30,
    [switch]$NoCache,
    [switch]$AllowHttpError
  )
  $hasBody = $PSBoundParameters.ContainsKey('Body') -and $null -ne $Body
  if ($hasBody -and $Method -eq 'GET') { $Method = 'POST' }
  $key = "$Method $Url $Body"
  if (-not $NoCache -and $script:FetchCache.ContainsKey($key)) { return $script:FetchCache[$key] }
  if ($script:FetchCount -ge $script:MaxFetches) { throw "Maximaal aantal requests ($($script:MaxFetches)) bereikt, niet opgehaald: $Url" }
  $script:FetchCount++

  try { $hostName = ([Uri]$Url).Host } catch { throw "Ongeldige URL: $Url" }
  if ($script:HostLastHit.ContainsKey($hostName)) {
    $wait = $script:MinHostGapMs - ([DateTime]::UtcNow - $script:HostLastHit[$hostName]).TotalMilliseconds
    if ($wait -gt 0) { Start-Sleep -Milliseconds ([int]$wait) }
  }

  $outFile = Join-Path $script:WorkDir ([guid]::NewGuid().ToString('N') + '.bin')
  $curlArgs = New-Object System.Collections.Generic.List[string]
  # --retry-max-time: anders wacht curl bij een 503 met Retry-After soms minutenlang (gezien: 425 s).
  foreach ($a in @('-s', '-L', '--compressed', '--max-time', "$TimeoutSec", '--retry', '2', '--retry-delay', '2', '--retry-max-time', "$($TimeoutSec + 10)",
      '-A', $script:UserAgent, '-H', 'Accept-Language: nl-NL,nl;q=0.9,en;q=0.8', '-o', $outFile, '-w', '%{http_code}|%{content_type}')) { $curlArgs.Add($a) }
  $hasAccept = $false
  if ($Headers) {
    foreach ($k in $Headers.Keys) {
      if ($k -eq 'Accept') { $hasAccept = $true }
      $curlArgs.Add('-H'); $curlArgs.Add(('{0}: {1}' -f $k, $Headers[$k]))
    }
  }
  if (-not $hasAccept) { $curlArgs.Add('-H'); $curlArgs.Add('Accept: text/html,application/xhtml+xml,application/json;q=0.9,*/*;q=0.8') }
  $bodyFile = $null
  if ($hasBody) {
    $bodyFile = Join-Path $script:WorkDir ([guid]::NewGuid().ToString('N') + '.body')
    [IO.File]::WriteAllText($bodyFile, $Body, $script:Utf8NoBom)
    $curlArgs.Add('--data-binary'); $curlArgs.Add("@$bodyFile")
    if ($ContentType) { $curlArgs.Add('-H'); $curlArgs.Add("Content-Type: $ContentType") }
  }
  if ($Method -ne 'GET' -and $Method -ne 'POST') { $curlArgs.Add('-X'); $curlArgs.Add($Method) }
  $curlArgs.Add($Url)

  $sw = [Diagnostics.Stopwatch]::StartNew()
  $meta = & curl.exe $curlArgs.ToArray()
  $exit = $LASTEXITCODE
  $script:HostLastHit[$hostName] = [DateTime]::UtcNow
  if ($bodyFile) { Remove-Item -LiteralPath $bodyFile -ErrorAction SilentlyContinue }
  if ($exit -ne 0) {
    Remove-Item -LiteralPath $outFile -ErrorAction SilentlyContinue
    Write-SourceLog "FOUT curl $exit bij $Url"
    throw "Ophalen mislukt (curl-code $exit): $Url"
  }
  $parts = ("$meta").Split([char]'|', 2)
  $status = 0; [void][int]::TryParse($parts[0], [ref]$status)
  $ctype = if ($parts.Count -gt 1) { $parts[1] } else { '' }
  $script:LastStatus = $status
  $bytes = if (Test-Path -LiteralPath $outFile) { [IO.File]::ReadAllBytes($outFile) } else { New-Object byte[] 0 }
  Remove-Item -LiteralPath $outFile -ErrorAction SilentlyContinue

  # tekenset: header, anders <meta charset>, anders UTF-8
  $enc = $script:Utf8NoBom
  $cs = $null
  $cm = [regex]::Match($ctype, 'charset=([\w-]+)', 'IgnoreCase')
  if ($cm.Success) { $cs = $cm.Groups[1].Value }
  elseif ($bytes.Length -gt 0) {
    $head = [Text.Encoding]::ASCII.GetString($bytes, 0, [Math]::Min(4096, $bytes.Length))
    $hm = [regex]::Match($head, '<meta[^>]+charset\s*=\s*["'']?([\w-]+)', 'IgnoreCase')
    if ($hm.Success) { $cs = $hm.Groups[1].Value }
  }
  if ($cs -and $cs -notmatch '^utf-?8$') { try { $enc = [Text.Encoding]::GetEncoding($cs) } catch { $enc = $script:Utf8NoBom } }
  $offset = 0
  if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { $offset = 3 }
  $text = $enc.GetString($bytes, $offset, $bytes.Length - $offset)

  Write-SourceLog ('{0} {1} {2} ({3} KB, {4} ms)' -f $Method, $status, $Url, [math]::Round($bytes.Length / 1KB), $sw.ElapsedMilliseconds)
  if ($status -ge 400 -and -not $AllowHttpError) { throw "HTTP $status bij $Url" }
  if (-not $NoCache -and $status -lt 400) { $script:FetchCache[$key] = $text }
  return $text
}

function Invoke-FetchJson {
  # Als Invoke-Fetch, maar vraagt JSON en geeft het geparste object terug.
  # -Body mag een string of een object zijn (wordt dan JSON).
  param(
    [Parameter(Mandatory = $true)][string]$Url,
    [string]$Method = 'GET',
    [hashtable]$Headers,
    $Body,
    [int]$TimeoutSec = 30,
    [switch]$NoCache,
    [switch]$AllowHttpError
  )
  $h = @{ 'Accept' = 'application/json, text/plain, */*' }
  if ($Headers) { foreach ($k in $Headers.Keys) { $h[$k] = $Headers[$k] } }
  $p = @{ Url = $Url; Method = $Method; Headers = $h; TimeoutSec = $TimeoutSec; NoCache = $NoCache; AllowHttpError = $AllowHttpError }
  if ($null -ne $Body) {
    if ($Body -isnot [string]) { $Body = ConvertTo-Json $Body -Depth 12 -Compress }
    $p.Body = $Body
    $p.ContentType = 'application/json'
  }
  $text = Invoke-Fetch @p
  return ConvertFrom-JsonSafe $text
}

# ---------------------------------------------------------------------
# JSON en JSON-LD
# ---------------------------------------------------------------------
function ConvertFrom-JsonSafe([string]$Json) {
  # ConvertFrom-Json met twee vangnetten: losse stuurtekens en dubbele sleutels (dan Dictionary-objecten;
  # die zijn met .naam net zo uit te lezen).
  if ([string]::IsNullOrWhiteSpace($Json)) { return $null }
  $j = $Json.Trim()
  if ($j.Length -gt 0 -and $j[0] -eq [char]0xFEFF) { $j = $j.Substring(1) }
  try { return ($j | ConvertFrom-Json) }
  catch {
    $first = $_.Exception.Message
    try { return ([regex]::Replace($j, '[\x00-\x1F]', ' ') | ConvertFrom-Json) }
    catch {
      try {
        Add-Type -AssemblyName System.Web.Extensions
        $ser = New-Object System.Web.Script.Serialization.JavaScriptSerializer
        $ser.MaxJsonLength = [int]::MaxValue
        $ser.RecursionLimit = 1000
        return $ser.DeserializeObject($j)
      }
      catch { throw "Geen geldige JSON: $first" }
    }
  }
}

function Get-Prop($Object, [string]$Name) {
  # Veilige eigenschap-lezer voor PSCustomObject en Dictionary. Geeft $null als die er niet is.
  if ($null -eq $Object -or $Object -is [string] -or $Object -is [ValueType]) { return $null }
  if ($Object -is [System.Collections.IDictionary]) {
    if ($Object.Contains($Name)) { return $Object[$Name] }
    return $null
  }
  $p = $Object.PSObject.Properties[$Name]
  if ($p) { return $p.Value }
  return $null
}

function Get-PropPath($Object, [string]$Path) {
  # Get-PropPath $obj 'location.address.streetAddress'  (bij een array: eerste element)
  $cur = $Object
  foreach ($part in $Path.Split('.')) {
    if ($cur -is [System.Array]) { $cur = @($cur)[0] }
    $cur = Get-Prop $cur $part
    if ($null -eq $cur) { return $null }
  }
  return $cur
}

function Get-ScriptJson([string]$Html, [string]$Id) {
  # Leest <script id="<Id>" ...>JSON</script>, bijvoorbeeld '__NEXT_DATA__'.
  if (-not $Html) { return $null }
  $m = [regex]::Match($Html, '<script[^>]*\bid\s*=\s*["'']' + [regex]::Escape($Id) + '["''][^>]*>(.*?)</script>', 'Singleline,IgnoreCase')
  if (-not $m.Success) { return $null }
  return ConvertFrom-JsonSafe $m.Groups[1].Value
}

function Get-JsonAfter([string]$Text, [string]$Marker) {
  # Vindt het eerste JSON-object/-array na de tekst $Marker (bijv. 'window.__STATE__ =') en parseert het.
  if (-not $Text) { return $null }
  $i = $Text.IndexOf($Marker)
  if ($i -lt 0) { return $null }
  $j = $Text.IndexOfAny([char[]]@('{', '['), $i + $Marker.Length)
  if ($j -lt 0) { return $null }
  $raw = [GvText]::ExtractBalanced($Text, $j)
  if (-not $raw) { return $null }
  return ConvertFrom-JsonSafe $raw
}

function Find-JsonNodes {
  # Doorzoekt een geparste JSON-structuur en geeft alle objecten waarvoor { param($n) ... } waar is.
  # Voorbeeld: @(Find-JsonNodes $data { param($n) (Get-Prop $n 'startDate') -and (Get-Prop $n 'title') })
  param($Node, [scriptblock]$Where, [int]$MaxDepth = 30)
  $stack = New-Object System.Collections.Stack
  $stack.Push(@($Node, 0))
  while ($stack.Count -gt 0) {
    $pair = $stack.Pop()
    $n = $pair[0]; $d = [int]$pair[1]
    if ($null -eq $n -or $d -gt $MaxDepth) { continue }
    if ($n -is [string] -or $n -is [ValueType]) { continue }
    if ($n -is [System.Collections.IDictionary]) {
      if (& $Where $n) { $n }
      foreach ($v in @($n.Values)) { $stack.Push(@($v, ($d + 1))) }
      continue
    }
    if ($n -is [System.Management.Automation.PSCustomObject]) {
      if (& $Where $n) { $n }
      foreach ($p in $n.PSObject.Properties) { $stack.Push(@($p.Value, ($d + 1))) }
      continue
    }
    if ($n -is [System.Collections.IEnumerable]) {
      foreach ($v in $n) { $stack.Push(@($v, ($d + 1))) }
    }
  }
}

function Add-JsonLdNodes($List, $Node) {
  if ($null -eq $Node -or $Node -is [string] -or $Node -is [ValueType]) { return }
  if ($Node -is [System.Collections.IEnumerable] -and $Node -isnot [System.Collections.IDictionary]) {
    foreach ($n in $Node) { Add-JsonLdNodes $List $n }
    return
  }
  $List.Add($Node)
  foreach ($k in @('@graph', 'event', 'events', 'subEvent')) {
    $v = Get-Prop $Node $k
    if ($null -ne $v) { Add-JsonLdNodes $List $v }
  }
  $items = Get-Prop $Node 'itemListElement'
  if ($null -ne $items) {
    foreach ($it in @($items)) {
      $inner = Get-Prop $it 'item'
      if ($null -ne $inner) { Add-JsonLdNodes $List $inner }
      elseif ([string](Get-Prop $it '@type') -ne 'ListItem') { Add-JsonLdNodes $List $it }
    }
  }
}

function Get-JsonLd([string]$Html) {
  # Alle JSON-LD-objecten uit een pagina, plat gemaakt (@graph, ItemList, event-lijsten).
  $list = [System.Collections.Generic.List[object]]::new()
  if (-not $Html) { return }
  $ms = [regex]::Matches($Html, '<script[^>]*type\s*=\s*["'']?application/ld\+json["'']?[^>]*>(.*?)</script>', 'Singleline,IgnoreCase')
  foreach ($m in $ms) {
    $raw = $m.Groups[1].Value.Trim()
    $raw = [regex]::Replace($raw, '^\s*(/\*\s*)?<!\[CDATA\[(\s*\*/)?', '')
    $raw = [regex]::Replace($raw, '(/\*\s*)?\]\]>(\s*\*/)?\s*$', '')
    if (-not $raw) { continue }
    try { $obj = ConvertFrom-JsonSafe $raw }
    catch { Write-SourceLog "JSON-LD niet leesbaar: $($_.Exception.Message)"; continue }
    Add-JsonLdNodes $list $obj
  }
  return $list.ToArray()
}

$script:EventTypePattern = '(^|\W)(Event|MusicEvent|TheaterEvent|ComedyEvent|ScreeningEvent|SportsEvent|Festival|DanceEvent|EducationEvent|ExhibitionEvent|SocialEvent|LiteraryEvent|ChildrensEvent|BusinessEvent|VisualArtsEvent|FoodEvent|SaleEvent|CourseInstance|EventSeries|PublicationEvent|DeliveryEvent)($|\W)'

function Get-JsonLdEvents([string]$Html) {
  # Alleen de JSON-LD-objecten van een Event-type (Event, TheaterEvent, MusicEvent, ...).
  foreach ($n in @(Get-JsonLd $Html)) {
    $types = (@(Get-Prop $n '@type') | ForEach-Object { [string]$_ }) -join ' '
    if ($types -match $script:EventTypePattern) { $n }
  }
}

function Get-SchemaAvailability($Node) {
  # Beschikbaarheid uit een schema.org Event (eventStatus + offers) of Offer.
  # Geeft available / limited / soldout / cancelled, of $null als het er niet in staat.
  if ($null -eq $Node) { return $null }
  $status = [string](Get-Prop $Node 'eventStatus')
  if ($status -match 'EventCancelled|EventPostponed|EventMovedOnline') { return 'cancelled' }
  $offers = Get-Prop $Node 'offers'
  if ($null -eq $offers -and $null -ne (Get-Prop $Node 'availability')) { $offers = $Node }
  $vals = New-Object System.Collections.Generic.List[string]
  foreach ($o in @($offers)) {
    if ($null -eq $o) { continue }
    $a = [string](Get-Prop $o 'availability')
    if ($a) { $vals.Add(($a -replace '^.*[/:]', '')) }
    $inner = Get-Prop $o 'offers'
    foreach ($io in @($inner)) {
      $ia = [string](Get-Prop $io 'availability')
      if ($ia) { $vals.Add(($ia -replace '^.*[/:]', '')) }
    }
  }
  if ($vals.Count -eq 0) { return $null }
  if (@($vals | Where-Object { $_ -match '^(InStock|OnlineOnly|InStoreOnly|PreSale|PreOrder|BackOrder|MadeToOrder)$' }).Count) { return 'available' }
  if (@($vals | Where-Object { $_ -eq 'LimitedAvailability' }).Count) { return 'limited' }
  if (@($vals | Where-Object { $_ -match '^(SoldOut|OutOfStock|Reserved)$' }).Count) { return 'soldout' }
  if (@($vals | Where-Object { $_ -eq 'Discontinued' }).Count) { return 'cancelled' }
  return $null
}

function Format-Price {
  # Format-Price 12.5 -> "EUR 12,50" (met euroteken); Format-Price 15 27.5 -> "EUR 15 - EUR 27,50".
  param([double]$Low, $High)
  $euro = [string][char]0x20AC
  $f = {
    param([double]$v)
    if ([math]::Round($v, 2) -eq [math]::Round($v)) { return $euro + ' ' + ([int][math]::Round($v)) }
    return $euro + ' ' + $v.ToString('0.00', $script:Inv).Replace('.', ',')
  }
  if ($null -ne $High -and [double]$High -gt $Low) { return (& $f $Low) + ' ' + [char]0x2013 + ' ' + (& $f ([double]$High)) }
  return (& $f $Low)
}

function ConvertTo-Number($Value) {
  # "12,50", "EUR 12.50", 12.5 -> 12.5 ; anders $null
  if ($null -eq $Value) { return $null }
  $s = ([string]$Value) -replace '[^\d,.]', ''
  if (-not $s) { return $null }
  if ($s -match ',\d{1,2}$') { $s = $s.Replace('.', '').Replace(',', '.') } else { $s = $s.Replace(',', '') }
  $d = 0.0
  if ([double]::TryParse($s, [Globalization.NumberStyles]::Float, $script:Inv, [ref]$d)) { return $d }
  return $null
}

function Get-SchemaPrice($Node) {
  # Prijs(range) uit schema.org offers, als tekst. "Gratis" alleen bij isAccessibleForFree;
  # een prijs van 0 zonder die vlag wordt genegeerd (veel sites vullen dan gewoon niets in).
  if ($null -eq $Node) { return $null }
  $free = Get-Prop $Node 'isAccessibleForFree'
  if ($free -eq $true -or "$free" -match '^(true|True)$') { return 'Gratis' }
  $prices = New-Object System.Collections.Generic.List[double]
  foreach ($o in @(Get-Prop $Node 'offers')) {
    if ($null -eq $o) { continue }
    foreach ($k in @('price', 'lowPrice', 'highPrice')) {
      $n = ConvertTo-Number (Get-Prop $o $k)
      if ($null -ne $n -and $n -gt 0) { $prices.Add($n) }
    }
  }
  if ($prices.Count -eq 0) { return $null }
  $min = ($prices | Measure-Object -Minimum).Minimum
  $max = ($prices | Measure-Object -Maximum).Maximum
  return Format-Price $min $max
}

function Get-SchemaImage($Node) {
  $img = @(Get-Prop $Node 'image')[0]
  if ($null -eq $img) { return $null }
  if ($img -is [string]) { return $img }
  return [string](Get-Prop $img 'url')
}

function ConvertFrom-SchemaEvent {
  # Zet een JSON-LD Event om in een New-Event-object. Velden kun je daarna nog aanpassen.
  # Geeft $null als naam of startdatum ontbreekt.
  param(
    [Parameter(Mandatory = $true)]$Node,
    [string]$Category = 'overig',
    [string]$DefaultVenue,
    [string]$DefaultAddress,
    [string]$BaseUrl,
    [string]$Availability
  )
  $title = Get-CleanText ([string](Get-Prop $Node 'name'))
  $startText = [string](Get-Prop $Node 'startDate')
  $start = ConvertFrom-IsoDate $startText
  if (-not $title -or -not $start) { return $null }
  $endText = [string](Get-Prop $Node 'endDate')
  $end = if ($endText) { ConvertFrom-IsoDate $endText } else { $null }
  $loc = @(Get-Prop $Node 'location')[0]
  $venue = if ($loc -is [string]) { Get-CleanText $loc } else { Get-CleanText ([string](Get-Prop $loc 'name')) }
  if (-not $venue) { $venue = $DefaultVenue }
  $addrNode = Get-Prop $loc 'address'
  $address = if ($addrNode -is [string]) { Get-CleanText $addrNode } else { Get-CleanText ([string](Get-Prop $addrNode 'streetAddress')) }
  if (-not $address) { $address = $DefaultAddress }
  $base = if ($BaseUrl) { $BaseUrl } elseif ($Source -and $Source.Url) { $Source.Url } else { $null }
  $url = Resolve-Url $base ([string](Get-Prop $Node 'url'))
  $offer = @(Get-Prop $Node 'offers')[0]
  $ticketUrl = Resolve-Url $base ([string](Get-Prop $offer 'url'))
  $avail = if ($Availability) { $Availability } else { Get-SchemaAvailability $Node }
  if (-not $avail) { $avail = 'unknown' }
  $allDay = $startText -match '^\d{4}-\d{2}-\d{2}$'
  New-Event -Title $title -Start $start -End $end -AllDay:$allDay -Venue $venue -Address $address -Category $Category `
    -Price (Get-SchemaPrice $Node) -Availability $avail -Url $url -TicketUrl $ticketUrl `
    -Image (Get-SchemaImage $Node) -Description ([string](Get-Prop $Node 'description'))
}

# ---------------------------------------------------------------------
# HTML en tekst
# ---------------------------------------------------------------------
function Get-CleanText([string]$Text) {
  # Tags weg, entiteiten (&amp; &#233;) omgezet, witruimte samengevoegd.
  if ([string]::IsNullOrEmpty($Text)) { return '' }
  $t = $Text
  if ($t.Contains('<')) { $t = [regex]::Replace($t, '<[^>]+>', ' ') }
  $t = [System.Net.WebUtility]::HtmlDecode($t)
  $t = [regex]::Replace($t, '\p{Cf}', '')
  $t = [regex]::Replace($t, '\s+', ' ')
  return $t.Trim()
}

function ConvertTo-PlainText([string]$Html) {
  # Leesbare tekst van een (deel van een) pagina, met regeleinden tussen blokken.
  if (-not $Html) { return '' }
  $t = [regex]::Replace($Html, '<(script|style|noscript|template|svg)\b[^>]*>.*?</\1>', ' ', 'Singleline,IgnoreCase')
  $t = [regex]::Replace($t, '<br\s*/?>|</(p|div|li|h[1-6]|tr|section|article|header|footer|dt|dd)>', "`n", 'IgnoreCase')
  $t = [regex]::Replace($t, '<[^>]+>', ' ')
  $t = [System.Net.WebUtility]::HtmlDecode($t)
  $t = [regex]::Replace($t, '\p{Cf}', '')
  $t = [regex]::Replace($t, '[ \t\xA0]+', ' ')
  $t = [regex]::Replace($t, '\s*\n\s*', "`n")
  return $t.Trim()
}

function Get-Attr([string]$TagHtml, [string]$Name) {
  # Waarde van attribuut $Name in een stuk HTML (eerste voorkomen), entiteiten omgezet.
  if (-not $TagHtml) { return $null }
  $m = [regex]::Match($TagHtml, '(?<![\w-])' + [regex]::Escape($Name) + '\s*=\s*(?:"([^"]*)"|''([^'']*)''|([^\s>]+))', 'IgnoreCase')
  if (-not $m.Success) { return $null }
  $v = if ($m.Groups[1].Success) { $m.Groups[1].Value } elseif ($m.Groups[2].Success) { $m.Groups[2].Value } else { $m.Groups[3].Value }
  return [System.Net.WebUtility]::HtmlDecode($v)
}

function Resolve-Url([string]$Base, [string]$Href) {
  # Relatieve link naar absolute URL. Geeft $null voor lege/mailto/tel/javascript-links.
  if ([string]::IsNullOrWhiteSpace($Href)) { return $null }
  $h = [System.Net.WebUtility]::HtmlDecode($Href.Trim())
  if ($h -match '^(mailto|tel|javascript|data):') { return $null }
  if ($h.StartsWith('//')) { return 'https:' + $h }
  if ($h -match '^https?://') { return $h }
  if (-not $Base) { return $h }
  try { return (New-Object Uri((New-Object Uri($Base)), $h)).AbsoluteUri } catch { return $h }
}

function Get-Links {
  # Alle <a href>-links waarvan de href op -HrefPattern (regex) past: objecten met Url, Text en Html.
  param([string]$Html, [string]$BaseUrl, [string]$HrefPattern = '.')
  if (-not $Html) { return }
  foreach ($m in [regex]::Matches($Html, '<a\b([^>]*)>(.*?)</a>', 'Singleline,IgnoreCase')) {
    $href = Get-Attr ('<a ' + $m.Groups[1].Value + '>') 'href'
    if ($href -and $href -match $HrefPattern) {
      [pscustomobject]@{ Url = (Resolve-Url $BaseUrl $href); Text = (Get-CleanText $m.Groups[2].Value); Html = $m.Value }
    }
  }
}

function Get-AvailabilityFromText([string]$Text) {
  # Leidt beschikbaarheid af uit tekst van EEN evenement (label, knop, detailpagina-fragment).
  # Volgorde: cancelled > soldout > limited > walkin > available; $null als er niets in staat.
  if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
  $t = $Text.ToLowerInvariant()
  if ($t -match 'geannuleerd|afgelast|gaat niet door|komt te vervallen|cancelled|canceled|verplaatst naar|uitgesteld|postponed') { return 'cancelled' }
  if ($t -match 'uitverkocht|sold[ -]?out|volgeboekt|fully booked|geen (kaarten|tickets|plaatsen) meer|wachtlijst|waiting ?list|niet (meer )?beschikbaar|not available|niet meer te koop|vol\s*!') { return 'soldout' }
  if ($t -match 'laatste (kaarten|tickets|plaatsen|stoelen)|bijna uitverkocht|bijna vol|nog (maar )?(enkele|een paar|weinig) (kaarten|tickets|plaatsen)|beperkt beschikbaar|last (few )?tickets|almost sold ?out|few tickets left|limited availability|selling fast') { return 'limited' }
  if ($t -match 'gratis toegang|vrije toegang|vrij toegankelijk|toegang (is )?gratis|entree (is )?gratis|free (entrance|entry|admission)|geen (kaartje|kaarten|tickets|reservering|aanmelding) nodig|zonder (reservering|aanmelding)|vrije inloop|binnenlopen') { return 'walkin' }
  if ($t -match 'koop (je )?(kaarten|tickets)|(kaarten|tickets) (bestellen|kopen|reserveren)|bestel (je )?(kaarten|tickets)|buy tickets|get tickets|book now|boek nu|reserveer|aanmelden|inschrijven|(kaarten|tickets|plaatsen) (nog )?beschikbaar|in de verkoop|tickets vanaf|kaarten vanaf') { return 'available' }
  return $null
}

function Get-ShortHash([string]$Text) {
  $sha = [System.Security.Cryptography.SHA1]::Create()
  try { $b = $sha.ComputeHash($script:Utf8NoBom.GetBytes($Text)) } finally { $sha.Dispose() }
  return (-join ($b[0..5] | ForEach-Object { $_.ToString('x2') }))
}

function Get-ShortText([string]$Text, [int]$Max = 280) {
  $t = Get-CleanText $Text
  if ($t.Length -le $Max) { return $t }
  $cut = $t.Substring(0, $Max)
  $sp = $cut.LastIndexOf(' ')
  if ($sp -gt ($Max * 0.6)) { $cut = $cut.Substring(0, $sp) }
  return $cut.TrimEnd(' ', ',', ';', ':', '-') + [char]0x2026
}

# ---------------------------------------------------------------------
# Uitvoerobjecten
# ---------------------------------------------------------------------
function New-Session {
  # Een voorstelling/vertoning binnen een evenement (vooral films: een film met meerdere tijden).
  param(
    [Parameter(Mandatory = $true)][datetime]$Start,
    [string]$TicketUrl,
    [string]$Availability = 'available',
    [string]$Label
  )
  if ($script:Availabilities -notcontains $Availability) { throw "Onbekende beschikbaarheid '$Availability'" }
  $d = [ordered]@{ start = (ConvertTo-IsoNL $Start); availability = $Availability }
  if ($TicketUrl) { $d.ticketUrl = $TicketUrl }
  if ($Label) { $d.label = (Get-CleanText $Label) }
  return [pscustomobject]$d
}

function New-Event {
  # Maakt een genormaliseerd evenement. Verplicht: -Title en -Start (Nederlandse tijd).
  #  -AllDay         doorlopend/hele dag (markt, expositie): Start = eerste dag, End = laatste dag
  #  -Hours          openingstijden als tekst bij doorlopende dingen, bijv. "11.00-17.00"
  #  -Category       zie $script:Categories       -Subcategory  vrije tekst ("Musical", "Eredivisie")
  #  -Availability   zie $script:Availabilities   -AvailabilityNote  korte toelichting ("Laatste 12 kaarten")
  #  -Price          tekst ("EUR 25", "Gratis");   -Free  zet ook free=true
  #  -Url            infopagina;  -TicketUrl  directe boekingslink (als die er is)
  #  -Sessions       lijst New-Session-objecten (films)
  param(
    [Parameter(Mandatory = $true)][string]$Title,
    [Parameter(Mandatory = $true)][datetime]$Start,
    $End,
    [switch]$AllDay,
    [string]$Venue,
    [string]$Address,
    [string]$Category = 'overig',
    [string]$Subcategory,
    [string]$Price,
    [switch]$Free,
    [string]$Availability = 'unknown',
    [string]$AvailabilityNote,
    [string]$Url,
    [string]$TicketUrl,
    [string]$Image,
    [string]$Description,
    [string]$Hours,
    [object[]]$Sessions,
    [string]$SourceId
  )
  if ($script:Categories -notcontains $Category) { throw "Onbekende categorie '$Category' bij '$Title'" }
  if ($script:Availabilities -notcontains $Availability) { throw "Onbekende beschikbaarheid '$Availability' bij '$Title'" }
  $t = Get-CleanText $Title
  if (-not $t) { throw 'Lege titel' }
  $s = ConvertTo-NLTime $Start
  $e = $null
  if ($null -ne $End -and "$End" -ne '') { $e = ConvertTo-NLTime ([datetime]$End) }
  $src = if ($SourceId) { $SourceId } elseif ($Source -and $Source.Id) { $Source.Id } else { 'onbekend' }
  $v = Get-CleanText $Venue
  $isFree = [bool]$Free -or ($Price -match '^\s*(gratis|free|vrij)\b')

  $d = [ordered]@{}
  $d.id = Get-ShortHash ("$src|$t|$(ConvertTo-IsoNL $s)|$v")
  $d.source = $src
  $d.title = $t
  $d.category = $Category
  if ($Subcategory) { $d.subcategory = (Get-CleanText $Subcategory) }
  if ($AllDay) {
    $d.allDay = $true
    $d.start = $s.ToString('yyyy-MM-dd', $script:Inv)
    if ($e) { $d.end = $e.ToString('yyyy-MM-dd', $script:Inv) }
  }
  else {
    $d.start = ConvertTo-IsoNL $s
    if ($e) { $d.end = ConvertTo-IsoNL $e }
  }
  if ($v) { $d.venue = $v }
  if ($Address) { $d.address = (Get-CleanText $Address) }
  if ($Price) { $d.price = (Get-CleanText $Price) }
  if ($isFree) { $d.free = $true }
  $d.availability = $Availability
  if ($AvailabilityNote) { $d.availabilityNote = (Get-CleanText $AvailabilityNote) }
  if ($Url) { $d.url = $Url }
  if ($TicketUrl) { $d.ticketUrl = $TicketUrl }
  if ($Image) { $d.image = $Image }
  if ($Description) { $desc = Get-ShortText $Description 280; if ($desc) { $d.description = $desc } }
  if ($Hours) { $d.hours = (Get-CleanText $Hours) }
  if ($Sessions -and $Sessions.Count) { $d.sessions = @($Sessions) }
  return [pscustomobject]$d
}

# ---------------------------------------------------------------------
# Eigen lijsten (map toevoegen/): CSV lezen en schrijven, Nederlandse invoer omzetten
# ---------------------------------------------------------------------
$script:GvLibDir = $PSScriptRoot

function Get-ToevoegenDir {
  # Map met de eigen lijsten (evenementen.csv, plekken.csv, websites.csv).
  # Voor tests te vervangen met de omgevingsvariabele GV_TOEVOEGEN_DIR.
  if ($env:GV_TOEVOEGEN_DIR) { return $env:GV_TOEVOEGEN_DIR }
  return Join-Path (Split-Path -Parent $script:GvLibDir) 'toevoegen'
}

$script:GvColumns = @{
  evenementen = @('titel', 'datum', 'begintijd', 'eindtijd', 'tot_datum', 'herhaling', 'locatie', 'adres', 'categorie', 'subcategorie', 'prijs', 'beschikbaarheid', 'link', 'ticketlink', 'afbeelding', 'omschrijving', 'aan')
  plekken     = @('naam', 'locatie', 'adres', 'categorie', 'subcategorie', 'prijs', 'beschikbaarheid', 'link', 'ticketlink', 'omschrijving', 'maandag', 'dinsdag', 'woensdag', 'donderdag', 'vrijdag', 'zaterdag', 'zondag', 'vanaf', 'tot', 'gesloten_op', 'aan')
  websites    = @('naam', 'url', 'soort', 'locatie', 'adres', 'categorie', 'beschikbaarheid', 'aan')
}

function Read-GvTextFile([string]$Path) {
  # Leest een tekstbestand zoals Excel, Kladblok of GitHub het opslaat: UTF-8 (met of zonder BOM),
  # UTF-16 of anders Windows-1252 (Excel "CSV (gescheiden door lijstscheidingsteken)").
  $bytes = [IO.File]::ReadAllBytes($Path)
  if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { return $script:Utf8NoBom.GetString($bytes, 3, $bytes.Length - 3) }
  if ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) { return [Text.Encoding]::Unicode.GetString($bytes, 2, $bytes.Length - 2) }
  try { return (New-Object System.Text.UTF8Encoding($false, $true)).GetString($bytes) }
  catch { return [Text.Encoding]::GetEncoding(1252).GetString($bytes) }
}

function ConvertTo-GvKey([string]$Text) {
  # Maakt een kolomnaam of keuze vergelijkbaar: kleine letters, zonder accenten, de rest wordt _.
  # "Tot datum" -> tot_datum, "Markt & events" -> markt_events
  $t = ([string]$Text).Trim().ToLowerInvariant().Normalize([Text.NormalizationForm]::FormD)
  $t = [regex]::Replace($t, '\p{Mn}', '')
  $t = [regex]::Replace($t, '[^a-z0-9]+', '_')
  return $t.Trim('_')
}

function Get-GvSlug([string]$Text) {
  $s = (ConvertTo-GvKey $Text).Replace('_', '-')
  if ($s.Length -gt 40) { $s = $s.Substring(0, 40).TrimEnd('-') }
  if (-not $s) { $s = 'x' }
  return $s
}

function ConvertFrom-GvCsvText([string]$Text, [char]$Delim) {
  # Eenvoudige CSV-lezer: velden tussen "..." mogen het scheidingsteken, "" en regeleinden bevatten.
  # Geeft een array van string-arrays (een per regel).
  $rows = [System.Collections.Generic.List[object]]::new()
  $row = [System.Collections.Generic.List[string]]::new()
  $field = New-Object System.Text.StringBuilder
  $inQ = $false
  $n = $Text.Length
  $i = 0
  while ($i -lt $n) {
    $c = $Text[$i]
    if ($inQ) {
      if ($c -eq [char]'"') {
        if ($i + 1 -lt $n -and $Text[$i + 1] -eq [char]'"') { [void]$field.Append('"'); $i += 2; continue }
        $inQ = $false; $i++; continue
      }
      [void]$field.Append($c); $i++; continue
    }
    if ($c -eq [char]'"') { $inQ = $true; $i++; continue }
    if ($c -eq $Delim) { $row.Add($field.ToString()); [void]$field.Clear(); $i++; continue }
    if ($c -eq [char]"`r") { $i++; continue }
    if ($c -eq [char]"`n") {
      $row.Add($field.ToString()); [void]$field.Clear()
      $rows.Add($row.ToArray()); $row = [System.Collections.Generic.List[string]]::new()
      $i++; continue
    }
    [void]$field.Append($c); $i++
  }
  if ($field.Length -gt 0 -or $row.Count -gt 0) { $row.Add($field.ToString()); $rows.Add($row.ToArray()) }
  return $rows.ToArray()
}

function Import-GvCsv([string]$Path) {
  # Leest een lijst uit toevoegen/. Scheidingsteken ; of , (wat Excel of de GitHub-editor ook kiest),
  # kolomnamen genormaliseerd ("Tot datum" -> tot_datum). Lege regels en regels die met # beginnen
  # worden overgeslagen.
  # Geeft hashtables (sleutel = kolomnaam, waarde getrimd); _regel = regelnummer in het bestand.
  if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return }
  $text = Read-GvTextFile $Path
  if ($text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) { $text = $text.Substring(1) }
  $text = [regex]::Replace($text, '^\s*sep=.\r?\n', '')
  $firstLine = ($text -split "\r?\n", 2)[0]
  $counts = @{ ';' = ($firstLine.Split(';').Count - 1); ',' = ($firstLine.Split(',').Count - 1); "`t" = ($firstLine.Split("`t").Count - 1) }
  $delim = ';'
  if ($counts[','] -gt $counts[$delim]) { $delim = ',' }
  if ($counts["`t"] -gt $counts[$delim]) { $delim = "`t" }
  $rows = @(ConvertFrom-GvCsvText $text ([char]$delim))
  if ($rows.Count -lt 1) { return }
  $header = @($rows[0] | ForEach-Object { ConvertTo-GvKey $_ })
  for ($r = 1; $r -lt $rows.Count; $r++) {
    $cells = @($rows[$r])
    if ($cells.Count -and ([string]$cells[0]).TrimStart().StartsWith('#')) { continue }
    $h = @{ _regel = ($r + 1) }
    $any = $false
    for ($c = 0; $c -lt $header.Count; $c++) {
      if (-not $header[$c]) { continue }
      $v = if ($c -lt $cells.Count) { ([string]$cells[$c]).Trim() } else { '' }
      if ($v) { $any = $true }
      $h[$header[$c]] = $v
    }
    if ($any) { $h }
  }
}

function Export-GvCsv {
  # Schrijft een lijst terug: ; als scheidingsteken, UTF-8 met BOM, Windows-regeleinden (opent goed in Excel).
  param([string]$Path, [string[]]$Columns, [object[]]$Rows)
  $sb = New-Object System.Text.StringBuilder
  $q = {
    param($v)
    $s = [string]$v
    if ($s -match '[;,"\r\n]') { return '"' + $s.Replace('"', '""') + '"' }
    return $s
  }
  [void]$sb.Append((($Columns | ForEach-Object { & $q $_ }) -join ';')).Append("`r`n")
  foreach ($row in $Rows) {
    $cells = foreach ($col in $Columns) { & $q $(if ($row.ContainsKey($col)) { $row[$col] } else { '' }) }
    [void]$sb.Append((@($cells) -join ';')).Append("`r`n")
  }
  [IO.File]::WriteAllText($Path, $sb.ToString(), (New-Object System.Text.UTF8Encoding($true)))
}

function Add-GvCsvRow {
  # Voegt een regel toe aan een lijst zonder de rest van het bestand aan te raken: zelfde
  # scheidingsteken, tekenset en kolomvolgorde als wat er al staat (ook als Excel het heeft opgeslagen).
  param([string]$Path, [string]$Kind, [hashtable]$Row)
  if (-not (Test-Path -LiteralPath $Path)) { Export-GvCsv -Path $Path -Columns $script:GvColumns[$Kind] -Rows @() }
  $bytes = [IO.File]::ReadAllBytes($Path)
  $enc = $script:Utf8NoBom
  if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { $text = $script:Utf8NoBom.GetString($bytes, 3, $bytes.Length - 3) }
  else {
    try { $text = (New-Object System.Text.UTF8Encoding($false, $true)).GetString($bytes) }
    catch { $enc = [Text.Encoding]::GetEncoding(1252); $text = $enc.GetString($bytes) }
  }
  $lines = @($text -split "\r?\n" | Where-Object { $_ -notmatch '^\s*sep=' })
  $first = if ($lines.Count) { $lines[0] } else { '' }
  $delim = ';'
  if (($first.Split(',').Count) -gt ($first.Split(';').Count)) { $delim = ',' }
  $header = @($first.Split([char]$delim) | ForEach-Object { ConvertTo-GvKey ($_.Trim('"')) })
  if (-not ($header | Where-Object { $_ })) { $header = $script:GvColumns[$Kind]; $text = ($header -join ';') + "`r`n"; $delim = ';'; [IO.File]::WriteAllText($Path, $text, (New-Object System.Text.UTF8Encoding($true))); $enc = $script:Utf8NoBom }
  $cells = foreach ($h in $header) {
    $v = if ($h -and $Row.ContainsKey($h)) { [string]$Row[$h] } else { '' }
    if ($v.Contains($delim) -or $v.Contains('"') -or $v.Contains("`n") -or $v.Contains("`r") -or $v -ne $v.Trim()) { '"' + $v.Replace('"', '""') + '"' } else { $v }
  }
  $line = (@($cells) -join $delim) + "`r`n"
  if ($text.Length -gt 0 -and -not $text.EndsWith("`n")) { $line = "`r`n" + $line }
  $add = $enc.GetBytes($line)
  $fs = [IO.File]::Open($Path, [IO.FileMode]::Append, [IO.FileAccess]::Write)
  try { $fs.Write($add, 0, $add.Length) } finally { $fs.Dispose() }
}

function Test-GvEnabled([string]$Text) {
  # Kolom "aan": leeg of ja = meedoen; nee/uit/0 = (tijdelijk) overslaan.
  $k = ConvertTo-GvKey $Text
  return -not ($k -match '^(nee|n|no|uit|off|0|false|onwaar)$')
}

function ConvertTo-GvCategory([string]$Text, [string]$Default = 'overig') {
  # Categorie zoals in de app of in de lijst ("Markt & events", "Zelf actief", "concert") -> interne code.
  $k = ConvertTo-GvKey $Text
  if (-not $k) { return $Default }
  if ($script:Categories -contains $k) { return $k }
  if ($k -match '^(markt|festival|evenement|event|kermis|braderie_?op)') { return 'evenement' }
  if ($k -match 'stand_?up|comedy|cabaret') { return 'comedy' }
  if ($k -match '^(zelf|actief|sporten|bewegen|zwemmen|schaatsen|klimmen|wandel|fiets)') { return 'actief' }
  if ($k -match '^(muziek|concert|live|optreden|band|koor|jazz|pop)') { return 'muziek' }
  if ($k -match '^(theater|toneel|dans|musical|opera|voorstelling)') { return 'theater' }
  if ($k -match '^(film|bioscoop|filmhuis)') { return 'film' }
  if ($k -match '^(sport|wedstrijd)') { return 'sport' }
  if ($k -match '^(lezing|debat|talk|rondleiding|spreker|voordracht)') { return 'lezing' }
  if ($k -match '^(uitgaan|club|feest|party|dj|dansfeest)') { return 'uitgaan' }
  if ($k -match '^(expo|tentoonstelling|museum|kunst|galerie)') { return 'expo' }
  if ($k -match '^(workshop|cursus|les|proefles)') { return 'workshop' }
  if ($k -match '^(familie|kind|kids|jeugd|gezin)') { return 'familie' }
  if ($k -match '^(sale|winkel|koop|shop|braderie)') { return 'sale' }
  if ($k -match '^overig|^anders') { return 'overig' }
  return $Default
}

function ConvertTo-GvAvailability([string]$Text) {
  # Beschikbaarheid in gewone woorden -> code. Geeft '' als het automatisch gecontroleerd moet worden
  # (leeg, "controleer", "automatisch").
  $k = ConvertTo-GvKey $Text
  if (-not $k) { return '' }
  if ($script:Availabilities -contains $k) { return $k }
  if ($k -match 'controle|automatisch|check') { return '' }
  if ($k -match 'laatste|bijna') { return 'limited' }
  if ($k -match 'uitverkocht|sold|^vol$|volgeboekt') { return 'soldout' }
  if ($k -match 'geannuleerd|afgelast|vervalt|cancel|gaat_niet_door') { return 'cancelled' }
  if ($k -match 'onbekend|weet_ik_niet|weet_niet') { return 'unknown' }
  if ($k -match 'vrij|gratis|binnenlopen|geen_kaart|inloop|walk|open') { return 'walkin' }
  if ($k -match 'kaart|ticket|beschikbaar|te_koop|reserver|aanmeld|inschrijv') { return 'available' }
  return ''
}

function ConvertTo-GvRepeatDays([string]$Text) {
  # Herhaling -> aantal dagen tussen de keren (0 = eenmalig).
  $k = ConvertTo-GvKey $Text
  if (-not $k -or $k -match '^(eenmalig|nee|geen|1_keer|een_keer)$') { return 0 }
  if ($k -match 'twee_weken|tweewekelijks|om_de_week|2_weken|14') { return 14 }
  if ($k -match 'week|wekelijks|7') { return 7 }
  if ($k -match 'dag|dagelijks') { return 1 }
  return -1
}

function ConvertTo-GvHours([string]$Text) {
  # Openingstijden van een dag: $null = dicht, '' = open (tijden onbekend of hele dag),
  # anders genormaliseerd: "10-17" -> "10:00-17:00", "9u30 tot 17 uur" -> "09:30-17:00".
  $t = ([string]$Text).Trim()
  $k = ConvertTo-GvKey $t
  if (-not $t -or $t -eq '-' -or $k -match '^(dicht|gesloten|nee|closed|x|geen)$') { return $null }
  if ($k -match '^(open|ja|hele_dag|altijd|24_uur|dag_en_nacht)$') { return '' }
  $parts = foreach ($m in [regex]::Matches($t, '(?i)(?<!\d)(2[0-4]|[01]?\d)(?:\s*[:.u]\s*([0-5]\d))?\s*(?:uur|u|h)?\s*(?:-|tot|t/m|' + [char]0x2013 + ')\s*(2[0-4]|[01]?\d)(?:\s*[:.u]\s*([0-5]\d))?(?!\d)')) {
    $m1 = if ($m.Groups[2].Success) { $m.Groups[2].Value } else { '00' }
    $m2 = if ($m.Groups[4].Success) { $m.Groups[4].Value } else { '00' }
    '{0:00}:{1}-{2:00}:{3}' -f [int]$m.Groups[1].Value, $m1, [int]$m.Groups[3].Value, $m2
  }
  if (@($parts).Count) { return (@($parts) -join ', ') }
  return $t
}

function Get-GvMonthDay([string]$Text) {
  # Datum zoals iemand die intypt of Excel die opslaat: 2026-12-24, 24-12-2026, 24/12/26, 24-12,
  # 24 december (2026), za 24 dec. Geeft @{ Year (0 = geen jaar); Month; Day } of $null.
  $t = ([regex]::Replace(([string]$Text), '\s+', ' ')).Trim().ToLowerInvariant()
  if (-not $t) { return $null }
  $t = $t -replace '\s+\d{1,2}:\d{2}(:\d{2})?$', ''
  $y = 0; $mo = 0; $d = 0
  $m = [regex]::Match($t, '^(\d{4})-(\d{1,2})-(\d{1,2})$')
  if ($m.Success) { $y = [int]$m.Groups[1].Value; $mo = [int]$m.Groups[2].Value; $d = [int]$m.Groups[3].Value }
  if (-not $mo) {
    $m = [regex]::Match($t, '^(\d{1,2})[-/.](\d{1,2})(?:[-/.](\d{4}|\d{2}))?$')
    if ($m.Success) {
      $d = [int]$m.Groups[1].Value; $mo = [int]$m.Groups[2].Value
      if ($m.Groups[3].Success) { $y = [int]$m.Groups[3].Value; if ($y -lt 100) { $y += 2000 } }
    }
  }
  if (-not $mo) {
    $m = [regex]::Match($t, '(?:^|\s)(\d{1,2})(?:e|ste|de)?\s+([a-z]{3,9})\.?(?:\s+(\d{4}))?$')
    if ($m.Success -and $script:MonthMap.ContainsKey($m.Groups[2].Value)) {
      $d = [int]$m.Groups[1].Value; $mo = [int]$script:MonthMap[$m.Groups[2].Value]
      if ($m.Groups[3].Success) { $y = [int]$m.Groups[3].Value }
    }
  }
  if ($mo -lt 1 -or $mo -gt 12 -or $d -lt 1 -or $d -gt 31) { return $null }
  try { [void](New-Object DateTime($(if ($y) { $y } else { 2028 }), $mo, $d)) } catch { return $null }
  return @{ Year = $y; Month = $mo; Day = $d }
}

function Get-GvDate([string]$Text, $Reference) {
  # Als Get-GvMonthDay, maar als [datetime]. Zonder jaartal: de eerstvolgende keer
  # (tot 30 dagen terug telt nog als dit jaar).
  $md = Get-GvMonthDay $Text
  if (-not $md) { return $null }
  if ($md.Year) { return New-Object DateTime($md.Year, $md.Month, $md.Day) }
  $ref = if ($Reference) { ([datetime]$Reference).Date } else { Get-TodayNL }
  $y = $ref.Year
  for ($i = 0; $i -lt 8; $i++) {
    try {
      $c = New-Object DateTime(($y + $i), $md.Month, $md.Day)
      if ($c -ge $ref.AddDays(-30)) { return $c }
    }
    catch { }
  }
  return $null
}

function Get-GvTime([string]$Text) {
  # Kloktijd: 20:00, 20.00, 20u, 20u30, 20 uur, 20:00:00 (Excel). Geeft [TimeSpan] of $null.
  $t = ([string]$Text).Trim().ToLowerInvariant()
  if (-not $t) { return $null }
  $m = [regex]::Match($t, '^([01]?\d|2[0-3])(?:\s*[:.u]\s*([0-5]\d))?(?::[0-5]\d)?\s*(?:uur|u|h)?$')
  if ($m.Success) {
    $min = if ($m.Groups[2].Success) { [int]$m.Groups[2].Value } else { 0 }
    return New-Object TimeSpan([int]$m.Groups[1].Value, $min, 0)
  }
  if ($t -match '^24[:.]?0?0?$') { return New-Object TimeSpan(23, 59, 0) }
  return Get-TimeFromText $t
}

function Test-GvSeason($Day, [string]$Vanaf, [string]$Tot) {
  # Valt $Day binnen het seizoen vanaf..tot? Zonder jaartal geldt het elk jaar
  # (ook over de jaarwisseling: vanaf 1-11 tot 31-3).
  $d = ([datetime]$Day).Date
  $a = Get-GvMonthDay $Vanaf
  $b = Get-GvMonthDay $Tot
  if (-not $a -and -not $b) { return $true }
  if (($a -and $a.Year) -or ($b -and $b.Year) -or -not $a -or -not $b) {
    if ($a) { $ay = if ($a.Year) { $a.Year } else { $d.Year }; if ($d -lt (New-Object DateTime($ay, $a.Month, $a.Day))) { return $false } }
    if ($b) { $by = if ($b.Year) { $b.Year } else { $d.Year }; if ($d -gt (New-Object DateTime($by, $b.Month, $b.Day))) { return $false } }
    return $true
  }
  $k = $d.Month * 100 + $d.Day
  $ka = $a.Month * 100 + $a.Day
  $kb = $b.Month * 100 + $b.Day
  if ($ka -le $kb) { return ($k -ge $ka -and $k -le $kb) }
  return ($k -ge $ka -or $k -le $kb)
}

function Test-GvClosedOn($Day, [string]$List) {
  # gesloten_op: datums gescheiden door spaties, komma's of puntkomma's. Zonder jaartal: elk jaar.
  if (-not $List) { return $false }
  $d = ([datetime]$Day).Date
  $tokens = [regex]::Matches($List, '\d{4}-\d{1,2}-\d{1,2}|\d{1,2}[-/.]\d{1,2}(?:[-/.](?:\d{4}|\d{2}))?|\d{1,2}\s+[a-zA-Z]{3,9}\.?(?:\s+\d{4})?')
  foreach ($tk in $tokens) {
    $md = Get-GvMonthDay $tk.Value
    if (-not $md) { continue }
    if ($md.Month -eq $d.Month -and $md.Day -eq $d.Day -and (-not $md.Year -or $md.Year -eq $d.Year)) { return $true }
  }
  return $false
}

function ConvertTo-GvPrice([string]$Text) {
  # "12,50" / "12.5" / "EUR 12" -> euroteken + bedrag; "0" -> Gratis; andere tekst blijft staan.
  $t = ([string]$Text).Trim()
  if (-not $t) { return $null }
  if ($t -match '^(?i)(gratis|free|vrij|vrije toegang)$') { return 'Gratis' }
  if ($t -match '^(?:' + [char]0x20AC + '|eur|euro)?\s*\d+([.,]\d{1,2})?\s*(?:' + [char]0x20AC + '|eur|euro)?$') {
    $n = ConvertTo-Number $t
    if ($null -ne $n) { if ($n -eq 0) { return 'Gratis' }; return Format-Price $n }
  }
  return $t
}

function Test-GvUrl([string]$Url) {
  return ([string]$Url) -match '^https?://[^\s/]+\.[^\s/]+'
}

function Get-CategoryFromSchemaType($Node, [string]$Default = 'overig') {
  $types = (@(Get-Prop $Node '@type') | ForEach-Object { [string]$_ }) -join ' '
  if ($types -match 'MusicEvent') { return 'muziek' }
  if ($types -match 'ComedyEvent') { return 'comedy' }
  if ($types -match 'TheaterEvent|DanceEvent') { return 'theater' }
  if ($types -match 'ScreeningEvent') { return 'film' }
  if ($types -match 'SportsEvent') { return 'sport' }
  if ($types -match 'ExhibitionEvent|VisualArtsEvent') { return 'expo' }
  if ($types -match 'ChildrensEvent') { return 'familie' }
  if ($types -match 'LiteraryEvent|EducationEvent') { return 'lezing' }
  if ($types -match 'Festival|FoodEvent') { return 'evenement' }
  if ($types -match 'SaleEvent') { return 'sale' }
  if ($types -match 'CourseInstance') { return 'workshop' }
  return $Default
}

# ---------------------------------------------------------------------
# robots.txt en beschikbaarheid van een losse pagina
# ---------------------------------------------------------------------
$script:RobotsCache = @{}

function Test-RobotsAllowed([string]$Url) {
  # Mag deze URL volgens robots.txt (de regels voor User-agent: *) gelezen worden?
  # Geen robots.txt (HTTP 4xx): ja. Server- of netwerkfout: nee (zoals RFC 9309 voorschrijft).
  # Bij gelijke lengte wint Allow (zoals Google het doet).
  try { $u = [Uri]$Url } catch { return $true }
  $key = $u.Scheme + '://' + $u.Authority
  if (-not $script:RobotsCache.ContainsKey($key)) {
    $rules = [System.Collections.Generic.List[object]]::new()
    try {
      $script:LastStatus = 0
      $txt = Invoke-Fetch -Url ($key + '/robots.txt') -AllowHttpError -TimeoutSec 15
      if ($script:LastStatus -ge 500) { $rules.Add([pscustomobject]@{ Allow = $false; Pattern = '/' }) }
      elseif ($script:LastStatus -lt 400 -and $txt -and $txt -notmatch '(?i)<html') {
        $inStar = $false; $lastWasUa = $false
        foreach ($raw in ($txt -split "\r?\n")) {
          $line = ($raw -replace '#.*$', '').Trim()
          if (-not $line) { continue }
          $m = [regex]::Match($line, '^([A-Za-z-]+)\s*:\s*(.*)$')
          if (-not $m.Success) { continue }
          $field = $m.Groups[1].Value.ToLowerInvariant()
          $val = $m.Groups[2].Value.Trim()
          if ($field -eq 'user-agent') {
            if (-not $lastWasUa) { $inStar = $false }
            if ($val -eq '*') { $inStar = $true }
            $lastWasUa = $true
            continue
          }
          $lastWasUa = $false
          if (-not $inStar) { continue }
          if (($field -eq 'disallow' -or $field -eq 'allow') -and $val) {
            $rules.Add([pscustomobject]@{ Allow = ($field -eq 'allow'); Pattern = $val })
          }
        }
      }
    }
    catch {
      Write-SourceLog "robots.txt van $key niet bereikbaar: $($_.Exception.Message)"
      $rules.Add([pscustomobject]@{ Allow = $false; Pattern = '/' })
    }
    $script:RobotsCache[$key] = $rules
  }
  $path = $u.PathAndQuery
  $best = $null
  $bestLen = -1
  foreach ($r in $script:RobotsCache[$key]) {
    $rx = '^' + ([regex]::Escape($r.Pattern) -replace '\\\*', '.*')
    if ($rx.EndsWith('\$')) { $rx = $rx.Substring(0, $rx.Length - 2) + '$' }
    if ($path -cmatch $rx) {
      $len = $r.Pattern.Length
      if ($len -gt $bestLen -or ($len -eq $bestLen -and $r.Allow)) { $best = $r; $bestLen = $len }
    }
  }
  if ($null -eq $best) { return $true }
  return [bool]$best.Allow
}

function Get-UrlAvailability {
  # Beschikbaarheid volgens een ticket- of infopagina. Eerst schema.org (JSON-LD) van het evenement,
  # daarna met -UseText de paginatekst, maar die alleen voor uitverkocht, geannuleerd en laatste kaarten.
  # Geeft available / limited / soldout / cancelled, of $null als er niets betrouwbaars uit te halen is.
  param([string]$Url, [string]$Title, [switch]$UseText)
  if (-not $Url -or $Url -notmatch '^https?://') { return $null }
  if ($Url -match '(?i)mail\.google|gmail\.com|outlook\.(live|office)\.com|facebook\.com|instagram\.com|wa\.me|whatsapp|maps\.google') { return $null }
  if (-not (Test-RobotsAllowed $Url)) { Write-SourceLog "robots.txt staat lezen niet toe: $Url"; return $null }
  $html = $null
  $script:LastStatus = 0
  try { $html = Invoke-Fetch -Url $Url -AllowHttpError -TimeoutSec 25 } catch { Write-SourceLog "Pagina niet bereikbaar: $Url"; return $null }
  if ($script:LastStatus -ge 400 -or -not $html) { Write-SourceLog "Pagina gaf HTTP $($script:LastStatus): $Url"; return $null }
  $nodes = @(Get-JsonLdEvents $html)
  $pick = $null
  if ($nodes.Count -eq 1) { $pick = $nodes[0] }
  elseif ($nodes.Count -gt 1 -and $Title) {
    $tk = ConvertTo-GvKey $Title
    foreach ($n in $nodes) {
      $nk = ConvertTo-GvKey ([string](Get-Prop $n 'name'))
      if ($nk -and $tk -and ($nk.Contains($tk) -or $tk.Contains($nk))) { $pick = $n; break }
    }
  }
  if ($pick) {
    $a = Get-SchemaAvailability $pick
    if ($a) { return $a }
  }
  if ($UseText -and $nodes.Count -le 1) {
    $a = Get-AvailabilityFromText (ConvertTo-PlainText $html)
    if ($a -eq 'soldout' -or $a -eq 'cancelled' -or $a -eq 'limited') { return $a }
  }
  return $null
}

# ---------------------------------------------------------------------
# iCalendar (.ics): agenda's van o.a. Google Agenda en WordPress-agenda's
# ---------------------------------------------------------------------
function ConvertFrom-ICalValue([string]$Text) {
  if ($null -eq $Text) { return '' }
  $t = $Text.Replace('\\', [string][char]1)
  $t = $t -replace '\\[nN]', "`n"
  $t = $t.Replace('\,', ',').Replace('\;', ';').Replace([string][char]1, '\')
  return $t.Trim()
}

function ConvertFrom-ICalDate([string]$Value, [string]$Params) {
  # Geeft @{ Date = [datetime] (Nederlandse tijd); AllDay = $true/$false } of $null.
  $v = ([string]$Value).Trim()
  if ($Params -match '(?i)VALUE=DATE(;|$)' -or $v -match '^\d{8}$') {
    $m = [regex]::Match($v, '^(\d{4})(\d{2})(\d{2})')
    if (-not $m.Success) { return $null }
    try { return @{ Date = (New-Object DateTime([int]$m.Groups[1].Value, [int]$m.Groups[2].Value, [int]$m.Groups[3].Value)); AllDay = $true } } catch { return $null }
  }
  $m = [regex]::Match($v, '^(\d{4})(\d{2})(\d{2})T(\d{2})(\d{2})(\d{2})?(Z?)$')
  if (-not $m.Success) { return $null }
  $sec = if ($m.Groups[6].Success -and $m.Groups[6].Value) { [int]$m.Groups[6].Value } else { 0 }
  try { $d = New-Object DateTime([int]$m.Groups[1].Value, [int]$m.Groups[2].Value, [int]$m.Groups[3].Value, [int]$m.Groups[4].Value, [int]$m.Groups[5].Value, $sec) } catch { return $null }
  $tz = [regex]::Match([string]$Params, '(?i)TZID=("?)([^;:"]+)\1').Groups[2].Value
  if ($m.Groups[7].Value -eq 'Z' -or $tz -match '(?i)^(UTC|Etc/UTC|GMT|Etc/GMT|Z)$') {
    $d = ConvertTo-NLTime ([datetime]::SpecifyKind($d, [DateTimeKind]::Utc))
  }
  elseif ($tz -and $tz -notmatch '(?i)Europe/(Amsterdam|Brussels|Berlin|Paris|Luxembourg|Copenhagen|Oslo|Stockholm|Vienna|Rome|Madrid|Zurich|Prague|Warsaw)|W\. Europe|Romance|Central Europe|CET') {
    Write-SourceLog "iCal: tijdzone $tz wordt als Nederlandse tijd gelezen"
  }
  return @{ Date = [datetime]::SpecifyKind($d, [DateTimeKind]::Unspecified); AllDay = $false }
}

function ConvertFrom-ICalDuration([string]$Text) {
  $m = [regex]::Match(([string]$Text).Trim(), '^\+?P(?:(\d+)W)?(?:(\d+)D)?(?:T(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?)?$')
  if (-not $m.Success) { return $null }
  $g = { param($i) if ($m.Groups[$i].Success -and $m.Groups[$i].Value) { [int]$m.Groups[$i].Value } else { 0 } }
  return New-Object TimeSpan(((& $g 1) * 7 + (& $g 2)), (& $g 3), (& $g 4), (& $g 5))
}

function ConvertFrom-ICal {
  # Leest een iCalendar-bestand en geeft de voorkomens binnen [From, To) als objecten met
  # Title, Start, End (bij AllDay: laatste dag), AllDay, Location, Description, Url, Cancelled, Uid.
  # Herhalingen: RRULE FREQ=DAILY/WEEKLY (INTERVAL, COUNT, UNTIL, BYDAY), EXDATE en losse wijzigingen
  # (RECURRENCE-ID). Andere herhalingen: alleen de eerste keer.
  param([string]$Text, [datetime]$From, [datetime]$To)
  if (-not $Text -or $Text -notmatch 'BEGIN:VCALENDAR') { return }
  $unfolded = [regex]::Replace($Text, '\r?\n[ \t]', '')
  $raw = [System.Collections.Generic.List[object]]::new()
  $cur = $null
  foreach ($line in ($unfolded -split '\r?\n')) {
    if ($line -eq 'BEGIN:VEVENT') { $cur = @{ P = @{}; Ex = [System.Collections.Generic.List[string]]::new() }; continue }
    if ($line -eq 'END:VEVENT') { if ($null -ne $cur) { $raw.Add($cur) }; $cur = $null; continue }
    if ($null -eq $cur) { continue }
    $m = [regex]::Match($line, '^([A-Za-z0-9-]+)((?:;[^:;=]+=(?:"[^"]*"|[^:;]*))*):(.*)$')
    if (-not $m.Success) { continue }
    $name = $m.Groups[1].Value.ToUpperInvariant()
    if ($name -eq 'EXDATE') {
      foreach ($x in $m.Groups[3].Value.Split(',')) { $cur.Ex.Add($m.Groups[2].Value + '|' + $x.Trim()) }
      continue
    }
    if (-not $cur.P.ContainsKey($name)) { $cur.P[$name] = @{ Params = $m.Groups[2].Value; Value = $m.Groups[3].Value } }
  }

  $overridden = @{}
  foreach ($e in $raw) {
    if ($e.P.ContainsKey('RECURRENCE-ID') -and $e.P.ContainsKey('UID')) {
      $rd = ConvertFrom-ICalDate $e.P['RECURRENCE-ID'].Value $e.P['RECURRENCE-ID'].Params
      if ($rd) { $overridden[$e.P['UID'].Value + '|' + $rd.Date.ToString('yyyyMMddHHmm')] = $true }
    }
  }
  $dayNames = @{ MO = 'Monday'; TU = 'Tuesday'; WE = 'Wednesday'; TH = 'Thursday'; FR = 'Friday'; SA = 'Saturday'; SU = 'Sunday' }

  foreach ($e in $raw) {
    if (-not $e.P.ContainsKey('DTSTART')) { continue }
    $ds = ConvertFrom-ICalDate $e.P['DTSTART'].Value $e.P['DTSTART'].Params
    if (-not $ds) { continue }
    $start = $ds.Date
    $allDay = [bool]$ds.AllDay
    $dur = $null
    if ($e.P.ContainsKey('DTEND')) {
      $de = ConvertFrom-ICalDate $e.P['DTEND'].Value $e.P['DTEND'].Params
      if ($de) { $dur = $de.Date - $start }
    }
    elseif ($e.P.ContainsKey('DURATION')) { $dur = ConvertFrom-ICalDuration $e.P['DURATION'].Value }
    if ($null -eq $dur -or $dur.Ticks -lt 0) { $dur = if ($allDay) { [TimeSpan]::FromDays(1) } else { [TimeSpan]::Zero } }
    $uid = if ($e.P.ContainsKey('UID')) { [string]$e.P['UID'].Value } else { '' }
    $ex = @{}
    foreach ($x in $e.Ex) {
      $pp = $x.Split([char]'|', 2)
      $xd = ConvertFrom-ICalDate $pp[1] $pp[0]
      if ($xd) { $ex[$xd.Date.ToString('yyyyMMdd')] = $true }
    }

    $occ = [System.Collections.Generic.List[datetime]]::new()
    $rr = if ($e.P.ContainsKey('RRULE') -and -not $e.P.ContainsKey('RECURRENCE-ID')) { [string]$e.P['RRULE'].Value } else { '' }
    if (-not $rr) { $occ.Add($start) }
    else {
      $r = @{}
      foreach ($kv in $rr.Split(';')) { $p = $kv.Split([char]'=', 2); if ($p.Count -eq 2) { $r[$p[0].ToUpperInvariant()] = $p[1] } }
      $freq = [string]$r['FREQ']
      $interval = 1
      if ($r['INTERVAL']) { [void][int]::TryParse([string]$r['INTERVAL'], [ref]$interval); if ($interval -lt 1) { $interval = 1 } }
      $count = 0
      if ($r['COUNT']) { [void][int]::TryParse([string]$r['COUNT'], [ref]$count) }
      $until = $null
      if ($r['UNTIL']) {
        $u = ConvertFrom-ICalDate ([string]$r['UNTIL']) ''
        if ($u) { $until = if ($u.AllDay) { $u.Date.AddDays(1).AddSeconds(-1) } else { $u.Date } }
      }
      $byday = [System.Collections.Generic.List[string]]::new()
      if ($r['BYDAY']) {
        foreach ($b in ([string]$r['BYDAY']).Split(',')) {
          $code = ($b -replace '^[+-]?\d+', '').ToUpperInvariant()
          if ($dayNames.ContainsKey($code)) { $byday.Add($dayNames[$code]) }
        }
      }
      if ($freq -ne 'DAILY' -and $freq -ne 'WEEKLY') {
        Write-SourceLog "iCal: herhaling $freq niet ondersteund, alleen de eerste keer: $(ConvertFrom-ICalValue ([string]$e.P['SUMMARY'].Value))"
        $occ.Add($start)
      }
      else {
        $limit = $To
        if ($until -and $until -lt $limit) { $limit = $until }
        $wkStart = $start.Date.AddDays( - (([int]$start.DayOfWeek + 6) % 7))
        $d = $start.Date
        if ($count -eq 0 -and $From.Date.AddDays(-1) -gt $d) { $d = $From.Date.AddDays(-1) }
        $n = 0
        $guard = 0
        while ($d -lt $limit -and $guard -lt 4000) {
          $guard++
          $ok = $false
          if ($freq -eq 'DAILY') { $ok = ((($d - $start.Date).Days % $interval) -eq 0) }
          else {
            $wk = [int][math]::Floor(($d - $wkStart).Days / 7)
            $dayOk = if ($byday.Count) { $byday.Contains($d.DayOfWeek.ToString()) } else { $d.DayOfWeek -eq $start.DayOfWeek }
            $ok = $dayOk -and (($wk % $interval) -eq 0)
          }
          if ($ok) {
            $o = $d.Add($start.TimeOfDay)
            if ($o -ge $start -and (-not $until -or $o -le $until)) {
              $n++
              if ($count -and $n -gt $count) { break }
              $occ.Add($o)
            }
          }
          $d = $d.AddDays(1)
        }
      }
    }

    $title = if ($e.P.ContainsKey('SUMMARY')) { ConvertFrom-ICalValue $e.P['SUMMARY'].Value } else { '' }
    if (-not $title) { continue }
    $loc = if ($e.P.ContainsKey('LOCATION')) { ConvertFrom-ICalValue $e.P['LOCATION'].Value } else { '' }
    $desc = if ($e.P.ContainsKey('DESCRIPTION')) { ConvertFrom-ICalValue $e.P['DESCRIPTION'].Value } else { '' }
    $url = if ($e.P.ContainsKey('URL')) { ConvertFrom-ICalValue $e.P['URL'].Value } else { '' }
    if (-not $url) { $um = [regex]::Match($desc, 'https?://[^\s<>"]+'); if ($um.Success) { $url = $um.Value.TrimEnd('.', ',', ')') } }
    $cancelled = ($e.P.ContainsKey('STATUS') -and ([string]$e.P['STATUS'].Value).Trim().ToUpperInvariant() -eq 'CANCELLED')
    $isOverride = $e.P.ContainsKey('RECURRENCE-ID')

    foreach ($o in $occ) {
      if (-not $isOverride -and $uid -and $overridden.ContainsKey($uid + '|' + $o.ToString('yyyyMMddHHmm'))) { continue }
      if ($ex.ContainsKey($o.ToString('yyyyMMdd'))) { continue }
      if ($allDay) {
        $last = $o.Add($dur).AddDays(-1)
        if ($last -lt $o) { $last = $o }
        if (-not (Test-InRange -Start $o -End $last.AddDays(1).AddSeconds(-1) -From $From -To $To)) { continue }
        $end = $last
      }
      else {
        $end = if ($dur.Ticks -gt 0) { $o.Add($dur) } else { $null }
        if (-not (Test-InRange -Start $o -End $end -From $From -To $To)) { continue }
      }
      [pscustomobject]@{ Title = $title; Start = $o; End = $end; AllDay = $allDay; Location = $loc; Description = $desc; Url = $url; Cancelled = $cancelled; Uid = $uid }
    }
  }
}

function Find-ICalLink([string]$Html, [string]$BaseUrl) {
  # Zoekt op een pagina een link naar een agendabestand (.ics, webcal://, ?ical=1, /ical/).
  if (-not $Html) { return $null }
  $m = [regex]::Match($Html, '(?i)<link[^>]+type\s*=\s*["'']text/calendar["''][^>]*>')
  if ($m.Success) { $h = Get-Attr $m.Value 'href'; if ($h) { return ((Resolve-Url $BaseUrl $h) -replace '^webcal://', 'https://') } }
  foreach ($l in @(Get-Links -Html $Html -BaseUrl $BaseUrl -HrefPattern '(?i)\.ics(\?|$)|^webcal:|[?&]ical=1|/ical/?$|outlook-ical')) {
    if ($l.Url) { return ($l.Url -replace '^webcal://', 'https://') }
  }
  return $null
}
