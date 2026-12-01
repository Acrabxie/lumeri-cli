import assert from "node:assert/strict";
import fs from "node:fs";

const read = (relative) => fs.readFileSync(new URL(`../${relative}`, import.meta.url), "utf8");
const readme = read("README.md");
const workflow = read(".github/workflows/ci.yml");
const script = read("install/windows/install-video.ps1");
const videoPackage = JSON.parse(read("packages/lumeri-video/package.json"));

const windowsSection = readme.match(/### Windows \(PowerShell\)([\s\S]*?)### macOS and Linux/)?.[1] || "";
assert.ok(windowsSection, "README Windows install section is missing");
assert.doesNotMatch(windowsSection, /\bnpm\s+(?:i|install)\b/i);
assert.doesNotMatch(windowsSection, /\bcurl(?:\.exe)?\b/i);

const irm = "irm https://cli.lumeri.io/windows/install-video.ps1 | iex";
assert.equal(readme.split(irm).length - 1, 1, `${irm} must appear once in README`);
assert.equal((windowsSection.match(/\| iex/g) || []).length, 1);

assert.deepEqual(
  fs.readdirSync(new URL("../install/windows/", import.meta.url)).sort(),
  ["install-video.ps1"],
  "Lumeri Quanta CLI stays withdrawn: only the Video installer is shipped for Windows",
);
for (const [name, text] of [["README Windows section", windowsSection], ["CI workflow", workflow], ["install-video.ps1", script]]) {
  assert.doesNotMatch(text, /install-quanta|lumeri-quanta-1\.0\.1\.tgz/, `${name} must not reference the withdrawn Quanta installer`);
}

const node = {
  version: "v26.13.1",
  builds: {
    AMD64: {
      arch: "x64",
      url: "https://nodejs.org/dist/v26.13.1/node-v26.13.1-win-x64.zip",
      sha256: "e2edda75bfb089654705cf65a13b58933bfd5f57148e8ebda916f58a2474f1f7",
    },
    ARM64: {
      arch: "arm64",
      url: "https://nodejs.org/dist/v26.13.1/node-v26.13.1-win-arm64.zip",
      sha256: "181ebe431b90787113a9e4fc80d38ce86d37888a353a0386de44d2872e48cb97",
    },
  },
};
const archive = "https://cli.lumeri.io/downloads/lumeri-video-1.0.1.tgz";
const once = (needle) => assert.equal(script.split(needle).length - 1, 1, `install-video.ps1 must contain ${needle} exactly once`);

assert.match(script, /^#Requires -Version 5\.1\r?\n\r?\n& \{\r?\n/, "installer must support Windows PowerShell 5.1 and run in its own script block");
assert.match(script, /\r?\n\}\r?\n$/, "installer script block must close at the end of the file");
once('$packageName = "lumeri-video"');
once('$packageVersion = "1.0.1"');
once('$commandName = "luvi"');
once(`$archiveUrl = "${archive}"`);
once('$expectedSha256 = "079531e9ad927c5187ffa29631f5e4db7f50392c456b96dd13c6e257adea79fa"');
once(`$nodeVersion = "${node.version}"`);
for (const [architecture, build] of Object.entries(node.builds)) {
  assert.match(
    script,
    new RegExp(`${architecture} = @\\{\\r?\\n\\s+Arch = "${build.arch}"\\r?\\n\\s+Url = "${build.url.replaceAll(".", "\\.")}"\\r?\\n\\s+Sha256 = "${build.sha256}"\\r?\\n`),
    `${architecture} must pin ${build.url} to its official SHA-256`,
  );
  assert.ok(build.url.includes(`/${node.version}/node-${node.version}-win-`), `${architecture} build must match ${node.version}`);
}
const urls = [...script.matchAll(/https:\/\/[^"'\s]+/g)].map((match) => match[0]).sort();
assert.deepEqual(urls, [archive, node.builds.ARM64.url, node.builds.AMD64.url].sort(), "installer must download only its pinned official archives");

assert.match(script, /\$env:OS -ne "Windows_NT"/);
assert.match(script, /\$env:PROCESSOR_ARCHITEW6432/);
assert.match(script, /Get-FileHash -LiteralPath \$Destination -Algorithm SHA256/);
assert.match(script, /\$actualSha256 -cne \$Sha256/);
assert.match(script, /\$lumeriRoot = Join-Path \$localAppData "Lumeri"\r?\n\s+\$installRoot = Join-Path \$lumeriRoot "cli"/);
assert.match(script, /\$nodeDirectory = Join-Path \$nodeRoot \$nodeVersion/, "each Node.js version needs its own folder");
assert.match(script, /\$PSVersionTable\.PSVersion\.Major -lt 5 -or/, "irm | iex ignores #Requires, so the script must check its PowerShell version itself");
assert.match(script, /process\.version\+'-'\+process\.arch/, "a reused Node.js must report the pinned version and architecture");
assert.match(script, /\$npmVersion = \(& \$node \$npm --version \| Out-String\)\.Trim\(\)/, "a reused Node.js must have a working npm");
assert.match(script, /if \(-not \(Test-NodeRuntime \$nodeDirectory\)\)/, "a broken private Node.js must be replaced");
assert.match(script, /if \(-not \(Test-NodeRuntime \$stagedNodeDirectory\)\)/, "a downloaded Node.js must be checked before it replaces the current one");
assert.match(script, /\[IO\.FileShare\]::None/, "concurrent installations must be serialized");
assert.match(script, /\[IO\.FileAttributes\]::ReparsePoint/, "cleanup must not delete through links");
assert.match(script, /\$isolatedVariables = @\("NODE_OPTIONS", "NODE_PATH"\)/);
assert.match(script, /^\s+\[Net\.ServicePointManager\]::SecurityProtocol = \$originalSecurityProtocol\r?$/m, "the caller's TLS setting must be restored");
assert.match(script, /& \$nodeExecutable \$npmCli install --global --prefix \$packagePrefix \$archivePath --ignore-scripts --no-bin-links --no-audit --no-fund --no-update-notifier --offline=false --prefer-offline=false --dry-run=false/);
assert.equal(videoPackage.bin.luvi, "bin/luvi.js");
assert.ok(
  script.includes('`"%dp0%..\\node\\$nodeVersion\\node.exe`" `"%dp0%..\\lib\\node_modules\\$packageName\\bin\\$commandName.js`" %*'),
  "luvi.cmd must run the package entry with the private Node.js",
);
assert.match(script, /\[IO\.File\]::WriteAllText\(\$pendingLauncherPath, \$launcher, \[Text\.Encoding\]::ASCII\)/);
assert.match(script, /Publish-File \$pendingLauncherPath \$launcherPath/);
assert.match(script, /\[IO\.File\]::Replace\(\$Source, \$Destination, \[NullString\]::Value\)/, "an existing launcher must be replaced in one step");
assert.doesNotMatch(script, /\bMove-Item\b/, "Move-Item -Force deletes the target before the move can fail");
assert.match(script, /& \$launcherPath --version/);
assert.match(script, /GetValue\("Path", \$null, \[Microsoft\.Win32\.RegistryValueOptions\]::DoNotExpandEnvironmentNames\)/);
assert.match(script, /SetValue\("Path", \$newUserPath, \$pathKind\)/, "the user Path must keep its registry type");
assert.match(script, /\$pathKind = \[Microsoft\.Win32\.RegistryValueKind\]::String/);
assert.doesNotMatch(script, /SetEnvironmentVariable\("Path"/, "rewriting Path through .NET would turn REG_EXPAND_SZ into REG_SZ");
assert.match(script, /SetEnvironmentVariable\("LumeriCliInstallerRefresh", \[NullString\]::Value, "User"\)/, "PowerShell 7 turns $null into an empty registry value");
assert.ok(
  script.includes('@(@($binDirectory) + @(if ($userPath -ne "") { $userPath -split ";" | Where-Object { -not (Test-BinEntry $_) } }))'),
  "the luvi folder must move to the front of the user Path while every other entry stays as it was",
);
assert.ok(
  script.includes('$env:Path = (@($binDirectory) + @($env:Path -split ";" | Where-Object { $_ -ne "" -and -not (Test-BinEntry $_) })) -join ";"'),
  "the luvi folder must move to the front of this window's Path",
);
assert.match(script, /\$windowCommand = Get-Command \$commandName -ErrorAction SilentlyContinue \| Select-Object -First 1/, "the installer must check what typing luvi runs");
assert.ok(
  script.includes('$env:Path = (@([Environment]::GetEnvironmentVariable("Path", "Machine"), [Environment]::GetEnvironmentVariable("Path", "User")) | Where-Object { $_ }) -join ";"'),
  "new windows must be checked against the Path Windows builds for them",
);
assert.match(script, /\$newWindowCommand = Get-Command \$commandName -CommandType Application, ExternalScript -ErrorAction SilentlyContinue \| Select-Object -First 1/);
assert.doesNotMatch(script, /\)\[0\]/, "indexing an empty result fails under Set-StrictMode");
assert.match(script, /^\s+\$WarningPreference = "Continue"\r?$/m, "a caller's $WarningPreference must not turn cleanup warnings into errors");
assert.match(script, /PATHEXT does not include \.CMD/);
assert.ok(
  script.includes("foreach ($managedDirectory in @($lumeriRoot, $installRoot, $nodeRoot, $nodeDirectory, $packagePrefix, $binDirectory))"),
  "the installer must refuse to write through linked folders",
);
assert.equal(script.split("-TrustRoot").length - 1, 1, "only the system temporary folder may be trusted as a cleanup root");
assert.match(script, /\$ioError -isnot \[IO\.IOException\]/);
assert.match(script, /\(\$ioError\.HResult -band 0xFFFF\) -in 32, 33/, "only a sharing violation means another installation is running");
assert.match(script, /Get-CimInstance -ClassName Win32_Process -Filter "Name = 'node\.exe'"/, "32-bit PowerShell must still see a running 64-bit luvi");
assert.match(script, /Remove-OwnedDirectory \$workingDirectory \$tempRoot/);
assert.match(script, /\[IO\.Directory\]::Delete\(\$resolvedPath, \$true\)/);
assert.doesNotMatch(script, /\b(?:Invoke-Expression|iex|Start-Process|winget|choco|msiexec|Set-ExecutionPolicy|cmd\.exe|powershell\.exe|pwsh)\b/i);
assert.doesNotMatch(script, /^\s*exit\b/im, "an irm | iex installer must not close the caller's window");
assert.doesNotMatch(script, /[^\x00-\x7F]/, "installer must stay ASCII for Windows PowerShell 5.1");

const windowsJob = workflow.match(/\n  windows-irm-install:\r?\n([\s\S]*?)(?=\n  [a-z][\w-]*:\r?\n|$)/)?.[1] || "";
assert.match(windowsJob, /^\s+runs-on: windows-latest/);
assert.match(windowsJob, /Get-Content -Raw -LiteralPath install\/windows\/install-video\.ps1 \| Invoke-Expression/);
assert.match(windowsJob, /Where-Object \{ -not \(Test-Path -LiteralPath \(Join-Path \$_ "node\.exe"\)\) \}/, "Windows CI must hide every system Node.js");
assert.match(windowsJob, /\[Environment\]::GetEnvironmentVariable\("Path", "User"\)/, "Windows CI must resolve luvi from a fresh user Path");
for (const step of [
  "Re-run with an earlier luvi ahead of the installed one",
  "Repair a private Node.js whose npm is missing",
  "Report a PowerShell alias that shadows luvi",
  "Keep the previous launcher when replacing it fails",
  "Keep the installation and the caller's settings when npm fails",
  "Keep content behind a linked Node.js folder",
  "Refuse to install through a linked Lumeri folder",
  "Fail clearly when Windows cannot run .cmd files",
  "Run luvi from a new window's Path",
]) {
  assert.ok(windowsJob.includes(`- name: ${step}`), `Windows CI must keep the step: ${step}`);
}
assert.match(windowsJob, /Remove-Item -LiteralPath \$npmCli/);
assert.match(windowsJob, /- name: Restore the runner's user Path and remove test fixtures\r?\n\s+if: always\(\)/);
assert.match(windowsJob, /\$node\.Name -eq "Publish-File"/, "Windows CI must exercise the installer's own Publish-File");
assert.match(windowsJob, /New-Item -ItemType Junction -Path \$lumeriRoot/);
assert.match(windowsJob, /New-Item -ItemType Junction -Path \$link/);
assert.match(windowsJob, /\$WarningPreference = "Stop"/);
assert.equal((windowsJob.match(/node\.exe test\/[\w-]+\.mjs\r?\n\s+if \(\$LASTEXITCODE -ne 0\) \{ exit \$LASTEXITCODE \}/g) || []).length, 3);
const pinnedNodeReferences = [
  ...windowsJob.matchAll(/"(v\d+\.\d+\.\d+)\\node_modules\\npm\\bin\\npm-cli\.js"/g),
  ...windowsJob.matchAll(/\$_\.Name -ne "(v\d+\.\d+\.\d+)"/g),
].map((match) => match[1]);
assert.deepEqual(pinnedNodeReferences, [node.version, node.version], "Windows CI must exercise the installer's pinned Node.js folder");
const privateNodeJob = workflow.match(/\n  test-private-node:\r?\n([\s\S]*?)(?=\n  [a-z][\w-]*:\r?\n|$)/)?.[1] || "";
assert.match(privateNodeJob, new RegExp(`node-version: ${node.version.slice(1).replaceAll(".", "\\.")}\\r?\\n`), "CI must run the suite on the Node.js the installer ships");
assert.match(privateNodeJob, /npm test/);
assert.doesNotMatch(workflow, /Set-ExecutionPolicy/i);
process.stdout.write("✓ Windows Video installer is pinned, self-contained, scoped, and documented\n");
