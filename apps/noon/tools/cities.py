#!/usr/bin/python3
"""Makes src/cities.txt from GeoNames (https://www.geonames.org, CC BY 4.0).

Usage: tools/cities.py FOLDER, with cities15000.zip and countryInfo.txt from
https://download.geonames.org/export/dump/ in FOLDER.

Lines, the biggest city first:  id;name;plain name or nothing;country;time zone;latitude;longitude
"""
import pathlib
import sys
import zipfile

folder = pathlib.Path(sys.argv[1])
countries = {}
for line in (folder / "countryInfo.txt").read_text(encoding="utf-8").splitlines():
    if line and not line.startswith("#"):
        f = line.split("\t")
        countries[f[0]] = f[4]

rows = [
    line.split("\t")
    for line in zipfile.ZipFile(folder / "cities15000.zip").read("cities15000.txt").decode().splitlines()
]
rows.sort(key=lambda r: (-int(r[14]), int(r[0])))

# Parts of a city have an entry of their own, under the city's name or not.
PARTS = {"PPLX", "PPLA4", "PPLA5", "PPLL", "PPLQ", "PPLH", "PPLS"}
picked, seen, zones = [], set(), set()
for r in rows:
    if not r[17] or r[7] in PARTS or r[8] not in countries or ";" in r[1] or "," in r[1]:
        continue
    big = int(r[14]) >= 300_000
    # A small place too, when it is a capital or the biggest one with its time.
    if not (big or r[7] == "PPLC" or r[17] not in zones):
        continue
    zones.add(r[17])
    name = r[1].replace("’", "'").replace("‘", "'")
    if name.endswith(" City") and name[:-5] in {"New York"}:
        name = name[:-5]
    plain = r[2].replace("`", "'")
    if (name, r[8]) in seen:
        continue
    seen.add((name, r[8]))
    picked.append(
        ";".join([r[0], name, "" if plain == name else plain, countries[r[8]], r[17], f"{float(r[4]):.1f}", f"{float(r[5]):.1f}"])
    )

out = pathlib.Path(__file__).parent.parent / "src" / "cities.txt"
out.write_text("\n".join(picked) + "\n", encoding="utf-8")
print(len(picked), "cities,", out.stat().st_size, "bytes")
