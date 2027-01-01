#!/bin/bash
# One command: DEM, reference, pairs, export, then StaMPS (Octave).
# Finished steps are skipped on a re-run. Report: /work/run_report.csv
set -euo pipefail
: "${MASTER:?set MASTER}" "${SECONDARIES:?set SECONDARIES}"
W=${RUN_DIR:-/work}; IN=${SLC_DIR:-/inputs}
JOB=${JOB:-/entrypoint.sh}; STAMPS_RUN=${STAMPS_RUN:-/opt/stamps-run/run_stamps.sh}
REPORT=$W/run_report.csv
mkdir -p "$W/logs" "$W/failed"
[ -f "$REPORT" ] || echo "step,seconds,peak_memory_MB,work_disk_MB,status" > "$REPORT"

# move an unfinished folder out of the way, so the step starts clean
aside() { if [ -e "$1" ]; then mv "$1" "$W/failed/$(basename "$1").$(date +%s)"; fi; }

step() {
    local name=$1 t=$SECONDS status=ok peak=0 sampler
    shift
    echo "=== $name"
    echo 0 > "$W/logs/$name.mem"
    ( max=0
      while true; do
          now=$(cat /sys/fs/cgroup/memory.current 2>/dev/null || echo 0)
          if [ "$now" -gt "$max" ]; then max=$now; echo "$max" > "$W/logs/$name.mem"; fi
          sleep 5
      done ) &
    sampler=$!
    "$@" 2>&1 | tee "$W/logs/$name.log" || status=FAILED
    kill "$sampler" 2>/dev/null || true
    wait "$sampler" 2>/dev/null || true
    peak=$(( $(cat "$W/logs/$name.mem") / 1048576 ))
    echo "$name,$((SECONDS-t)),$peak,$(du -sm "$W" | cut -f1),$status" >> "$REPORT"
    [ "$status" = ok ] || { echo "FAILED at $name, see $W/logs/$name.log" >&2; exit 1; }
}

# fail early if any scene is missing
for d in $MASTER $SECONDARIES; do
    n=$(find "$IN" -type f -name "S1*_IW_SLC__*_${d}T*.zip" | wc -l)
    [ "$n" -eq 1 ] || { echo "need exactly 1 SLC zip for $d, found $n" >&2; exit 1; }
done

[ -f "$W/dem/dem_aoi.tif" ] || step dem "$JOB" prepare-dem

if [ ! -f "$W/reference/DONE" ] && ! compgen -G "$W/pairs/*/DONE.txt" > /dev/null; then
    aside "$W/reference"
    step reference "$JOB" split-reference "$MASTER"
    touch "$W/reference/DONE"
fi

for d in $SECONDARIES; do
    [ -f "$W/pairs/$d/DONE.txt" ] && { echo "skip pair $d"; continue; }
    aside "$W/pairs/$d"
    step "pair-$d" "$JOB" process-pair "$d"
    touch "$W/pairs/$d/DONE.txt"
done

if [ ! -f "$W/export.DONE" ]; then
    aside "$W/export"
    step export "$JOB" export
    touch "$W/export.DONE"
fi

if [ ! -f "$W/stamps/DONE" ]; then
    aside "$W/stamps"
    step stamps "$STAMPS_RUN" "$W/export/INSAR_$MASTER" "$W/stamps"
    touch "$W/stamps/DONE"
fi

total=$(awk -F, 'NR>1{s+=$2} END{printf "%.2f", s/3600}' "$REPORT")
echo "All done. Compute time: $total h (report: $REPORT)"
if [ -n "${PRICE_PER_HOUR:-}" ]; then
    awk -v h="$total" -v p="$PRICE_PER_HOUR" 'BEGIN{printf "Estimated compute cost: US$%.2f (excludes disk, storage, transfer)\n", h*p}'
fi
