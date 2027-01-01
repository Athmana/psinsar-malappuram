# Runs the snap2stamps container for Malappuram (track 165, IW3), the same way as Kochi.
# Usage (PowerShell, in the folder holding this file):
#   Set-ExecutionPolicy -Scope Process Bypass
#   .\run_malappuram_processing.ps1 -Step build       # once: build the Docker image
#   .\run_malappuram_processing.ps1 -Step dem
#   .\run_malappuram_processing.ps1 -Step reference
#   .\run_malappuram_processing.ps1 -Step pairs       # slow: 13 secondaries, can be re-run
#   .\run_malappuram_processing.ps1 -Step export
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet("build", "dem", "reference", "pair", "pairs", "export")]
    [string]$Step,
    [string]$Date = ""
)
$ErrorActionPreference = "Stop"

# ---- folders (change if yours differ) --------------------------------------
$Root     = "D:\Malappuram_S1_track165"
$Inputs   = "$Root\staged_t165"     # slc, orbits, dem, manifests
$Work     = "$Root\work"            # all results go here
$BuildDir = "$Root\docker_build"    # Dockerfile, snap2stamps folder, auxdata ...
$Image    = "snap2stamps-malappuram"

# ---- Malappuram settings (these replace the Kochi defaults) ----------------
$Reference  = "20260324"
$Secondary  = @("20260111","20260123","20260204","20260216","20260228","20260312",
                "20260417","20260429","20260511","20260523","20260604","20260616","20260628")
# ---- resources: set to suit your laptop. CACHE must be smaller than JAVA_XMX
$Cpu = "4"; $JavaXmx = "8G"; $Cache = "5G"
$MinOutMb = "1"

$EnvArgs = @(
    "-e", "LONMIN=76.263313", "-e", "LATMIN=11.386138",
    "-e", "LONMAX=76.282539", "-e", "LATMAX=11.405658",
    "-e", "TRACK=165", "-e", "START=2026-01-01", "-e", "END=2026-06-29", "-e", "SAT=S1A",
    "-e", "IW_LIST=IW3", "-e", "POLARISATION=VV",
    "-e", "MASTER=$Reference",
    "-e", "CPU=$Cpu", "-e", "JAVA_XMX=$JavaXmx", "-e", "CACHE=$Cache",
    "-e", "MIN_OUT_MB=$MinOutMb"
)

function Invoke-Job([string[]]$JobArgs) {
    Write-Host ("[{0}] job: {1}" -f (Get-Date -Format HH:mm:ss), ($JobArgs -join " "))
    docker run --rm -v "${Inputs}:/inputs:ro" -v "${Work}:/work" @EnvArgs $Image @JobArgs
    if ($LASTEXITCODE -ne 0) { throw "FAILED: $($JobArgs -join ' ')" }
}

New-Item -ItemType Directory -Force $Work | Out-Null

switch ($Step) {
    "build" {
        $need = "Dockerfile","snap_varfile","project_topsar.conf.tmpl","render_config.py",
                "entrypoint.sh","snap2stamps","auxdata\ww15mgh_b.zip"
        $missing = $need | Where-Object { -not (Test-Path "$BuildDir\$_") }
        if ($missing) { throw "Missing in ${BuildDir}: $($missing -join ', ')" }
        if (-not (Test-Path "$BuildDir\snap2stamps\bin\topsar_step_1_splitting_master_multi_IW.py")) { throw "snap2stamps\bin is missing the topsar scripts" }
        if (-not (Test-Path "$BuildDir\snap2stamps\graphs\topsar_master_split_applyorbit.xml")) { throw "snap2stamps\graphs is missing the .xml graph files" }
        docker build -t $Image $BuildDir
        if ($LASTEXITCODE -ne 0) { throw "docker build failed" }
    }
    "dem"       { Invoke-Job @("prepare-dem") }
    "reference" { Invoke-Job @("split-reference", $Reference) }
    "pair" {
        if (-not $Date) { throw "Give a date, e.g. -Step pair -Date 20260312" }
        if ($Secondary -notcontains $Date) { throw "$Date is not one of the 13 secondary dates" }
        Invoke-Job @("process-pair", $Date)
    }
    "pairs" {
        foreach ($d in $Secondary) {
            $mark = "$Work\pairs\$d\DONE.txt"
            if (Test-Path $mark) { Write-Host "skip $d (already done)"; continue }
            Invoke-Job @("process-pair", $d)
            New-Item -ItemType File -Force $mark | Out-Null
        }
        Write-Host "All pairs finished."
    }
    "export" { Invoke-Job @("export") }
}
Write-Host "Step '$Step' finished."
