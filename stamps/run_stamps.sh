#!/bin/bash
# usage: run_stamps.sh EXPORT_DIR (the INSAR_yyyymmdd folder) OUTPUT_DIR (new or empty)
set -eu -o pipefail
: "${STAMPS:=/opt/StaMPS}" "${SHIMS:=/opt/stamps-run/octave}"
HERE=$(dirname "$(readlink -f "$0")")
DATA=$(readlink -f "$1"); mkdir -p "$2"; cd "$2"
[ -z "$(ls -A .)" ] || { echo "output folder is not empty"; exit 2; }
export STAMPS SHIMS PATH="$HERE:$STAMPS/bin:$PATH"
MASTER=${DATA##*INSAR_}
mkdir logs

# each log keeps only its last 2 MB
oct() { timeout 3600 octave -qf --no-gui --path "$SHIMS" --eval "pkg load signal; addpath('$STAMPS/matlab'); warning('off','all'); $1" 2>&1 | tail -c 2000000 > "logs/$2.log"; }

mt_prep_snap "$MASTER" "$DATA" 0.4 2>&1 | tail -c 2000000 > logs/prep.log
[ -s PATCH_1/pscands.1.ij ] || { echo "FAILED: no candidate points, see logs/prep.log"; exit 1; }
oct "setparm('unwrap_gold_n_win',8)" setparm
for i in 1 2 3 4 5 6 7 8; do
  s=$SECONDS
  oct "stamps($i,$i); disp('STAGE_OK')" "stage$i" || true
  grep -q STAGE_OK "logs/stage$i.log" || { echo "FAILED at stage $i"; tail -20 "logs/stage$i.log"; exit 1; }
  echo "stage $i ok, $((SECONDS-s)) s"
done
oct "ps_plot('v-do',-1); ps_output" output || true
[ -s ps_mean_v.xy ] && [ -s ps_u-dm.1.xy ] || { echo "FAILED: ps_output, see logs/output.log"; exit 1; }
find . -name STAMPS.log -size +2M -exec truncate -s 2M {} +
echo "done: $(wc -l < ps_mean_v.xy) points"
