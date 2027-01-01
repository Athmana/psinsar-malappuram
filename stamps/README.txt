Unattended StaMPS with GNU Octave (PS, single patch)

Build:  docker build -t stamps-octave .
Run:    docker run --rm --log-opt max-size=10m --log-opt max-file=3 \
          -v /path/to/INSAR_20260324:/data/INSAR_20260324:ro -v /path/to/empty_folder:/out \
          stamps-octave

Tested: run_stamps.sh directly on Ubuntu 24.04 with Octave 8.4.0.
Not tested: building or running the Docker image.
Changed setting: unwrap_gold_n_win = 8 (default 32), because the study area is small.
Results have not been compared with MATLAB.
