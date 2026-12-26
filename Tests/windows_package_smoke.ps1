[CmdletBinding()]
param([Parameter(Mandatory)][string]$BundleDirectory)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ($env:OS -ne 'Windows_NT') { throw 'Dieser Pakettest benötigt Windows.' }
$bundle = (Resolve-Path -LiteralPath $BundleDirectory).ProviderPath
$work = Join-Path ([IO.Path]::GetTempPath()) ('savage-windows-smoke-' + [Guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($work)
try {
    foreach ($test in @(
        @{ Name = 'savage-cli.exe'; Arguments = '--help'; Output = 'savage-cli' },
        @{ Name = 'savage-mod-player.exe'; Arguments = '--update-self-test'; Output = '' }
    )) {
        $info = [Diagnostics.ProcessStartInfo]::new()
        $info.FileName = Join-Path $bundle $test.Name
        $info.Arguments = $test.Arguments
        $info.WorkingDirectory = $work
        $info.UseShellExecute = $false
        $info.CreateNoWindow = $true
        $info.RedirectStandardOutput = $true
        $info.RedirectStandardError = $true
        $system = [Environment]::GetFolderPath([Environment+SpecialFolder]::System)
        $windows = [Environment]::GetFolderPath([Environment+SpecialFolder]::Windows)
        $info.EnvironmentVariables['PATH'] = "$system;$windows"
        foreach ($variable in 'QT_PLUGIN_PATH', 'QT_QPA_PLATFORM_PLUGIN_PATH', 'QT_QPA_PLATFORM',
                              'QT_QUICK_CONTROLS_STYLE', 'QT_QUICK_CONTROLS_CONF',
                              'QML2_IMPORT_PATH', 'QML_IMPORT_PATH') {
            $info.EnvironmentVariables.Remove($variable)
        }
        $info.EnvironmentVariables['SAVAGE_DESKTOP_DATA'] = Join-Path $work 'profile'
        $process = [Diagnostics.Process]::Start($info)
        try {
            $stdout = $process.StandardOutput.ReadToEndAsync()
            $stderr = $process.StandardError.ReadToEndAsync()
            if (-not $process.WaitForExit(35000)) {
                $process.Kill()
                $process.WaitForExit()
                throw "$($test.Name) hat das Zeitlimit überschritten."
            }
            if ($process.ExitCode -ne 0) {
                throw "$($test.Name) fehlgeschlagen (Exitcode $($process.ExitCode))`n$($stderr.Result)"
            }
            if ($test.Output -and -not $stdout.Result.Contains($test.Output)) {
                throw "$($test.Name) lieferte nicht die erwartete Konsolenausgabe."
            }
        } finally {
            $process.Dispose()
        }
    }
    Write-Output 'Pakettest bestanden: CLI und Selbstprüfung starten mit isoliertem Profil.'
} finally {
    Remove-Item -LiteralPath $work -Recurse -Force
}
