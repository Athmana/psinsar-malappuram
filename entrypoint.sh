#!/bin/bash
# Entrypoint for the snap2stamps container.
#
# Jobs (first argument):
#   prepare-dem                  merge the staged DEM tiles into one GeoTIFF over the AOI
#   split-reference <YYYYMMDD>   split the reference (master) scene, apply orbit
#   process-pair <YYYYMMDD>      split one secondary, coregister, make interferogram
#   export                       gather all finished pairs into the StaMPS export
#   show-config                  print the generated project.conf and exit
#   shell                        open a bash shell in the container
#   (anything else is run as a normal command, e.g.  gpt -h)
#
# Folders (mount these with docker run -v):
#   /inputs   staged data, read-only. SLC zips are found anywhere below
#             $SLC_DIR (default /inputs) by their date in the file name.
#   /work     all results:
#               /work/reference/         project folder of the reference job
#               /work/pairs/<date>/      one project folder per secondary
#               /work/export/            StaMPS export
#
# Settings (environment variables; defaults are in render_config.py):
#   CPU          threads for gpt                      (default 4)
#   CACHE        gpt tile cache, must be below heap   (default 3G)
#   JAVA_XMX     Java heap for gpt, e.g. 12G          (default: SNAP's 5G)
#   MIN_OUT_MB   a step output smaller than this is treated as a failure
#                (default 100; this is a sanity threshold, not a measured limit)
#   EGM96_FILE   path of ww15mgh_b.zip (default /opt/auxdata/ww15mgh_b.zip;
#                /inputs/auxdata/egm96/ww15mgh_b.zip is also tried)
#   RUN_DIR, SLC_DIR, LONMIN/LATMIN/LONMAX/LATMAX, POLARISATION ...
set -euo pipefail

SCRIPTS=/opt/snap2stamps/bin
: "${RUN_DIR:=/work}"
: "${SLC_DIR:=/inputs}"
: "${ORBIT_DIR:=/inputs/orbits}"
: "${DEM_DIR:=/inputs/dem}"
: "${SNAP_USER_DIR:=/root/.snap}"
: "${MIN_OUT_MB:=100}"
: "${EGM96_FILE:=/opt/auxdata/ww15mgh_b.zip}"
# Kochi lies in sub-swath IW3. Use IW_LIST=IW1,IW2,IW3 to let step 1 try all three.
: "${IW_LIST:=IW3}"
export IW_LIST

log() { echo "[$(date -u +%H:%M:%S)] $*"; }
die() { echo "ERROR: $*" >&2; exit 1; }

# --- Java heap for gpt (SNAP reads it from gpt.vmoptions) -------------------
if [ -n "${JAVA_XMX:-}" ]; then
    VMOPT=/opt/snap/bin/gpt.vmoptions
    if grep -q '^-Xmx' "$VMOPT" 2>/dev/null; then
        sed -i "s/^-Xmx.*/-Xmx${JAVA_XMX}/" "$VMOPT"
    else
        echo "-Xmx${JAVA_XMX}" >> "$VMOPT"
    fi
fi

# --- helpers ---------------------------------------------------------------

# Make a project folder: private copy of the graphs (the scripts write into
# them) and a project.conf built from the template and the environment.
prepare_project() {
    local proj="$1"
    export PROJECTFOLDER="$proj"
    export GRAPHSFOLDER="$proj/graphs"
    mkdir -p "$proj" "$GRAPHSFOLDER"
    cp --update=none /opt/snap2stamps/graphs/*.xml "$GRAPHSFOLDER"/
    python3 /opt/render_config.py /opt/project_topsar.conf.tmpl "$proj/project.conf"
}

# Find the one SLC zip for a date, anywhere below $SLC_DIR.
find_slc() {
    local d="$1"
    local found=()
    mapfile -t found < <(find "$SLC_DIR" -type f -name "S1*_IW_SLC__*_${d}T*.zip" 2>/dev/null | sort)
    [ "${#found[@]}" -eq 1 ] || die "expected exactly 1 SLC zip for $d under $SLC_DIR, found ${#found[@]}"
    echo "${found[0]}"
}

# The snap2stamps scripts do not return an error when gpt fails, so every
# job checks that its output really exists.
need_files() {
    compgen -G "$1" > /dev/null || die "$2 was not produced (looked for $1)"
}

# Stronger check for SNAP products. A failed gpt run leaves an empty shell:
# a .dim header and a .data folder of a few MB. This requires, for every .dim
# matching the pattern, a .data folder with at least one .img file and a total
# size of at least MIN_OUT_MB. Usage: need_data "<glob of .dim files>" "<label>"
need_data() {
    local pattern="$1" label="$2" dim data kb
    local minkb=$(( MIN_OUT_MB * 1024 ))
    compgen -G "$pattern" > /dev/null || die "$label was not produced (looked for $pattern)"
    for dim in $pattern; do
        data="${dim%.dim}.data"
        [ -d "$data" ] || die "$label: folder $data is missing"
        compgen -G "$data/*.img" > /dev/null || die "$label: no .img files in $data"
        kb="$(du -sLk "$data" | cut -f1)"
        [ "$kb" -ge "$minkb" ] || die "$label: $data holds only $((kb / 1024)) MB, expected at least ${MIN_OUT_MB} MB (SNAP probably failed)"
    done
}

# SNAP needs the EGM96 geoid file ww15mgh_b.zip. If it is missing, SNAP tries to
# download it from step.esa.int, which is not always reachable (the run then fails
# with "Unable to download ... egm96/ to null"). So the file must be provided:
# either already mounted at the SNAP folder, or baked into the image, or staged.
link_egm96() {
    local dest="$SNAP_USER_DIR/auxdata/dem/egm96/ww15mgh_b.zip"
    local src="" c
    if [ ! -f "$dest" ]; then
        for c in "$EGM96_FILE" /inputs/auxdata/egm96/ww15mgh_b.zip; do
            if [ -f "$c" ]; then src="$c"; break; fi
        done
        [ -n "$src" ] || die "EGM96 file ww15mgh_b.zip not found (looked at $dest, $EGM96_FILE, /inputs/auxdata/egm96/). Provide it; SNAP cannot always download it."
        mkdir -p "$(dirname "$dest")"
        cp "$src" "$dest"
    fi
    python3 -c "import sys, zipfile; z = zipfile.ZipFile(sys.argv[1]); sys.exit(1 if z.testzip() else 0)" "$dest" \
        || die "EGM96 file $dest is not a valid zip (maybe an error page was saved)"
    log "EGM96 file in place: $dest"
}

# Put the staged orbit files where SNAP looks for them, so Apply-Orbit-File
# never has to download anything. SNAP's layout is
#   <SNAP user dir>/auxdata/Orbits/Sentinel-1/<POEORB|RESORB>/<S1A|S1B|S1C>/<YYYY>/<MM>/<file>.EOF
# where YYYY/MM is the month of the acquisition. A precise orbit file is valid
# from 22:59:42 on the day before, so acquisition day = start date + 1 day.
link_orbits() {
    if [ ! -d "$ORBIT_DIR" ]; then
        log "no orbit folder at $ORBIT_DIR; SNAP will try to download orbits"
        return 0
    fi
    local f base sat type start ym dest n=0
    while IFS= read -r f; do
        base="$(basename "$f")"
        sat="${base:0:3}"
        case "$base" in
            *AUX_POEORB*) type=POEORB ;;
            *AUX_RESORB*) type=RESORB ;;
            *) continue ;;
        esac
        start="$(echo "$base" | sed -n 's/.*_V\([0-9]\{8\}\)T.*/\1/p')"
        [ -n "$start" ] || continue
        ym="$(date -u -d "$start +1 day" +%Y/%m)"
        dest="$SNAP_USER_DIR/auxdata/Orbits/Sentinel-1/$type/$sat/$ym"
        mkdir -p "$dest"
        cp "$f" "$dest"/
        n=$((n + 1))
    done < <(find "$ORBIT_DIR" -type f -name '*.EOF' | sort)
    log "orbit files placed for SNAP: $n"
}

usage() {
    echo "Jobs: prepare-dem | split-reference <YYYYMMDD> | process-pair <YYYYMMDD> | export | show-config | shell"
    echo "Anything else is run as a normal command, e.g.:  gpt -h"
}

# --- jobs ------------------------------------------------------------------
cmd="${1:-help}"
shift || true

case "$cmd" in

    prepare-dem)
        out="$RUN_DIR/dem/dem_aoi.tif"
        tiles=()
        mapfile -t tiles < <(find "$DEM_DIR" -type f -name '*.tif' | sort)
        [ "${#tiles[@]}" -gt 0 ] || die "no DEM .tif files found under $DEM_DIR"
        mkdir -p "$RUN_DIR/dem"
        # AOI plus a 0.1 degree margin
        read -r W S E N < <(python3 -c "
import os
b = lambda k, d: float(os.environ.get(k, d))
print(*[round(v, 4) for v in (b('LONMIN','75.85') - 0.1, b('LATMIN','9.80') - 0.1, b('LONMAX','76.45') + 0.1, b('LATMAX','10.20') + 0.1)])")
        log "prepare-dem: ${#tiles[@]} tiles -> $out  (west $W south $S east $E north $N)"
        # areas covered by no tile (open sea) are filled with 0, which is also the
        # no-data value the graph uses (externalDEMNoDataValue = 0.0)
        gdalwarp -overwrite -te "$W" "$S" "$E" "$N" -dstnodata 0 \
            -co COMPRESS=DEFLATE -co TILED=YES "${tiles[@]}" "$out"
        need_files "$out" "DEM mosaic"
        gdalinfo "$out" | grep -E "^Size is|^Origin|^Pixel Size|NoData" || true
        log "prepare-dem finished"
        ;;

    split-reference)
        date="${1:?usage: split-reference <YYYYMMDD>}"
        proj="$RUN_DIR/reference"
        zip="$(find_slc "$date")"
        # step 1 expects MASTER to be a FOLDER that contains the reference zip
        mkdir -p "$proj/master"
        ln -sfn "$zip" "$proj/master/$(basename "$zip")"
        export MASTER="$proj/master"
        prepare_project "$proj"
        log "split-reference $date  CPU=${CPU:-default} CACHE=${CACHE:-default} JAVA_XMX=${JAVA_XMX:-default} IW_LIST=$IW_LIST"
        link_orbits
        python3 "$SCRIPTS/topsar_step_1_splitting_master_multi_IW.py" -F "$proj/project.conf"
        need_data "$proj/MasterSplit/*.dim" "reference split"
        log "split-reference $date finished"
        ;;

    process-pair)
        date="${1:?usage: process-pair <YYYYMMDD>}"
        ref="$RUN_DIR/reference"
        need_data "$ref/MasterSplit/*.dim" "reference split (run split-reference first)"
        # step 3 switches to the external-DEM graph when EXTDEM is set
        : "${EXTDEM:=$RUN_DIR/dem/dem_aoi.tif}"
        [ -f "$EXTDEM" ] || die "DEM file $EXTDEM not found (run prepare-dem first, or set EXTDEM)"
        export EXTDEM
        proj="$RUN_DIR/pairs/$date"
        zip="$(find_slc "$date")"
        # a project folder holding only this one secondary and a link to the reference split
        mkdir -p "$proj/secondaries/$date"
        ln -sfn "$zip" "$proj/secondaries/$date/$(basename "$zip")"
        ln -sfn "$ref/MasterSplit" "$proj/MasterSplit"
        prepare_project "$proj"
        log "process-pair $date  CPU=${CPU:-default} CACHE=${CACHE:-default} JAVA_XMX=${JAVA_XMX:-default}"

        link_orbits
        link_egm96
        log "step 2: split secondary and apply orbit"
        python3 "$SCRIPTS/topsar_step_2_splitting_secondaries.py" -F "$proj/project.conf"
        need_data "$proj/split/${date}_IW*.dim" "secondary split"

        log "step 3: coregistration and interferogram"
        python3 "$SCRIPTS/topsar_step_3_coreg_ifg_topsar_smart.py" -F "$proj/project.conf"
        need_data "$proj/coreg/*.dim" "coregistered product"
        need_data "$proj/ifg/*.dim" "interferogram"
        log "process-pair $date finished"
        ;;

    export)
        ref="$RUN_DIR/reference"
        need_data "$ref/MasterSplit/*.dim" "reference split"
        : "${EXTDEM:=$RUN_DIR/dem/dem_aoi.tif}"
        [ -f "$EXTDEM" ] || die "DEM file $EXTDEM not found"
        export EXTDEM
        export SMARTHDD=N   # Y would delete coreg/ifg files
        proj="$RUN_DIR/export"
        mkdir -p "$proj/coreg" "$proj/ifg"
        ln -sfn "$ref/MasterSplit" "$proj/MasterSplit"
        find "$proj/coreg" "$proj/ifg" -maxdepth 1 -type l -delete
        n=0
        for d in "$RUN_DIR"/pairs/*/; do
            compgen -G "${d}coreg/*.dim" > /dev/null || continue
            compgen -G "${d}ifg/*.dim" > /dev/null || continue
            # only pairs whose outputs are real, not empty shells of a failed run
            need_data "${d}coreg/*.dim" "coregistered product in $d"
            need_data "${d}ifg/*.dim" "interferogram in $d"
            for kind in coreg ifg; do
                for f in "$d$kind"/*.dim "$d$kind"/*.data; do
                    ln -sfn "$f" "$proj/$kind/$(basename "$f")"
                done
            done
            n=$((n + 1))
        done
        [ "$n" -gt 0 ] || die "no finished pairs found"
        prepare_project "$proj"
        link_egm96
        log "export: $n pair(s)"
        python3 "$SCRIPTS/topsar_step_5_stamps_export_multiIW.py" -F "$proj/project.conf"
        need_files "$proj/INSAR_*/rslc/*.rslc" "StaMPS rslc files"
        need_files "$proj/INSAR_*/diff0/*.diff" "StaMPS interferograms"
        log "export finished"
        ;;

    show-config)
        prepare_project "$RUN_DIR/preview"
        cat "$RUN_DIR/preview/project.conf"
        ;;

    shell)
        exec bash
        ;;

    help)
        usage
        ;;

    *)
        exec "$cmd" "$@"
        ;;
esac
