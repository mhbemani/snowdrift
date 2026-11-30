# Builds Snowdrift on the test laptop. Everything stays in F:\snowdrift (toolchain, Cargo cache, build output);
# PATH is changed for this PowerShell process only.
$ErrorActionPreference = 'Stop'
$env:PATH = "F:\snowdrift\rust\bin;$env:PATH"
$env:CARGO_HOME = 'F:\snowdrift\cargo-home'
$env:CARGO_TARGET_DIR = 'F:\snowdrift\target'
Set-Location 'F:\snowdrift\src'
cargo build --release
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
