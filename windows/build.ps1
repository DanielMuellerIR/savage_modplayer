#requires -Version 7.2
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$QtRoot,
    [Parameter(Mandatory)][string]$Dependencies,
    [ValidateSet('Debug', 'Release')][string]$Configuration = 'Release',
    [string]$UpdateFeed = '',
    [string]$UpdatePublicKey = '',
    [int]$Jobs = 6
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (-not $IsWindows -or $Jobs -lt 1) { throw 'Windows und eine positive Anzahl paralleler Jobs werden benötigt.' }

function Invoke-Build([string]$Command, [string[]]$Arguments) {
    & $Command @Arguments
    if ($LASTEXITCODE) { throw "$Command fehlgeschlagen (Exitcode $LASTEXITCODE)." }
}

$root = Split-Path -Parent $PSScriptRoot
$qt = (Resolve-Path -LiteralPath $QtRoot).ProviderPath
$deps = (Resolve-Path -LiteralPath $Dependencies).ProviderPath.Replace('\', '/')
if ($env:VSCMD_ARG_TGT_ARCH -ne 'x64') {
    $locator = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
    $vs = & $locator -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
    if (-not $vs) { throw 'Visual Studio C++ für x64 fehlt.' }
    & "$vs\Common7\Tools\Launch-VsDevShell.ps1" -SkipAutomaticLocation -Arch amd64 -HostArch amd64 | Out-Null
}
$oldPath = $env:PATH
Push-Location -LiteralPath $root
try {
    $env:PATH = "$deps/bin;$qt/bin;$oldPath"
    $config = $Configuration.ToLowerInvariant()
    $triple = 'x86_64-unknown-windows-msvc'
    $output = "$root/.build/windows-$config"
    $products = "$root/.build/$triple/$config"
    $flags = @('--build-system', 'native', '-c', $config, '--triple', $triple, '-j', "$Jobs",
               '-Xcc', "-I$deps/include", '-Xcxx', "-I$deps/include", '-Xlinker', "-L$deps/lib")
    # SwiftPM bettet sonst auch in Release den vollständigen Quell- und SDK-Pfad ein.
    if ($Configuration -eq 'Release') { $flags += @('-debug-info-format', 'none') }
    Invoke-Build swift (@('build') + $flags)
    Copy-Item VERSION -Destination $products -Force
    $common = @('-G', 'Ninja', '-DCMAKE_CXX_COMPILER=cl', "-DCMAKE_BUILD_TYPE=$Configuration",
                '-DBUILD_TESTING=ON')
    Invoke-Build cmake (@('-S','linux/gui','-B',"$output/gui","-DCMAKE_PREFIX_PATH=$qt") + $common)
    Invoke-Build cmake (@('-S','windows/update','-DSAVAGE_WINDOWS_UPDATE_TESTING=OFF','-B',"$output/update","-DCMAKE_PREFIX_PATH=$deps",
        "-DOPENSSL_ROOT_DIR=$deps", "-DSAVAGE_WINDOWS_UPDATE_KEY=$UpdatePublicKey",
        "-DSAVAGE_WINDOWS_UPDATE_FEED=$UpdateFeed") + $common)
    foreach ($directory in "$output/gui", "$output/update") {
        Invoke-Build cmake @('--build', $directory, '--parallel', "$Jobs")
        Invoke-Build ctest @('--test-dir', $directory, '--output-on-failure', '--timeout', '60')
    }
    foreach ($name in 'savage-cli', 'savage-desktop-engine') {
        $exe = "$products/$name.exe"
        Invoke-Build mt.exe @('-nologo', '-manifest', "$PSScriptRoot/application.manifest", "-outputresource:$exe;#1")
    }
    Write-Host "Swift: $products"
    Write-Host "Qt: $output/gui/savage-mod-player.exe"
    Write-Host "Launcher: $output/update"
} finally {
    $env:PATH = $oldPath
    Pop-Location
}
