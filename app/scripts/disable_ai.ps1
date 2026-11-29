# Turns OFF the on-device AI plugin (use if the APK build fails because of it).
# Run enable again with: scripts\disable_ai.ps1 -Enable
param([switch]$Enable)
$Root = Split-Path -Parent $PSScriptRoot
$Utf8NoBom = New-Object System.Text.UTF8Encoding $false
$engine = Join-Path $Root 'lib\ai\ai_engine.dart'
$pubspec = Join-Path $Root 'pubspec.yaml'
$e = [IO.File]::ReadAllText($engine)
$p = [IO.File]::ReadAllText($pubspec)
if ($Enable) {
    $e = $e.Replace("export 'ai_engine_stub.dart';", "export 'ai_engine_edge.dart';")
    $p = [regex]::Replace($p, '(?m)^#DISABLED#', '')
    Write-Host 'On-device AI: ENABLED'
} else {
    $e = $e.Replace("export 'ai_engine_edge.dart';", "export 'ai_engine_stub.dart';")
    $p = [regex]::Replace($p, '(?m)^(\s*flutter_edge_ai.*# AI-PLUGIN)', '#DISABLED#$1')
    Write-Host 'On-device AI: DISABLED (OCR, speech and everything else still work)'
}
[IO.File]::WriteAllText($engine, $e, $Utf8NoBom)
[IO.File]::WriteAllText($pubspec, $p, $Utf8NoBom)
Set-Location $Root
& flutter pub get
