[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$GuiExecutable,
    [Parameter(Mandatory)][string]$SwiftProductsDirectory,
    [Parameter(Mandatory)][string]$QtBinDirectory,
    [Parameter(Mandatory)][string[]]$RuntimeDirectory,
    [Parameter(Mandatory)][string]$NoticesDirectory,
    [string]$OutputDirectory,
    [string]$LauncherDirectory,
    [string]$LauncherRuntimeDirectory,
    [string]$InnoCompiler,
    [string]$FfmpegDirectory,
    [switch]$GitHubRelease,
    [string]$Python = 'python.exe'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ($env:OS -ne 'Windows_NT') {
    throw 'Windows wird für die Paketierung benötigt.'
}

$root = Split-Path -Parent $PSScriptRoot
if (-not $OutputDirectory) { $OutputDirectory = Join-Path $root 'build/windows-release' }
$version = ([IO.File]::ReadAllText((Join-Path $root 'VERSION'))).Trim()
if ($version -cnotmatch '^(0|[1-9][0-9]{0,8})(\.(0|[1-9][0-9]{0,8})){2}$') {
    throw 'VERSION enthält keine kanonische dreiteilige Releaseversion.'
}
if (([bool]$LauncherDirectory -ne [bool]$InnoCompiler) -or
    ([bool]$LauncherRuntimeDirectory -ne [bool]$InnoCompiler)) {
    throw 'Für Setup bitte LauncherDirectory, LauncherRuntimeDirectory und InnoCompiler gemeinsam angeben.'
}

$products = Resolve-Path -LiteralPath $SwiftProductsDirectory
if ($products.Provider.Name -ne 'FileSystem') {
    throw 'Das Swift-Produktverzeichnis muss im Dateisystem liegen.'
}
$SwiftProductsDirectory = $products.ProviderPath
if ([IO.File]::ReadAllText((Join-Path $SwiftProductsDirectory 'VERSION')).Trim() -cne $version) {
    throw 'Die Version der Swift-Produkte passt nicht zum Paket.'
}

if ($GitHubRelease) {
    if (-not $InnoCompiler -or -not $FfmpegDirectory) {
        throw 'Für GitHub werden das Setup und der Videoencoder benötigt.'
    }
    # Der installierte Helfer bleibt über Updates hinweg bestehen. Den gebauten
    # Helfer selbst prüfen, damit kein lokaler oder unkonfigurierter Bau ins Setup gerät.
    $key = [IO.File]::ReadAllText((Join-Path $root 'config/sparkle-public-key.txt')).Trim()
    $feed = 'https://danielmuellerir.github.io/savage_modplayer/windows/stable.json'
    $helper = Get-Item -LiteralPath (Join-Path $LauncherDirectory 'savage-update.exe')
    $binary = [IO.File]::ReadAllBytes($helper.FullName)
    $ascii = [Text.Encoding]::ASCII.GetString($binary)
    if ($key.Length -ne 44 -or -not $ascii.Contains($key) -or -not $ascii.Contains($feed) -or
        $ascii.Contains('11qYAYKxCrfVS/7TyWQHOg7hcvPapiMlrwIaaPcHURo=')) {
        throw 'Updatehelfer ohne passenden GitHub-Kanal oder mit Testschlüssel.'
    }
    $origin = Get-Content -LiteralPath (Join-Path $NoticesDirectory 'versions.txt') -Raw
    if (-not $origin -or $origin -match 'not for redistribution|internal evaluation') {
        throw 'Die Herkunftsnachweise sind nicht für die Weitergabe bestimmt.'
    }
}

function Get-SafeItem([string]$Path) {
    $item = Get-Item -LiteralPath $Path -Force
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
        throw "Symbolischer Link oder Reparse Point als Eingabe: $Path"
    }
    return $item
}

function Copy-PackageFile([string]$Source, [string]$Destination) {
    $item = Get-SafeItem $Source
    if ($item.PSIsContainer -or $item.Length -eq 0) {
        throw "Erwartet wird eine nichtleere Datei: $Source"
    }
    if (Test-Path -LiteralPath $Destination) {
        throw "Paketdatei würde überschrieben: $Destination"
    }
    Copy-Item -LiteralPath $item.FullName -Destination $Destination
}

function Copy-Notices([string]$Source, [string]$Destination) {
    $directory = Get-SafeItem $Source
    $items = @(Get-ChildItem -LiteralPath $directory.FullName -Force)
    if (-not $directory.PSIsContainer -or $items.Count -eq 0) {
        throw "Leeres oder ungültiges Lizenzverzeichnis: $Source"
    }
    if (-not (Test-Path -LiteralPath $Destination)) {
        [void][IO.Directory]::CreateDirectory($Destination)
    }
    foreach ($item in $items) {
        $target = Join-Path $Destination $item.Name
        if ($item.PSIsContainer) {
            Copy-Notices $item.FullName $target
        } else {
            Copy-PackageFile $item.FullName $target
        }
    }
}

function Copy-Runtime([string]$Source, [string]$Destination) {
    $directory = Get-SafeItem $Source
    if (-not $directory.PSIsContainer) { throw "Ungültiges DLL-Verzeichnis: $Source" }
    $libraries = @(Get-ChildItem -LiteralPath $directory.FullName -Filter '*.dll' -File -Force)
    if ($libraries.Count -eq 0) { throw "Leeres DLL-Verzeichnis: $Source" }
    foreach ($library in $libraries) {
        Copy-PackageFile $library.FullName (Join-Path $Destination $library.Name)
    }
}

function Add-OptionalTool([string]$Source, [string]$Name, [string]$Bundle) {
    $directory = Get-SafeItem $Source
    Copy-PackageFile (Join-Path $directory.FullName "$Name.exe") (Join-Path $Bundle "$Name.exe")
    foreach ($library in Get-ChildItem -LiteralPath $directory.FullName -Filter '*.dll' -File -Force) {
        Copy-PackageFile $library.FullName (Join-Path $Bundle $library.Name)
    }
    Copy-Notices (Join-Path $directory.FullName 'licenses') (Join-Path $Bundle "licenses/$Name")
}

function Assert-PlainTree([string]$Path) {
    $directory = Get-SafeItem $Path
    foreach ($entry in Get-ChildItem -LiteralPath $directory.FullName -Force) {
        $item = Get-SafeItem $entry.FullName
        if ($item.PSIsContainer) { Assert-PlainTree $item.FullName }
    }
}

function Invoke-PackageTool([string]$Program, [string[]]$Arguments) {
    & $Program @Arguments
    if ($LASTEXITCODE -ne 0) { throw "$Program ist mit Exitcode $LASTEXITCODE fehlgeschlagen." }
}

$output = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputDirectory)
[void][IO.Directory]::CreateDirectory($output)
$release = Join-Path $output $version
if (Test-Path -LiteralPath $release) { throw "Ausgabeverzeichnis ist bereits vorhanden: $release" }

$stage = Join-Path $output ('.package-' + [Guid]::NewGuid().ToString('N'))
$artifacts = Join-Path $stage 'artifacts'
$bundle = Join-Path $artifacts 'bundle'
[void][IO.Directory]::CreateDirectory($bundle)
try {
    Copy-PackageFile $GuiExecutable (Join-Path $bundle 'savage-mod-player.exe')
    foreach ($name in 'savage-desktop-engine.exe', 'savage-cli.exe') {
        $program = Join-Path $bundle $name
        Copy-PackageFile (Join-Path $SwiftProductsDirectory $name) $program
        if (-not [Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($program)).Contains("SavageModPlayer-Swift-$version-end")) {
            throw "Falsche oder fehlende Buildversion in $name."
        }
    }

    $qtBin = (Get-SafeItem $QtBinDirectory).FullName
    $deployQt = (Get-SafeItem (Join-Path $qtBin 'windeployqt.exe')).FullName
    $oldPath = $env:PATH
    Push-Location -LiteralPath $bundle
    try {
        $env:PATH = "$qtBin;$oldPath"
        Invoke-PackageTool $deployQt @(
            '--release', '--no-compiler-runtime', '--include-plugins', 'qoffscreen', '--dir', $bundle,
            '--no-system-d3d-compiler', '--no-system-dxc-compiler', '--no-opengl-sw', '--skip-plugin-types', 'qmltooling',
            '--plugindir', 'plugins', '--qml-deploy-dir', 'qml', '--translationdir', 'translations',
            '--qmldir', (Join-Path $root 'linux/gui'), (Join-Path $bundle 'savage-mod-player.exe')
        )
    } finally {
        $env:PATH = $oldPath
        Pop-Location
    }
    Assert-PlainTree $bundle
    [IO.File]::WriteAllText((Join-Path $bundle 'qt.conf'), "[Paths]`nPrefix=.`nPlugins=plugins`nQmlImports=qml`nTranslations=translations`n")
    [IO.File]::WriteAllText((Join-Path $bundle 'VERSION'), "$version`n")

    foreach ($directory in $RuntimeDirectory) { Copy-Runtime $directory $bundle }
    $notices = Join-Path $bundle 'licenses'
    Copy-Notices $NoticesDirectory $notices
    Copy-PackageFile (Join-Path $root 'LICENSE') (Join-Path $notices 'Savage-LICENSE.txt')
    Copy-PackageFile (Join-Path $root 'linux/licenses/Swift-LICENSE.txt') (Join-Path $notices 'Swift-LICENSE.txt')
    Copy-PackageFile (Join-Path $root 'linux/gui/fonts/Geist-OFL.txt') (Join-Path $notices 'Geist-OFL.txt')
    if ($FfmpegDirectory) {
        Add-OptionalTool $FfmpegDirectory 'ffmpeg' $bundle
        $codecs = & (Join-Path $bundle 'ffmpeg.exe') -hide_banner -encoders
        if ($LASTEXITCODE -or -not ($codecs -match '\blibopenh264\b') -or -not ($codecs -match '\bpcm_f32le\b')) {
            throw 'Der Videoexport benötigt die FFmpeg-Encoder libopenh264 und pcm_f32le.'
        }
    }

    $basename = "savage-mod-player-$version-windows-x64"
    $archive = Join-Path $artifacts "$basename.zip"
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    # Explizite ZIP-Pfade funktionieren auch mit Windows PowerShell und älterem .NET-Zielframework.
    $zip = [IO.Compression.ZipFile]::Open($archive, [IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($file in Get-ChildItem -LiteralPath $bundle -File -Recurse -Force) {
            $entry = $file.FullName.Substring($bundle.Length + 1).Replace('\', '/')
            [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $file.FullName, $entry)
        }
    } finally {
        $zip.Dispose()
    }
    $validate = @((Join-Path $PSScriptRoot 'update-manifest.py'), $archive, '--version', $version)

    if ($InnoCompiler) {
        $launchers = Join-Path $stage 'launchers'
        [void][IO.Directory]::CreateDirectory($launchers)
        foreach ($name in 'savage-launcher.exe', 'savage-cli.exe', 'savage-update.exe') {
            Copy-PackageFile (Join-Path $LauncherDirectory $name) (Join-Path $launchers $name)
        }
        $launcherRuntime = Join-Path $stage 'launcher-runtime'
        [void][IO.Directory]::CreateDirectory($launcherRuntime)
        Copy-Runtime $LauncherRuntimeDirectory $launcherRuntime

        foreach ($name in 'OpenSSL-LICENSE.txt', 'libarchive-LICENSE.txt', 'liblzma-LICENSE.txt',
                         'zlib-LICENSE.txt', 'MSVC-REDIST.txt') {
            Copy-PackageFile (Join-Path $notices $name) (Join-Path $launchers $name)
        }

        Invoke-PackageTool $Python ($validate + @('--launcher-directory', $launchers,
                                                  '--launcher-runtime-directory', $launcherRuntime))
        $runtimeNames = (Get-ChildItem -LiteralPath $launcherRuntime -Filter '*.dll' -File -Name |
            Sort-Object) -join '|'
        # Der anfängliche Versionszeiger gehört zur selben Setup-Transaktion wie die Programme.
        $initial = [ordered]@{ active = $version; previous = ''; pending = $false; rejected = '' }
        $initial | ConvertTo-Json -Compress | Set-Content -LiteralPath (Join-Path $launchers 'active.json') -Encoding utf8NoBOM
        Invoke-PackageTool $InnoCompiler @(
            "/DProductVersion=$version", "/DBundleDir=$bundle", "/DLauncherDir=$launchers",
            "/DLauncherRuntimeDir=$launcherRuntime", "/DLauncherRuntimeNames=$runtimeNames",
            "/O$artifacts", "/F$basename-setup", (Join-Path $PSScriptRoot 'setup.iss')
        )
    } else {
        Invoke-PackageTool $Python $validate
    }
    [IO.Directory]::Move($artifacts, $release)
    Write-Output "RELEASE OK: $release"
} finally {
    Remove-Item -LiteralPath $stage -Recurse -Force
}
