#!/usr/bin/env bash
# Compare the GDAL / PROJ versions in the Dockerfile with upstream releases and open, refresh or
# close an "Upstream update:" issue accordingly. Run by .github/workflows/upstream-check.yml.
#
# Opens an issue for a newer GDAL release (same series or newer) or a PROJ patch release in the
# current series. A newer PROJ minor alone is only reported, since PROJ_VERSION normally follows
# what upstream ships for the GDAL release. Closing an issue dismisses that exact set of versions;
# a later upstream release opens a new one.
#
# DRY_RUN=1 prints the issue instead of touching GitHub issues (needs only read access).
set -euo pipefail

root=$(cd "$(dirname "$0")/../.." && pwd)
current_gdal=$(sed -n 's/^ARG GDAL_VERSION=v//p' "$root/Dockerfile")
current_proj=$(sed -n 's/^ARG PROJ_VERSION=//p' "$root/Dockerfile")
prefix="Upstream update:"

# Stable X.Y.Z releases of an upstream repo, oldest first.
releases() {
  gh api "repos/$1/releases?per_page=100" \
    --jq '.[] | select((.draft or .prerelease) | not) | .tag_name | ltrimstr("v")' \
    | grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' | sort -V
}

# Newest release in the X.Y series of $2, from the release list $1.
latest_in_series() {
  grep -E "^${2%.*}\.[0-9]+$" <<<"$1" | tail -n 1 || true
}

# True if version $1 is newer than $2.
is_newer() {
  [[ "$1" != "$2" && "$(printf '%s\n' "$1" "$2" | sort -V | tail -n 1)" == "$1" ]]
}

# PROJ shipped in upstream's ubuntu-small image for GDAL $1, which is what PROJ_VERSION follows.
upstream_proj() {
  docker run --rm "ghcr.io/osgeo/gdal:ubuntu-small-$1" python3 -c \
    'from osgeo import osr; print("%d.%d.%d" % (osr.GetPROJVersionMajor(), osr.GetPROJVersionMinor(), osr.GetPROJVersionMicro()))' \
    2>/dev/null || echo "not published yet"
}

gdal_releases=$(releases OSGeo/gdal)
proj_releases=$(releases OSGeo/PROJ)
gdal_series=$(latest_in_series "$gdal_releases" "$current_gdal")
gdal_latest=$(tail -n 1 <<<"$gdal_releases")
proj_series=$(latest_in_series "$proj_releases" "$current_proj")
proj_latest=$(tail -n 1 <<<"$proj_releases")

echo "Dockerfile: GDAL ${current_gdal}, PROJ ${current_proj}"
echo "Upstream:   GDAL ${gdal_series} (${current_gdal%.*}.x) / ${gdal_latest} (latest)," \
  "PROJ ${proj_series} (${current_proj%.*}.x) / ${proj_latest} (latest)"

gdal_new=()
if [[ -n "$gdal_series" ]] && is_newer "$gdal_series" "$current_gdal"; then
  gdal_new+=("$gdal_series")
fi
if is_newer "$gdal_latest" "$current_gdal" && [[ "$gdal_latest" != "$gdal_series" ]]; then
  gdal_new+=("$gdal_latest")
fi
proj_new=""
if [[ -n "$proj_series" ]] && is_newer "$proj_series" "$current_proj"; then
  proj_new=$proj_series
fi

issue() {
  if [[ -n "${DRY_RUN:-}" ]]; then
    echo "DRY_RUN: gh issue $*"
  else
    gh issue "$@"
  fi
}

# Open issues created by this script, newest first.
open_issues=$(gh issue list --state open --search "\"${prefix}\" in:title" --json number,title \
  | jq -r --arg p "$prefix" '.[] | select(.title | startswith($p)) | .number')

if [[ ${#gdal_new[@]} -eq 0 && -z "$proj_new" ]]; then
  echo "Nothing to update."
  for n in $open_issues; do
    issue close "$n" --comment "The Dockerfile is up to date (GDAL ${current_gdal}, PROJ ${current_proj})."
  done
  exit 0
fi

parts=()
if [[ ${#gdal_new[@]} -gt 0 ]]; then
  parts+=("GDAL $(IFS=/; echo "${gdal_new[*]}")")
fi
if [[ -n "$proj_new" ]]; then
  parts+=("PROJ ${proj_new}")
fi
joined=$(printf '%s, ' "${parts[@]}")
title="${prefix} ${joined%, }"

body=$(
  echo "Upstream has releases newer than this repo's \`Dockerfile\` (GDAL ${current_gdal}, PROJ ${current_proj})."
  echo
  echo "| Component | Version | Release notes | PROJ in upstream \`ubuntu-small\` image |"
  echo "|---|---|---|---|"
  for v in "${gdal_new[@]}"; do
    echo "| GDAL | ${v} | [v${v}](https://github.com/OSGeo/gdal/releases/tag/v${v}) | $(upstream_proj "$v") |"
  done
  if [[ -n "$proj_new" ]]; then
    echo "| PROJ | ${proj_new} | [${proj_new}](https://github.com/OSGeo/PROJ/releases/tag/${proj_new}) | |"
  fi
  if [[ "$proj_latest" != "$proj_new" ]] && is_newer "$proj_latest" "$current_proj"; then
    echo "| PROJ (latest, for information) | ${proj_latest} | [${proj_latest}](https://github.com/OSGeo/PROJ/releases/tag/${proj_latest}) | |"
  fi
  echo
  echo "### How to update"
  echo
  echo "1. Set \`ARG GDAL_VERSION=v<version>\` in \`Dockerfile\`."
  echo "2. Set \`ARG PROJ_VERSION\` to the PROJ that upstream shipped for that GDAL release (last column),"
  echo "   or to a newer PROJ patch release if it fixes something you need."
  echo "3. For a new GDAL minor release, check upstream's \`docker/ubuntu-small\` changes since v3.12.2 for"
  echo "   anything needed on Ubuntu 24.04 (see the README)."
  echo "4. Merge to \`main\`: the Build and Deploy workflow publishes the new tag."
  echo
  echo "_Refreshed weekly by \`.github/workflows/upstream-check.yml\`. Close this issue to dismiss these"
  echo "versions; a later upstream release opens a new one._"
)

echo "$title"
echo "$body"

match=$(gh issue list --state all --search "\"${title}\" in:title" --json number,title,state,body \
  | jq -c --arg t "$title" '[.[] | select(.title == $t)][0] // empty')

if [[ -z "$match" ]]; then
  for n in $open_issues; do
    issue close "$n" --comment "Superseded by newer upstream releases: ${title#"$prefix "}."
  done
  issue create --title "$title" --body "$body"
elif [[ "$(jq -r .state <<<"$match")" == "OPEN" ]]; then
  if [[ "$(jq -r .body <<<"$match")" != "$body" ]]; then
    issue edit "$(jq -r .number <<<"$match")" --body "$body"
  else
    echo "Issue #$(jq -r .number <<<"$match") is up to date."
  fi
else
  echo "Issue #$(jq -r .number <<<"$match") for these versions was closed; not reopening."
fi
