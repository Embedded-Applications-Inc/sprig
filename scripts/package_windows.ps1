# Builds a release of Sprig for Windows x64 and packages it as
# dist\sprig-<version>-windows-x64.zip, and as an installer (scripts\sprig.iss),
# dist\sprig-<version>-windows-x64-setup.exe. Run on Windows from the repo root:
#
#   powershell -ExecutionPolicy Bypass -File scripts\package_windows.ps1
#
# Needs: Flutter (stable), Visual Studio 2022 with the "Desktop development
# with C++" workload, and Git for Windows (Sprig runs git.exe at runtime).
# The installer needs Inno Setup 6.3 or later (winget install JRSoftware.InnoSetup). Without
# it only the zip is built, with a warning; -RequireInstaller makes that an error, so that a
# release (.release.json) can't pick up an older version's installer from dist.
#
# With -DeployTo <folder>, the unzipped app is also copied to that folder, replacing what was
# there (build.cmd deploys to _deploy\sprig). A relative folder is taken from the repo root.
#
# Flutter doesn't have to be on PATH: the script also tries FLUTTER_ROOT and the usual
# install folders, and -Flutter <path to flutter.bat, or the SDK folder> picks one outright.
param([string]$DeployTo, [string]$Flutter, [switch]$RequireInstaller)
$ErrorActionPreference = 'Stop'
Set-Location (Join-Path $PSScriptRoot '..')

function Find-Flutter([string]$given) {
    if ($given) {
        foreach ($p in $given, (Join-Path $given 'bin\flutter.bat')) { if (Test-Path $p -PathType Leaf) { return (Resolve-Path $p).Path } }
        throw "-Flutter ${given}: no flutter.bat there"
    }
    $onPath = Get-Command flutter -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($onPath) { return $onPath.Source }
    $sdks = @($env:FLUTTER_ROOT, 'C:\_dev\flutter', 'C:\flutter', 'C:\src\flutter', 'C:\dev\flutter', 'C:\tools\flutter',
        (Join-Path $env:USERPROFILE 'flutter'), (Join-Path $env:USERPROFILE 'dev\flutter'), (Join-Path $env:USERPROFILE 'fvm\default'),
        (Join-Path $env:LOCALAPPDATA 'flutter')) | Where-Object { $_ }
    foreach ($sdk in $sdks) {
        $bat = Join-Path $sdk 'bin\flutter.bat'
        if (Test-Path $bat -PathType Leaf) { return $bat }
    }
    throw ("Flutter not found: it isn't on PATH, and none of these has bin\flutter.bat:`n  " + ($sdks -join "`n  ") +
        "`nInstall Flutter (https://docs.flutter.dev/get-started/install/windows), add its bin folder to PATH," +
        " or pass -Flutter <SDK folder> (build.cmd passes its arguments on).")
}
$flutterBat = Find-Flutter $Flutter
Write-Host "Using $flutterBat"

# Inno Setup's compiler, or $null. Its installer doesn't add it to PATH.
function Find-InnoSetup {
    $onPath = Get-Command ISCC.exe -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($onPath) { return $onPath.Source }
    foreach ($root in (Join-Path $env:LOCALAPPDATA 'Programs'), ${env:ProgramFiles(x86)}, $env:ProgramFiles) {
        if (-not $root) { continue }
        $found = Get-Item (Join-Path $root 'Inno Setup *\ISCC.exe') -ErrorAction SilentlyContinue | Sort-Object FullName | Select-Object -Last 1
        if ($found) { return $found.FullName }
    }
}
$iscc = Find-InnoSetup
if (-not $iscc) {
    $missing = 'Inno Setup not found, so the installer cannot be built. Get it with: winget install JRSoftware.InnoSetup'
    if ($RequireInstaller) { throw $missing }
    Write-Warning $missing
}

# The version is the last v* release tag's, so a build can't carry an older number than its
# release; pubspec.yaml's is used only when there is no tag yet.
# Build number = commits since that tag (0 on the tag itself), so builds between releases are
# told apart in the title bar and file version.
# --always prints just a hash (no error) when there is no tag yet.
$describe = git describe --tags --long --match 'v[0-9]*' --always
$version = if ($describe -match '^v(\d+\.\d+\.\d+)') { $Matches[1] } else {
    (Select-String -Path pubspec.yaml -Pattern '^version:\s*([^+\s]+)').Matches[0].Groups[1].Value
}
$build = if ($describe -match '-(\d+)-g[0-9a-f]+$') { $Matches[1] } else { git rev-list --count HEAD }
Write-Host "Version $version, build number $build ($describe)"

$name = "sprig-$version-windows-x64"
$out = Join-Path 'dist' $name
$zip = Join-Path 'dist' "$name.zip"
$setup = Join-Path 'dist' "$name-setup.exe"

& $flutterBat build windows --release --build-name $version --build-number $build --suppress-analytics
if ($LASTEXITCODE -ne 0) { throw "flutter build failed" }

if (Test-Path $out) { Remove-Item -Recurse -Force $out }
if (Test-Path $zip) { Remove-Item -Force $zip }
if (Test-Path $setup) { Remove-Item -Force $setup }
New-Item -ItemType Directory -Force -Path $out | Out-Null
Copy-Item -Recurse 'build\windows\x64\runner\Release\*' $out

# Bundle the Visual C++ runtime so Sprig runs on PCs without it installed.
foreach ($dll in 'msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll') {
    $src = Join-Path $env:WINDIR "System32\$dll"
    if (Test-Path $src) { Copy-Item $src $out } else { Write-Warning "$dll not found; target PCs will need the VC++ redistributable" }
}

Compress-Archive -Path $out -DestinationPath $zip
Write-Host "Built $zip"

if ($iscc) {
    & $iscc /Q "/DAppVersion=$version" "/DBuild=$build" "/DSourceDir=$((Resolve-Path $out).Path)" `
        "/DOutputDir=$((Resolve-Path 'dist').Path)" "/DOutputName=$name-setup" 'scripts\sprig.iss'
    if ($LASTEXITCODE -ne 0) { throw "Building the installer failed (ISCC exit code $LASTEXITCODE)" }
    Write-Host "Built $setup"
}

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
