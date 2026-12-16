# Builds a release of Sprig for Windows x64 and packages it as
# dist\sprig-<version>-windows-x64.zip. Run on Windows from the repo root:
#
#   powershell -ExecutionPolicy Bypass -File scripts\package_windows.ps1
#
# Needs: Flutter (stable), Visual Studio 2022 with the "Desktop development
# with C++" workload, and Git for Windows (Sprig runs git.exe at runtime).
#
# With -DeployTo <folder>, the unzipped app is also copied to that folder, replacing what was
# there (build.cmd deploys to _deploy\sprig). A relative folder is taken from the repo root.
param([string]$DeployTo)
$ErrorActionPreference = 'Stop'
Set-Location (Join-Path $PSScriptRoot '..')

$version = (Select-String -Path pubspec.yaml -Pattern '^version:\s*([^+\s]+)').Matches[0].Groups[1].Value
$name = "sprig-$version-windows-x64"
$out = Join-Path 'dist' $name
$zip = Join-Path 'dist' "$name.zip"

# Build number = commits since the last v* release tag (0 on the tag itself), so
# builds between releases are told apart in the title bar and file version.
# --always prints just a hash (no error) when there is no tag yet.
$describe = git describe --tags --long --match 'v[0-9]*' --always
$build = if ($describe -match '-(\d+)-g[0-9a-f]+$') { $Matches[1] } else { git rev-list --count HEAD }
Write-Host "Build number $build ($describe)"

flutter build windows --release --build-number $build --suppress-analytics
if ($LASTEXITCODE -ne 0) { throw "flutter build failed" }

if (Test-Path $out) { Remove-Item -Recurse -Force $out }
if (Test-Path $zip) { Remove-Item -Force $zip }
New-Item -ItemType Directory -Force -Path $out | Out-Null
Copy-Item -Recurse 'build\windows\x64\runner\Release\*' $out

# Bundle the Visual C++ runtime so Sprig runs on PCs without it installed.
foreach ($dll in 'msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll') {
    $src = Join-Path $env:WINDIR "System32\$dll"
    if (Test-Path $src) { Copy-Item $src $out } else { Write-Warning "$dll not found; target PCs will need the VC++ redistributable" }
}

Compress-Archive -Path $out -DestinationPath $zip
Write-Host "Built $zip"

if ($DeployTo) {
    $deploy = if ([IO.Path]::IsPathRooted($DeployTo)) { $DeployTo } else { Join-Path (Get-Location) $DeployTo }
    $deploy = [IO.Path]::GetFullPath($deploy)
    # A running copy locks its files, which would leave a half-updated folder.
    $running = Get-Process sprig -ErrorAction SilentlyContinue | Where-Object { $_.Path -and $_.Path.StartsWith($deploy, [StringComparison]::OrdinalIgnoreCase) }
    if ($running) { throw "Sprig is running from $deploy; close it and run the build again" }
    # /MIR makes the folder an exact copy: files the new build no longer has are removed.
    robocopy $out $deploy /MIR /NFL /NDL /NJH /NJS /NP | Out-Null
    if ($LASTEXITCODE -ge 8) { throw "Copying to $deploy failed (robocopy exit code $LASTEXITCODE)" }
    Write-Host "Deployed to $deploy (sprig.exe $((Get-Item (Join-Path $deploy 'sprig.exe')).VersionInfo.FileVersion))"
} else {
    Write-Host "Unzip anywhere and run sprig.exe (optionally: sprig.exe C:\path\to\repo)."
}
# robocopy reports success as 1 (files copied); don't let that become the script's exit code.
exit 0
