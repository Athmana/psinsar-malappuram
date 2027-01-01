# PS-InSAR Malappuram
One Docker image that processes Sentinel-1 data (SNAP, snap2stamps), then runs StaMPS with GNU Octave.
## Inputs (not in this repository)
Put these in one folder. Downloading is not included.
- Sentinel-1 IW SLC zips (track 165): the dates in malappuram.env
- orbits/ : .EOF files
- dem/ : .tif tiles
## Build
    docker build -t psinsar-single .
## Run (PowerShell)
    docker run --name psfull --memory 8g --cpus 2 --env-file malappuram.env -v D:\Malappuram_S1_track165\staged_t165:/inputs:ro -v D:\psinsar_single\work3:/work psinsar-single run_all
To resume: docker rm psfull, then run again.
## Outputs (in the work folder)
- stamps/ps_mean_v.xy : longitude, latitude, velocity (mm/year, line of sight)
- run_report.csv : time, peak memory and disk use per step
- logs/ : one log per step
## Status
- Export and StaMPS tested using previously processed pairs: 838 points.
- Full run on a laptop (2 CPUs, 8 GB): passed, 838 points, about 112 minutes, peak memory 4.0 GB. AWS run: not done.
- Velocities are noisy and not validated as ground movement.
