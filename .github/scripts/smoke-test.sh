#!/usr/bin/env bash
# Smoke test a locally available GDAL image.
#
# Usage: .github/scripts/smoke-test.sh IMAGE [GDAL_VERSION] [PROJ_VERSION]
#
# GDAL_VERSION / PROJ_VERSION default to the ARG defaults in the Dockerfile, so CI checks that the
# image really contains the versions the tag claims.
set -euo pipefail

image=${1:?usage: $0 IMAGE [GDAL_VERSION] [PROJ_VERSION]}
root=$(cd "$(dirname "$0")/../.." && pwd)
gdal_version=${2:-$(sed -n 's/^ARG GDAL_VERSION=v//p' "$root/Dockerfile")}
proj_version=${3:-$(sed -n 's/^ARG PROJ_VERSION=//p' "$root/Dockerfile")}

echo "Smoke testing ${image} (expecting GDAL ${gdal_version}, PROJ ${proj_version})"

docker run --rm "$image" bash -euo pipefail -c '
  grep -E "^(PRETTY_NAME|VERSION_ID)=" /etc/os-release
  grep -qx "VERSION_ID=\"24.04\"" /etc/os-release
  uname -m
  gdalinfo --version
  ogr2ogr --version
  python3 --version
'

docker run --rm -i \
  -e EXPECTED_GDAL="$gdal_version" \
  -e EXPECTED_PROJ="$proj_version" \
  "$image" python3 - <<'PY'
import os
import sys

from osgeo import gdal, ogr, osr

gdal.UseExceptions()


def check(ok, msg):
    print(("OK   " if ok else "FAIL ") + msg)
    if not ok:
        sys.exit(1)


py = "%d.%d" % sys.version_info[:2]
check(py == "3.12", f"Python {py} == 3.12")

check(gdal.__version__ == os.environ["EXPECTED_GDAL"],
      f"GDAL {gdal.__version__} == {os.environ['EXPECTED_GDAL']}")

proj = "%d.%d.%d" % (osr.GetPROJVersionMajor(), osr.GetPROJVersionMinor(),
                     osr.GetPROJVersionMicro())
check(proj == os.environ["EXPECTED_PROJ"], f"PROJ {proj} == {os.environ['EXPECTED_PROJ']}")

for name in ("GTiff", "COG", "PNG", "JPEG", "GPKG", "SQLite", "PostgreSQL", "GeoJSON",
             "ESRI Shapefile"):
    check(gdal.GetDriverByName(name) is not None, f"driver {name}")

src = osr.SpatialReference()
src.ImportFromEPSG(4326)
src.SetAxisMappingStrategy(osr.OAMS_TRADITIONAL_GIS_ORDER)
dst = osr.SpatialReference()
dst.ImportFromEPSG(27700)
x, y, _ = osr.CoordinateTransformation(src, dst).TransformPoint(-0.1276, 51.5072)
# Reference value is PROJ 9.8 without grids; an OSTN15 grid, if present, moves it a metre at most.
check(abs(x - 530043) < 5 and abs(y - 180358) < 5, f"EPSG:4326 -> 27700 gives ({x:.1f}, {y:.1f})")

ds = gdal.GetDriverByName("GTiff").Create("/vsimem/t.tif", 4, 4, 1, gdal.GDT_Byte)
ds.SetSpatialRef(dst)
ds.GetRasterBand(1).Fill(7)
ds = None
ds = gdal.Open("/vsimem/t.tif")
check(ds.GetRasterBand(1).Checksum() > 0, "GeoTIFF write/read")
ds = None

ds = ogr.GetDriverByName("GPKG").CreateDataSource("/tmp/t.gpkg")
lyr = ds.CreateLayer("pts", dst, ogr.wkbPoint)
feat = ogr.Feature(lyr.GetLayerDefn())
feat.SetGeometry(ogr.CreateGeometryFromWkt("POINT (530043 180358)"))
lyr.CreateFeature(feat)
ds = None
ds = ogr.Open("/tmp/t.gpkg")
check(ds.GetLayer(0).GetFeatureCount() == 1, "GeoPackage write/read")
PY

echo "Smoke test passed"
