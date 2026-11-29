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
      url: "https://nodejs.org/dist/v26.13.1/node-v26.13.1-win-x64.zip",
      sha256: "e2edda75bfb089654705cf65a13b58933bfd5f57148e8ebda916f58a2474f1f7",
    },
    ARM64: {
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
    new RegExp(`${architecture} = @\\{\\r?\\n\\s+Url = "${build.url.replaceAll(".", "\\.")}"\\r?\\n\\s+Sha256 = "${build.sha256}"\\r?\\n`),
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
assert.match(script, /Join-Path \$localAppData "Lumeri\\cli"/);
assert.match(script, /\$nodeDirectory = Join-Path \$nodeRoot \$nodeVersion/, "each Node.js version needs its own folder so upgrades work while luvi runs");
assert.match(script, /& \$nodeExecutable \$npmCli install --global --prefix \$packagePrefix \$archivePath --ignore-scripts --no-bin-links --no-audit --no-fund --no-update-notifier/);
assert.equal(videoPackage.bin.luvi, "bin/luvi.js");
assert.ok(
  script.includes('`"%dp0%..\\node\\$nodeVersion\\node.exe`" `"%dp0%..\\lib\\node_modules\\$packageName\\bin\\$commandName.js`" %*'),
  "luvi.cmd must run the package entry with the private Node.js",
);
assert.match(script, /\[IO\.File\]::WriteAllText\(\$launcherPath, \$launcher, \[Text\.Encoding\]::ASCII\)/);
assert.match(script, /& \$launcherPath --version/);
assert.match(script, /GetValue\("Path", "", \[Microsoft\.Win32\.RegistryValueOptions\]::DoNotExpandEnvironmentNames\)/);
assert.match(script, /SetValue\("Path", .+\[Microsoft\.Win32\.RegistryValueKind\]::ExpandString\)/);
assert.doesNotMatch(script, /SetEnvironmentVariable\("Path"/, "rewriting Path through .NET would turn REG_EXPAND_SZ into REG_SZ");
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
assert.doesNotMatch(workflow, /Set-ExecutionPolicy/i);
process.stdout.write("✓ Windows Video installer is pinned, self-contained, scoped, and documented\n");
