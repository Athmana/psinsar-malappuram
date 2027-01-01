#!/usr/bin/env python3
"""WP6: turn a StaMPS result folder into QGIS-ready outputs and a run summary.
Usage: python3 make_outputs.py RUN_FOLDER [--name malappuram] [--cell 50]"""
import argparse, csv, json, datetime as dt
from pathlib import Path
import numpy as np
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import rasterio
from rasterio.transform import from_origin
from scipy.io import loadmat

ap = argparse.ArgumentParser()
ap.add_argument("run", type=Path)
ap.add_argument("--name", default="malappuram")
ap.add_argument("--cell", type=float, default=50, help="GeoTIFF cell size in metres")
a = ap.parse_args()
out = a.run / "wp6"; out.mkdir(exist_ok=True)
warnings = []

d = np.atleast_2d(np.loadtxt(a.run / "ps_mean_v.xy"))
good = np.isfinite(d).all(axis=1)
if (~good).any():
    warnings.append(f"{(~good).sum()} rows with invalid values were dropped.")
lon, lat, v = d[good].T
if v.size == 0:
    raise SystemExit("No valid points in ps_mean_v.xy")

# CSV and GeoJSON
with open(out / f"{a.name}_ps_points.csv", "w", newline="") as f:
    w = csv.writer(f); w.writerow(["id", "lon", "lat", "velocity_mm_yr"])
    w.writerows((i, f"{x:.7f}", f"{y:.7f}", f"{z:.3f}") for i, (x, y, z) in enumerate(zip(lon, lat, v), 1))
features = [{"type": "Feature",
             "geometry": {"type": "Point", "coordinates": [float(x), float(y)]},
             "properties": {"id": i, "velocity_mm_yr": round(float(z), 3)}}
            for i, (x, y, z) in enumerate(zip(lon, lat, v), 1)]
(out / f"{a.name}_ps_points.geojson").write_text(
    json.dumps({"type": "FeatureCollection", "features": features}))

# GeoTIFF: median of the points in each cell, empty cells stay empty
dy = a.cell / 110600
dx = a.cell / (111320 * np.cos(np.radians(lat.mean())))
west, north = lon.min() - dx / 2, lat.max() + dy / 2
col = ((lon - west) / dx).astype(int); row = ((north - lat) / dy).astype(int)
grid = np.full((row.max() + 1, col.max() + 1), -9999, dtype="float32")
cells = {}
for r, c, z in zip(row, col, v):
    cells.setdefault((r, c), []).append(z)
for rc, values in cells.items():
    grid[rc] = np.median(values)
with rasterio.open(out / f"{a.name}_velocity.tif", "w", driver="GTiff",
                   height=grid.shape[0], width=grid.shape[1], count=1, dtype="float32",
                   crs="EPSG:4326", transform=from_origin(west, north, dx, dy),
                   nodata=-9999) as t:
    t.write(grid, 1)

# Velocity map
limit = max(float(np.percentile(np.abs(v), 98)), 1.0)
fig, ax = plt.subplots(figsize=(8, 8))
s = ax.scatter(lon, lat, c=v, s=10, cmap="RdBu", vmin=-limit, vmax=limit)
ax.set_facecolor("#dddddd"); ax.set_aspect(1 / np.cos(np.radians(lat.mean())))
ax.set_title(f"{a.name.title()}: mean LOS velocity ({v.size} PS)")
ax.set_xlabel("Longitude"); ax.set_ylabel("Latitude")
fig.colorbar(s, ax=ax, shrink=0.8, extend="both", label="mm/year (negative = away from satellite)")
fig.savefig(out / f"{a.name}_velocity_map.png", dpi=200, bbox_inches="tight")

def read_mat(filename):
    for folder in (a.run, a.run / "PATCH_1", a.run.parent):
        if (folder / filename).exists():
            try:
                return loadmat(folder / filename, squeeze_me=True)
            except Exception as e:
                warnings.append(f"Could not read {filename}: {e}")
                return {}
    warnings.append(f"{filename} not found.")
    return {}

# Dates (MATLAB day numbers)
ps = read_mat("ps2.mat")
dates, dates_text = [], "not available"
if "day" in ps:
    dates = [dt.date.fromordinal(int(n) - 366) for n in np.atleast_1d(ps["day"])]
    dates_text = f"{min(dates)} to {max(dates)} ({len(dates)} images)"
    if len(dates) < 20:
        warnings.append(f"Only {len(dates)} images; velocities may be unreliable.")

# Reference area
parms = read_mat("parms.mat")
def show(key):
    return np.array(parms[key]).tolist() if key in parms else "not set"
reference = (f"ref_lon={show('ref_lon')}, ref_lat={show('ref_lat')}, "
             f"ref_centre_lonlat={show('ref_centre_lonlat')}, ref_radius={show('ref_radius')}")
radius = parms.get("ref_radius")
if radius is not None and np.isinf(radius).all() and np.isinf(np.atleast_1d(parms.get("ref_lon", 0))).all():
    warnings.append("Reference is the whole area: velocities are relative to the area average.")

# Noise check: do points agree with their 8 nearest neighbours?
if v.size > 8:
    x = lon * 111320 * np.cos(np.radians(lat.mean())); y = lat * 110600
    near = np.array([np.argsort(np.hypot(x - x[i], y - y[i]))[1:9] for i in range(v.size)])
    r = np.corrcoef(v, v[near].mean(axis=1))[0, 1]
    if r < 0.6:
        warnings.append(f"Nearby points disagree (neighbour correlation {r:.2f}); results look noisy.")

summary = "\n".join([
    f"# Run summary: {a.name}", "",
    f"- Number of PS: {v.size}",
    f"- Velocity range: {v.min():.1f} to {v.max():.1f} mm/year (line of sight)",
    f"- Median velocity: {np.median(v):.1f} mm/year",
    f"- Dates: {dates_text}",
    f"- Reference area: {reference}", "",
    "## Warnings", "",
    *([f"- {w}" for w in warnings] or ["- None"]), ""])
(out / f"{a.name}_summary.md").write_text(summary)
print(summary); print("Outputs written to", out)
