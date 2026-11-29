# Tiny local web server for the browser version (no Python / Node needed)
param([int]$Port = 8080)

$Root = (Resolve-Path (Join-Path $PSScriptRoot '..\browser')).Path
$Mime = @{
    '.html' = 'text/html; charset=utf-8'; '.js' = 'application/javascript; charset=utf-8'
    '.css' = 'text/css; charset=utf-8'; '.json' = 'application/json'; '.wasm' = 'application/wasm'
    '.gz' = 'application/octet-stream'; '.png' = 'image/png'; '.svg' = 'image/svg+xml'
    '.ico' = 'image/x-icon'; '.webmanifest' = 'application/manifest+json'
}

Add-Type -AssemblyName System.Net.Http
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$Http = New-Object System.Net.Http.HttpClient
$Http.Timeout = [TimeSpan]::FromMinutes(5)
# Browser -> this server -> AI provider (many AI APIs block direct browser calls via CORS)
$Proxies = @{
    'proxy/gemini/'   = 'https://generativelanguage.googleapis.com/'
    'proxy/groq/'     = 'https://api.groq.com/'
}

$listener = $null
for ($p = $Port; $p -lt $Port + 20; $p++) {
    try {
        $listener = New-Object System.Net.HttpListener
        $listener.Prefixes.Add("http://localhost:$p/")
        $listener.Start()
        $Port = $p
        break
    } catch { $listener = $null }
}
if (-not $listener) { Write-Host 'Could not open a port 8080-8099'; exit 1 }

$url = "http://localhost:$Port/"
Write-Host "Glasses OCR web: $url" -ForegroundColor Green
Write-Host 'Close this window to stop the server.'
Start-Process $url

while ($listener.IsListening) {
    $ctx = $listener.GetContext()
    $res = $ctx.Response
    try {
        $rel = [Uri]::UnescapeDataString($ctx.Request.Url.AbsolutePath.TrimStart('/'))
        $proxyKey = $Proxies.Keys | Where-Object { $rel.StartsWith($_) } | Select-Object -First 1
        if ($proxyKey) {
            $target = $Proxies[$proxyKey] + $rel.Substring($proxyKey.Length)
            $reader = New-Object IO.StreamReader($ctx.Request.InputStream, [Text.Encoding]::UTF8)
            $body = $reader.ReadToEnd()
            $msg = New-Object System.Net.Http.HttpRequestMessage([System.Net.Http.HttpMethod]::Post, $target)
            $msg.Content = New-Object System.Net.Http.StringContent($body, [Text.Encoding]::UTF8, 'application/json')
            $auth = $ctx.Request.Headers['Authorization']
            if ($auth) { [void]$msg.Headers.TryAddWithoutValidation('Authorization', $auth) }
            [void]$msg.Headers.TryAddWithoutValidation('Accept', 'application/json')
            $resp = $Http.SendAsync($msg).GetAwaiter().GetResult()
            $bytes = $resp.Content.ReadAsByteArrayAsync().GetAwaiter().GetResult()
            $res.StatusCode = [int]$resp.StatusCode
            $res.ContentType = 'application/json; charset=utf-8'
            $res.ContentLength64 = $bytes.Length
            $res.OutputStream.Write($bytes, 0, $bytes.Length)
            continue
        }
        if ([string]::IsNullOrEmpty($rel)) { $rel = 'index.html' }
        $file = [IO.Path]::GetFullPath((Join-Path $Root $rel))
        if ($file.StartsWith($Root) -and (Test-Path $file -PathType Leaf)) {
            $bytes = [IO.File]::ReadAllBytes($file)
            $ext = [IO.Path]::GetExtension($file).ToLower()
            $res.ContentType = $(if ($Mime.ContainsKey($ext)) { $Mime[$ext] } else { 'application/octet-stream' })
            $res.Headers.Add('Cache-Control', 'no-cache')
            $res.ContentLength64 = $bytes.Length
            if ($ctx.Request.HttpMethod -ne 'HEAD') { $res.OutputStream.Write($bytes, 0, $bytes.Length) }
        } else {
            $res.StatusCode = 404
        }
    } catch {
        $res.StatusCode = 500
    } finally {
        $res.Close()
    }
}
