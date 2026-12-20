# Eenvoudige lokale webserver om de app op deze pc te testen (alleen bereikbaar via localhost).
# Gebruik: powershell -NoProfile -ExecutionPolicy Bypass -File tools\serve.ps1 [-Port 8766] [-DataDir <map>]
# Open daarna http://localhost:8766/app/ in de browser.
# -DataDir: serveer /app/data/* uit deze map in plaats van app\data (bijv. voorbeeldgegevens om de weergave te testen).
param(
  [int]$Port = 8766,
  [string]$Root = (Split-Path -Parent $PSScriptRoot),
  [string]$DataDir = ''
)

$ErrorActionPreference = 'Stop'
$rootFull = [IO.Path]::GetFullPath($Root).TrimEnd('\')
$dataFull = if ($DataDir) { [IO.Path]::GetFullPath($DataDir).TrimEnd('\') } else { '' }

$mime = @{
  '.html' = 'text/html; charset=utf-8'
  '.js' = 'text/javascript; charset=utf-8'
  '.css' = 'text/css; charset=utf-8'
  '.json' = 'application/json; charset=utf-8'
  '.webmanifest' = 'application/manifest+json; charset=utf-8'
  '.png' = 'image/png'
  '.jpg' = 'image/jpeg'
  '.woff2' = 'font/woff2'
  '.woff' = 'font/woff'
  '.svg' = 'image/svg+xml'
  '.ico' = 'image/x-icon'
  '.md' = 'text/plain; charset=utf-8'
  '.txt' = 'text/plain; charset=utf-8'
}

function Send-Bytes($res, [int]$status, [byte[]]$bytes, [string]$type) {
  $res.StatusCode = $status
  if ($type) { $res.ContentType = $type }
  $res.Headers['Cache-Control'] = 'no-store'
  $res.ContentLength64 = $bytes.Length
  $res.OutputStream.Write($bytes, 0, $bytes.Length)
}

function Send-Text($res, [int]$status, [string]$text) {
  Send-Bytes $res $status ([Text.Encoding]::UTF8.GetBytes($text)) 'text/plain; charset=utf-8'
}

$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add("http://localhost:$Port/")
$listener.Start()
Write-Host "Testserver actief: http://localhost:$Port/app/  (map: $rootFull)"
if ($dataFull) { Write-Host "Gegevens uit: $dataFull" }

while ($listener.IsListening) {
  $ctx = $listener.GetContext()
  $req = $ctx.Request
  $res = $ctx.Response
  try {
    $path = [Uri]::UnescapeDataString($req.Url.AbsolutePath)
    if ($path -eq '/') {
      $res.StatusCode = 302
      $res.RedirectLocation = '/app/'
    }
    elseif ($dataFull -and $path.StartsWith('/app/data/')) {
      $file = Join-Path $dataFull ([IO.Path]::GetFileName($path))
      if (Test-Path -LiteralPath $file -PathType Leaf) { Send-Bytes $res 200 ([IO.File]::ReadAllBytes($file)) $mime['.json'] }
      else { Send-Text $res 404 'niet gevonden' }
    }
    else {
      $rel = $path.TrimStart('/').Replace('/', '\')
      $full = [IO.Path]::GetFullPath([IO.Path]::Combine($rootFull, $rel))
      if (-not $full.StartsWith($rootFull, [StringComparison]::OrdinalIgnoreCase)) {
        Send-Text $res 403 'verboden'
      }
      elseif ((Test-Path -LiteralPath $full -PathType Container) -and -not $path.EndsWith('/')) {
        $res.StatusCode = 301
        $res.RedirectLocation = $path + '/'
      }
      else {
        if (Test-Path -LiteralPath $full -PathType Container) { $full = Join-Path $full 'index.html' }
        if (Test-Path -LiteralPath $full -PathType Leaf) {
          $type = $mime[[IO.Path]::GetExtension($full).ToLower()]
          if (-not $type) { $type = 'application/octet-stream' }
          Send-Bytes $res 200 ([IO.File]::ReadAllBytes($full)) $type
        }
        else { Send-Text $res 404 'niet gevonden' }
      }
    }
  }
  catch {
    try { Send-Text $res 500 $_.Exception.Message } catch { }
  }
  finally {
    try { $res.OutputStream.Close() } catch { }
  }
}
