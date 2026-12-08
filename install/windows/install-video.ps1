#Requires -Version 5.1

& {
    $ErrorActionPreference = "Stop"
    Set-StrictMode -Version Latest
    $ProgressPreference = "SilentlyContinue"
    $WarningPreference = "Continue"

    if ($PSVersionTable.PSVersion.Major -lt 5 -or ($PSVersionTable.PSVersion.Major -eq 5 -and $PSVersionTable.PSVersion.Minor -lt 1)) {
        throw "Lumeri Video CLI needs Windows PowerShell 5.1 or newer."
    }

    $packageName = "lumeri-video"
    $packageVersion = "1.0.1"
    $commandName = "luvi"
    $archiveUrl = "https://cli.lumeri.io/downloads/lumeri-video-1.0.1.tgz"
    $expectedSha256 = "079531e9ad927c5187ffa29631f5e4db7f50392c456b96dd13c6e257adea79fa"
    $nodeVersion = "v26.13.1"
    $nodeBuilds = @{
        AMD64 = @{
            Arch = "x64"
            Url = "https://nodejs.org/dist/v26.13.1/node-v26.13.1-win-x64.zip"
            Sha256 = "e2edda75bfb089654705cf65a13b58933bfd5f57148e8ebda916f58a2474f1f7"
        }
        ARM64 = @{
            Arch = "arm64"
            Url = "https://nodejs.org/dist/v26.13.1/node-v26.13.1-win-arm64.zip"
            Sha256 = "181ebe431b90787113a9e4fc80d38ce86d37888a353a0386de44d2872e48cb97"
        }
    }

    if ($env:OS -ne "Windows_NT") {
        throw "This installer supports Windows only."
    }

    if (@(([string]$env:PATHEXT) -split ";" | Where-Object { $_.Trim() -ieq ".CMD" }).Count -eq 0) {
        throw "PATHEXT does not include .CMD, so Windows cannot run luvi.cmd. Add .CMD back to PATHEXT, then run the installer again."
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
    $lumeriRoot = Join-Path $localAppData "Lumeri"
    $installRoot = Join-Path $lumeriRoot "cli"
    $nodeRoot = Join-Path $installRoot "node"
    $nodeDirectory = Join-Path $nodeRoot $nodeVersion
    $nodeExecutable = Join-Path $nodeDirectory "node.exe"
    $npmCli = Join-Path $nodeDirectory "node_modules\npm\bin\npm-cli.js"
    $packagePrefix = Join-Path $installRoot "lib"
    $packageDirectory = Join-Path $packagePrefix "node_modules\$packageName"
    $binDirectory = Join-Path $installRoot "bin"
    $launcherPath = Join-Path $binDirectory "$commandName.cmd"
    $lockPath = Join-Path $installRoot "install.lock"

    function Save-VerifiedDownload([string]$Uri, [string]$Sha256, [string]$Destination, [string]$Label) {
        Invoke-WebRequest -UseBasicParsing -Uri $Uri -OutFile $Destination
        $actualSha256 = (Get-FileHash -LiteralPath $Destination -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($actualSha256 -cne $Sha256) {
            throw "The downloaded $Label failed SHA-256 verification."
        }
    }

    function Test-NodeRuntime([string]$Directory) {
        $node = Join-Path $Directory "node.exe"
        $npm = Join-Path $Directory "node_modules\npm\bin\npm-cli.js"
        if (-not (Test-Path -LiteralPath $node -PathType Leaf) -or -not (Test-Path -LiteralPath $npm -PathType Leaf)) {
            return $false
        }
        try {
            $identity = (& $node -p "process.version+'-'+process.arch" | Out-String).Trim()
            if ($LASTEXITCODE -ne 0 -or $identity -cne "$nodeVersion-$($nodeBuild.Arch)") {
                return $false
            }
            $npmVersion = (& $node $npm --version | Out-String).Trim()
            return ($LASTEXITCODE -eq 0 -and $npmVersion -match '^\d+\.\d+\.\d+$')
        }
        catch {
            return $false
        }
    }

    function Test-LinkedDirectory([string]$Path) {
        return [IO.Directory]::Exists($Path) -and ([IO.File]::GetAttributes($Path) -band [IO.FileAttributes]::ReparsePoint) -ne 0
    }

    function Remove-OwnedDirectory([string]$Path, [string]$Root, [switch]$TrustRoot) {
        if ([string]::IsNullOrEmpty($Path) -or -not [IO.Directory]::Exists($Path)) {
            return
        }
        $resolvedPath = [IO.Path]::GetFullPath($Path).TrimEnd("\")
        $resolvedRoot = [IO.Path]::GetFullPath($Root).TrimEnd("\")
        if (-not $resolvedPath.StartsWith($resolvedRoot + "\", [StringComparison]::OrdinalIgnoreCase)) {
            throw "Refusing to remove $Path because it is outside $Root."
        }
        $cursor = $resolvedPath
        while ($cursor.Length -gt $resolvedRoot.Length -or ($cursor.Length -eq $resolvedRoot.Length -and -not $TrustRoot)) {
            if (Test-LinkedDirectory $cursor) {
                throw "Refusing to remove $Path because $cursor is a link."
            }
            if ($cursor.Length -eq $resolvedRoot.Length) {
                break
            }
            $cursor = [IO.Path]::GetDirectoryName($cursor)
        }
        [IO.Directory]::Delete($resolvedPath, $true)
    }

    function Publish-File([string]$Source, [string]$Destination) {
        if ([IO.File]::Exists($Destination)) {
            [IO.File]::Replace($Source, $Destination, [NullString]::Value)
        }
        else {
            [IO.File]::Move($Source, $Destination)
        }
    }

    function Test-BinEntry([string]$Entry) {
        return [Environment]::ExpandEnvironmentVariables($Entry).Trim().Trim('"').TrimEnd("\") -ieq $binDirectory.TrimEnd("\")
    }

    $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
    $workingDirectory = $null
    $stagingDirectory = $null
    $retiredNodeDirectory = $null
    $installLock = $null
    $originalSecurityProtocol = [Net.ServicePointManager]::SecurityProtocol
    $isolatedVariables = @("NODE_OPTIONS", "NODE_PATH")
    $savedVariables = @{}
    foreach ($name in $isolatedVariables) {
        $savedVariables[$name] = [Environment]::GetEnvironmentVariable($name, "Process")
    }

    try {
        if ([int]$originalSecurityProtocol -ne 0 -and ($originalSecurityProtocol -band [Net.SecurityProtocolType]::Tls12) -eq 0) {
            [Net.ServicePointManager]::SecurityProtocol = $originalSecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        }
        foreach ($name in $isolatedVariables) {
            Remove-Item -LiteralPath "Env:$name" -ErrorAction SilentlyContinue
        }

        foreach ($managedDirectory in @($lumeriRoot, $installRoot, $nodeRoot, $nodeDirectory, $packagePrefix, $binDirectory)) {
            if (Test-LinkedDirectory $managedDirectory) {
                throw "$managedDirectory is a link to another folder. Lumeri Video CLI does not install through links; replace it with a normal folder, then run the installer again."
            }
        }
        [void][IO.Directory]::CreateDirectory($nodeRoot)
        try {
            $installLock = [IO.File]::Open($lockPath, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
        }
        catch {
            $ioError = $_.Exception
            while ($null -ne $ioError -and $ioError -isnot [IO.IOException]) {
                $ioError = $ioError.InnerException
            }
            if ($null -ne $ioError -and ($ioError.HResult -band 0xFFFF) -in 32, 33) {
                throw "Another Lumeri Video CLI installation is running. Wait for it to finish, then run the installer again."
            }
            throw
        }

        $nodeProcesses = $null
        try {
            $nodeProcesses = @(Get-CimInstance -ClassName Win32_Process -Filter "Name = 'node.exe'" | ForEach-Object {
                [pscustomobject]@{ Id = $_.ProcessId; Path = $_.ExecutablePath }
            })
        }
        catch {
            $nodeProcesses = @(Get-Process -Name node -ErrorAction SilentlyContinue | ForEach-Object {
                $processPath = $null
                try { $processPath = $_.Path } catch { }
                [pscustomobject]@{ Id = $_.Id; Path = $processPath }
            })
        }
        $privateNodeProcess = $nodeProcesses | Where-Object {
            $_.Path -and $_.Path.StartsWith($nodeRoot + "\", [StringComparison]::OrdinalIgnoreCase)
        } | Select-Object -First 1
        if ($null -ne $privateNodeProcess) {
            throw "The private Node.js of Lumeri Video CLI is in use by process $($privateNodeProcess.Id) ($($privateNodeProcess.Path)), usually a running luvi. Close it, then run the installer again."
        }

        $workingDirectory = [IO.Directory]::CreateDirectory(
            (Join-Path $tempRoot ("lumeri-video-install-" + [Guid]::NewGuid().ToString("N")))
        ).FullName

        if (-not (Test-NodeRuntime $nodeDirectory)) {
            Write-Output "Downloading Node.js $nodeVersion ($($nodeBuild.Arch)) for Lumeri Video CLI..."
            $nodeArchivePath = Join-Path $workingDirectory "node.zip"
            Save-VerifiedDownload $nodeBuild.Url $nodeBuild.Sha256 $nodeArchivePath "Node.js archive"

            $stagingDirectory = Join-Path $nodeRoot ("staging-" + [Guid]::NewGuid().ToString("N"))
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            [IO.Compression.ZipFile]::ExtractToDirectory($nodeArchivePath, $stagingDirectory)
            $stagedNodeDirectory = Join-Path $stagingDirectory ([IO.Path]::GetFileNameWithoutExtension($nodeBuild.Url))
            if (-not (Test-NodeRuntime $stagedNodeDirectory)) {
                throw "The downloaded Node.js $nodeVersion could not be started."
            }

            if ([IO.Directory]::Exists($nodeDirectory)) {
                $retiredNodeDirectory = Join-Path $nodeRoot ("retired-" + [Guid]::NewGuid().ToString("N"))
                try {
                    [IO.Directory]::Move($nodeDirectory, $retiredNodeDirectory)
                }
                catch {
                    $retiredNodeDirectory = $null
                    throw "The private Node.js in $nodeDirectory could not be replaced: $($_.Exception.Message) If luvi is running, close it, then run the installer again."
                }
            }
            [IO.Directory]::Move($stagedNodeDirectory, $nodeDirectory)
        }

        $archivePath = Join-Path $workingDirectory "$packageName-$packageVersion.tgz"
        Save-VerifiedDownload $archiveUrl $expectedSha256 $archivePath "Lumeri Video CLI archive"

        & $nodeExecutable $npmCli install --global --prefix $packagePrefix $archivePath --ignore-scripts --no-bin-links --no-audit --no-fund --no-update-notifier --offline=false --prefer-offline=false --dry-run=false
        if ($LASTEXITCODE -ne 0) {
            throw "npm could not install Lumeri Video CLI (exit code $LASTEXITCODE). npm downloads the package's dependencies from the npm registry: check the network connection and any registry, proxy or certificate settings in %USERPROFILE%\.npmrc or npm_config_* environment variables, then run the installer again."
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
        $pendingLauncherPath = "$launcherPath.new"
        [IO.File]::WriteAllText($pendingLauncherPath, $launcher, [Text.Encoding]::ASCII)
        try {
            Publish-File $pendingLauncherPath $launcherPath
        }
        catch {
            $replaceError = $_.Exception.Message
            try { [IO.File]::Delete($pendingLauncherPath) } catch { }
            throw "The luvi launcher at $launcherPath could not be updated ($replaceError); the previous launcher was left in place. Close any program using it, then run the installer again."
        }

        $reportedVersion = (& $launcherPath --version | Out-String).Trim()
        if ($LASTEXITCODE -ne 0 -or $reportedVersion -cne $packageVersion) {
            throw "The installed luvi command did not start correctly."
        }

        foreach ($earlierDirectory in @(Get-ChildItem -LiteralPath $nodeRoot -Directory -Force | Where-Object {
            ($_.Name -match '^v\d+\.\d+\.\d+$' -and $_.Name -cne $nodeVersion) -or $_.Name -match '^(staging|retired)-[0-9a-f]{32}$'
        })) {
            try {
                Remove-OwnedDirectory $earlierDirectory.FullName $lumeriRoot
            }
            catch {
                Write-Warning "Could not remove the earlier Node.js folder $($earlierDirectory.FullName). $($_.Exception.Message)"
            }
        }

        $environmentKey = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey("Environment")
        try {
            $rawUserPath = $environmentKey.GetValue("Path", $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
            $userPath = [string]$rawUserPath
            $pathKind = [Microsoft.Win32.RegistryValueKind]::ExpandString
            if ($null -ne $rawUserPath -and $environmentKey.GetValueKind("Path") -eq [Microsoft.Win32.RegistryValueKind]::String) {
                $pathKind = [Microsoft.Win32.RegistryValueKind]::String
            }
            $userPathEntries = @(@($binDirectory) + @(if ($userPath -ne "") { $userPath -split ";" | Where-Object { -not (Test-BinEntry $_) } }))
            $newUserPath = $userPathEntries -join ";"
            if ($newUserPath -cne $userPath) {
                $environmentKey.SetValue("Path", $newUserPath, $pathKind)
                [Environment]::SetEnvironmentVariable("LumeriCliInstallerRefresh", [NullString]::Value, "User")
            }
        }
        finally {
            $environmentKey.Close()
        }
        $env:Path = (@($binDirectory) + @($env:Path -split ";" | Where-Object { $_ -ne "" -and -not (Test-BinEntry $_) })) -join ";"

        $problems = @()
        $windowCommand = Get-Command $commandName -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($null -eq $windowCommand) {
            $problems += "This window does not find luvi."
        }
        elseif ($windowCommand.CommandType -in "Alias", "Function", "Filter", "Cmdlet") {
            $problems += "In this window, luvi is the PowerShell $($windowCommand.CommandType.ToString().ToLowerInvariant()) $($windowCommand.Name) ($($windowCommand.Definition)). Remove it from your PowerShell profile."
        }
        elseif ($windowCommand.Source -ine $launcherPath) {
            $problems += "In this window, luvi runs $($windowCommand.Source)."
        }
        $windowPath = $env:Path
        try {
            $env:Path = (@([Environment]::GetEnvironmentVariable("Path", "Machine"), [Environment]::GetEnvironmentVariable("Path", "User")) | Where-Object { $_ }) -join ";"
            $newWindowCommand = Get-Command $commandName -CommandType Application, ExternalScript -ErrorAction SilentlyContinue | Select-Object -First 1
        }
        finally {
            $env:Path = $windowPath
        }
        if ($null -eq $newWindowCommand) {
            $problems += "New windows will not find luvi."
        }
        elseif ($newWindowCommand.Source -ine $launcherPath) {
            $problems += "New windows will run $($newWindowCommand.Source), because its folder comes earlier on the system Path. Remove that copy (for an npm install: npm uninstall --global lumeri-video, or lumeri-cli for the combined package)."
        }

        if ($problems.Count -eq 0) {
            foreach ($otherCommand in @(Get-Command $commandName -All -CommandType Application, ExternalScript -ErrorAction SilentlyContinue | Where-Object { $_.Source -ine $launcherPath })) {
                Write-Output "An earlier luvi is still present at $($otherCommand.Source); it is no longer used and can be removed."
            }
            Write-Output "Installed Lumeri Video CLI $packageVersion in $installRoot."
            Write-Output "Run 'luvi --help' to get started. Terminal windows that were already open need to be reopened before they find luvi."
        }
        else {
            foreach ($problem in $problems) {
                Write-Warning $problem
            }
            Write-Output "Installed Lumeri Video CLI $packageVersion in $installRoot, but typing luvi does not start it yet (see the warnings above)."
            Write-Output "Until that is fixed, start it with: & `"$launcherPath`""
        }
    }
    finally {
        try {
            if ($null -ne $retiredNodeDirectory -and [IO.Directory]::Exists($retiredNodeDirectory) -and -not [IO.Directory]::Exists($nodeDirectory)) {
                try {
                    [IO.Directory]::Move($retiredNodeDirectory, $nodeDirectory)
                }
                catch {
                    Write-Warning "Could not restore the previous Node.js folder from $retiredNodeDirectory. $($_.Exception.Message)"
                }
            }
            try {
                Remove-OwnedDirectory $stagingDirectory $lumeriRoot
            }
            catch {
                Write-Warning "Could not remove the temporary folder $stagingDirectory. $($_.Exception.Message)"
            }
            try {
                Remove-OwnedDirectory $workingDirectory $tempRoot -TrustRoot
            }
            catch {
                Write-Warning "Could not remove the temporary folder $workingDirectory. $($_.Exception.Message)"
            }
        }
        finally {
            try {
                foreach ($name in $isolatedVariables) {
                    if ($null -eq $savedVariables[$name]) {
                        Remove-Item -LiteralPath "Env:$name" -ErrorAction SilentlyContinue
                    }
                    else {
                        Set-Item -LiteralPath "Env:$name" -Value $savedVariables[$name]
                    }
                }
            }
            finally {
                [Net.ServicePointManager]::SecurityProtocol = $originalSecurityProtocol
                if ($null -ne $installLock) {
                    $installLock.Dispose()
                }
            }
        }
    }
}
