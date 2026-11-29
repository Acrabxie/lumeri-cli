#Requires -Version 5.1

& {
    $ErrorActionPreference = "Stop"
    Set-StrictMode -Version Latest
    $ProgressPreference = "SilentlyContinue"

    $packageName = "lumeri-video"
    $packageVersion = "1.0.1"
    $commandName = "luvi"
    $archiveUrl = "https://cli.lumeri.io/downloads/lumeri-video-1.0.1.tgz"
    $expectedSha256 = "079531e9ad927c5187ffa29631f5e4db7f50392c456b96dd13c6e257adea79fa"
    $nodeVersion = "v26.13.1"
    $nodeBuilds = @{
        AMD64 = @{
            Url = "https://nodejs.org/dist/v26.13.1/node-v26.13.1-win-x64.zip"
            Sha256 = "e2edda75bfb089654705cf65a13b58933bfd5f57148e8ebda916f58a2474f1f7"
        }
        ARM64 = @{
            Url = "https://nodejs.org/dist/v26.13.1/node-v26.13.1-win-arm64.zip"
            Sha256 = "181ebe431b90787113a9e4fc80d38ce86d37888a353a0386de44d2872e48cb97"
        }
    }

    if ($env:OS -ne "Windows_NT") {
        throw "This installer supports Windows only."
    }

    $architecture = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }
    $nodeBuild = if ($architecture) { $nodeBuilds[$architecture] } else { $null }
    if ($null -eq $nodeBuild) {
        throw "Lumeri Video CLI needs 64-bit Windows on an x64 or ARM64 processor; this computer reports '$architecture'."
    }

    $localAppData = [Environment]::GetFolderPath("LocalApplicationData")
    if ([string]::IsNullOrWhiteSpace($localAppData)) {
        throw "The local application data folder could not be resolved."
    }
    $installRoot = Join-Path $localAppData "Lumeri\cli"
    $nodeRoot = Join-Path $installRoot "node"
    $nodeDirectory = Join-Path $nodeRoot $nodeVersion
    $nodeExecutable = Join-Path $nodeDirectory "node.exe"
    $npmCli = Join-Path $nodeDirectory "node_modules\npm\bin\npm-cli.js"
    $packagePrefix = Join-Path $installRoot "lib"
    $packageDirectory = Join-Path $packagePrefix "node_modules\$packageName"
    $binDirectory = Join-Path $installRoot "bin"
    $launcherPath = Join-Path $binDirectory "$commandName.cmd"

    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

    function Save-VerifiedDownload([string]$Uri, [string]$Sha256, [string]$Destination, [string]$Label) {
        Invoke-WebRequest -UseBasicParsing -Uri $Uri -OutFile $Destination
        $actualSha256 = (Get-FileHash -LiteralPath $Destination -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($actualSha256 -cne $Sha256) {
            throw "The downloaded $Label failed SHA-256 verification."
        }
    }

    function Get-NodeVersion([string]$Path) {
        if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
            return ""
        }
        try {
            return (& $Path --version | Out-String).Trim()
        }
        catch {
            return ""
        }
    }

    function Remove-OwnedDirectory([string]$Path, [string]$Parent) {
        if ([string]::IsNullOrEmpty($Path) -or -not [IO.Directory]::Exists($Path)) {
            return
        }
        $resolvedPath = [IO.Path]::GetFullPath($Path)
        $parentPrefix = [IO.Path]::GetFullPath($Parent).TrimEnd("\") + "\"
        if (-not $resolvedPath.StartsWith($parentPrefix, [StringComparison]::OrdinalIgnoreCase)) {
            throw "Refusing to remove a directory outside $Parent."
        }
        [IO.Directory]::Delete($resolvedPath, $true)
    }

    $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
    $workingDirectory = $null
    $stagingDirectory = $null

    try {
        $workingDirectory = [IO.Directory]::CreateDirectory(
            (Join-Path $tempRoot ("lumeri-video-install-" + [Guid]::NewGuid().ToString("N")))
        ).FullName
        [void][IO.Directory]::CreateDirectory($nodeRoot)

        if ((Get-NodeVersion $nodeExecutable) -cne $nodeVersion) {
            Write-Output "Downloading Node.js $nodeVersion for Lumeri Video CLI..."
            $nodeArchivePath = Join-Path $workingDirectory "node.zip"
            Save-VerifiedDownload $nodeBuild.Url $nodeBuild.Sha256 $nodeArchivePath "Node.js archive"

            Remove-OwnedDirectory $nodeDirectory $nodeRoot
            $stagingDirectory = Join-Path $nodeRoot ("staging-" + [Guid]::NewGuid().ToString("N"))
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            [IO.Compression.ZipFile]::ExtractToDirectory($nodeArchivePath, $stagingDirectory)
            [IO.Directory]::Move(
                (Join-Path $stagingDirectory ([IO.Path]::GetFileNameWithoutExtension($nodeBuild.Url))),
                $nodeDirectory
            )
            if ((Get-NodeVersion $nodeExecutable) -cne $nodeVersion) {
                throw "The downloaded Node.js $nodeVersion could not be started."
            }
        }

        $archivePath = Join-Path $workingDirectory "$packageName-$packageVersion.tgz"
        Save-VerifiedDownload $archiveUrl $expectedSha256 $archivePath "Lumeri Video CLI archive"

        & $nodeExecutable $npmCli install --global --prefix $packagePrefix $archivePath --ignore-scripts --no-bin-links --no-audit --no-fund --no-update-notifier
        if ($LASTEXITCODE -ne 0) {
            throw "npm failed to install Lumeri Video CLI."
        }

        $installedManifest = Join-Path $packageDirectory "package.json"
        if (-not (Test-Path -LiteralPath $installedManifest -PathType Leaf)) {
            throw "The installed Lumeri Video CLI package could not be found."
        }
        $installedVersion = (Get-Content -LiteralPath $installedManifest -Raw | ConvertFrom-Json).version
        if ($installedVersion -cne $packageVersion) {
            throw "Expected Lumeri Video CLI $packageVersion but found $installedVersion."
        }

        [void][IO.Directory]::CreateDirectory($binDirectory)
        $launcher = @(
            "@ECHO off",
            "GOTO start",
            ":find_dp0",
            "SET dp0=%~dp0",
            "EXIT /b",
            ":start",
            "SETLOCAL",
            "CALL :find_dp0",
            "endLocal & goto #_undefined_# 2>NUL || title %COMSPEC% & `"%dp0%..\node\$nodeVersion\node.exe`" `"%dp0%..\lib\node_modules\$packageName\bin\$commandName.js`" %*",
            ""
        ) -join "`r`n"
        [IO.File]::WriteAllText($launcherPath, $launcher, [Text.Encoding]::ASCII)

        $reportedVersion = (& $launcherPath --version | Out-String).Trim()
        if ($LASTEXITCODE -ne 0 -or $reportedVersion -cne $packageVersion) {
            throw "The installed luvi command did not start correctly."
        }

        foreach ($earlierNodeDirectory in @(Get-ChildItem -LiteralPath $nodeRoot -Directory | Where-Object { $_.Name -cne $nodeVersion })) {
            try {
                Remove-OwnedDirectory $earlierNodeDirectory.FullName $nodeRoot
            }
            catch {
                Write-Output "An earlier Node.js copy at $($earlierNodeDirectory.FullName) is still in use; delete it after closing luvi."
            }
        }

        $normalizedBinDirectory = $binDirectory.TrimEnd("\")
        $environmentKey = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey("Environment")
        try {
            $userPath = [string]$environmentKey.GetValue("Path", "", [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
            $userPathEntries = @($userPath -split ";" | Where-Object { $_ -ne "" })
            $onUserPath = @($userPathEntries | Where-Object {
                [Environment]::ExpandEnvironmentVariables($_).TrimEnd("\") -ieq $normalizedBinDirectory
            }).Count -gt 0
            if (-not $onUserPath) {
                $environmentKey.SetValue("Path", (@($binDirectory) + $userPathEntries) -join ";", [Microsoft.Win32.RegistryValueKind]::ExpandString)
                [Environment]::SetEnvironmentVariable("LumeriCliInstallerRefresh", $null, "User")
            }
        }
        finally {
            $environmentKey.Close()
        }

        $sessionPathEntries = @($env:Path -split ";" | Where-Object { $_ -ne "" })
        if (@($sessionPathEntries | Where-Object { $_.TrimEnd("\") -ieq $normalizedBinDirectory }).Count -eq 0) {
            $env:Path = (@($binDirectory) + $sessionPathEntries) -join ";"
        }

        $machinePathEntries = @(([string][Environment]::GetEnvironmentVariable("Path", "Machine")) -split ";" |
            Where-Object { $_ -ne "" } |
            ForEach-Object { [Environment]::ExpandEnvironmentVariables($_).TrimEnd("\") })
        $otherCommands = @(Get-Command $commandName -All -CommandType Application, ExternalScript -ErrorAction SilentlyContinue |
            Where-Object { $_.Source -ne $launcherPath })
        foreach ($otherCommand in $otherCommands) {
            $otherDirectory = [IO.Path]::GetDirectoryName($otherCommand.Source).TrimEnd("\")
            if (@($machinePathEntries | Where-Object { $_ -ieq $otherDirectory }).Count -gt 0) {
                Write-Warning "New windows will run another luvi at $($otherCommand.Source) before this one, because its folder is on the system Path. Remove it (for an npm install: npm uninstall --global lumeri-video, or lumeri-cli for the combined package)."
            }
            else {
                Write-Output "An earlier luvi is still present at $($otherCommand.Source); it is no longer used and can be removed."
            }
        }

        Write-Output "Installed Lumeri Video CLI $packageVersion in $installRoot."
        Write-Output "Run 'luvi --help' to get started. Terminal windows that were already open need to be reopened before they find luvi."
    }
    finally {
        Remove-OwnedDirectory $stagingDirectory $nodeRoot
        Remove-OwnedDirectory $workingDirectory $tempRoot
    }
}
