#!/usr/bin/env python3
"""Send a boundary file to the Mapster import API.

Usage: import_boundaries.py MANIFEST.json FILE [--publish]

Any format GDAL can read is accepted. The admin token comes from
MAPSTER_ADMIN_TOKEN or from the .env file next to docker-compose.yml.
"""
import argparse
import json
import os
import pathlib
import shutil
import subprocess
import sys
import urllib.error
import urllib.request

ROOT = pathlib.Path(__file__).resolve().parent.parent


def admin_token():
    token = os.environ.get("MAPSTER_ADMIN_TOKEN")
    env_file = ROOT / ".env"
    if not token and env_file.exists():
        for line in env_file.read_text().splitlines():
            if line.startswith("MAPSTER_ADMIN_TOKEN="):
                token = line.split("=", 1)[1].strip()
    if not token:
        sys.exit("MAPSTER_ADMIN_TOKEN is not set")
    return token


def to_geojson(path):
    if path.suffix.lower() in (".geojson", ".json"):
        data = json.loads(path.read_text(encoding="utf-8"))
        crs = data.get("crs", {}).get("properties", {}).get("name", "CRS84")
        if crs.endswith(("CRS84", "4326")):
            return data
    args = ["-f", "GeoJSON", "-t_srs", "EPSG:4326", "/vsistdout/"]
    if shutil.which("ogr2ogr"):
        command = ["ogr2ogr", *args, str(path)]
    else:
        command = ["docker", "run", "--rm", "-v", f"{path.parent}:/in:ro",
                   "--entrypoint", "ogr2ogr", "mapster-cloud-import", *args, f"/in/{path.name}"]
    return json.loads(subprocess.run(command, check=True, capture_output=True).stdout)


def post(url, token, body=None):
    request = urllib.request.Request(
        url, method="POST", data=json.dumps(body).encode() if body else b"",
        headers={"Content-Type": "application/json", "X-Admin-Token": token})
    try:
        with urllib.request.urlopen(request, timeout=600) as response:
            return json.load(response)
    except urllib.error.HTTPError as error:
        sys.exit(f"HTTP {error.code}: {error.read().decode(errors='replace')[:2000]}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("manifest", type=pathlib.Path)
    parser.add_argument("file", type=pathlib.Path)
    parser.add_argument("--publish", action="store_true", help="publish if the checks find no errors")
    parser.add_argument("--api", default="http://localhost:8080/api")
    options = parser.parse_args()

    token = admin_token()
    report = post(f"{options.api}/admin/boundary-imports", token, {
        "manifest": json.loads(options.manifest.read_text(encoding="utf-8")),
        "featureCollection": to_geojson(options.file.resolve()),
    })
    print(json.dumps(report, indent=2, ensure_ascii=False))
    if report["errors"]:
        sys.exit("Not published: the report has errors.")
    if options.publish:
        print(post(f"{options.api}/admin/boundary-imports/{report['importId']}/publish", token))
    else:
        print("Staged only. Run again with --publish to publish.")


if __name__ == "__main__":
    main()
