# GDAL image on Ubuntu 24.04, built by IQGeo

This repository builds and publishes a GDAL container image based on Ubuntu 24.04 (Python 3.12):

```
ghcr.io/iqgeo/utils-docker-gdal/gdal-ubuntu-24.04:<GDAL version>
```

for example `ghcr.io/iqgeo/utils-docker-gdal/gdal-ubuntu-24.04:3.13.3`. It is a multi-arch image (`linux/amd64` and `linux/arm64`), and the package is public, so it pulls without credentials.

## Contents

- [Why this exists](#why-this-exists)
- [Image](#image)
- [Publishing](#publishing)
- [Updating GDAL or PROJ](#updating-gdal-or-proj)
- [Building and testing locally](#building-and-testing-locally)
- [Security and updates](#security-and-updates)
- [One-time repository setup](#one-time-repository-setup)
- [Licence](#licence)

## Why this exists

The IQGeo platform images (`IQGeo/utils-docker-platform`, `platform-prereqs/7-ubuntu-24.04`) use upstream's `osgeo/gdal:ubuntu-small` image as their GDAL base. From GDAL 3.13.0 upstream moved that image to Ubuntu 26.04 and Python 3.14, so newer GDAL releases are no longer available on Ubuntu 24.04 from upstream.

The [`Dockerfile`](./Dockerfile) here is a copy of upstream's [v3.12.2 `docker/ubuntu-small/Dockerfile`](https://github.com/OSGeo/gdal/tree/v3.12.2/docker/ubuntu-small), the last one based on Ubuntu 24.04. [`bh-set-envvars.sh`](./bh-set-envvars.sh) is unchanged from upstream. Only these defaults differ from upstream:

| Build arg | Value | Notes |
|---|---|---|
| `GDAL_VERSION` | `v3.13.3` | GDAL git tag to build. Also sets the image tag (without the `v`) |
| `PROJ_VERSION` | `9.8.1` | The PROJ that upstream shipped in its image for the same GDAL release |
| `GDAL_BUILD_IS_RELEASE` | `YES` | Release build |

Keep the rest identical to upstream so it stays easy to diff.

## Image

- **Tags:** one tag per GDAL version, e.g. `3.13.3`. There is no `latest` tag, so consumers pin a version.
- **Platforms:** `linux/amd64` and `linux/arm64`, in one multi-arch manifest.
- **Contents:** the same driver set as upstream's `ubuntu-small` (no netCDF), with Python bindings for the system Python 3.12.

It is consumed by `platform-prereqs/7-ubuntu-24.04/dockerfile.minimal` in `IQGeo/utils-docker-platform`:

```dockerfile
ARG GDAL_BASE_IMAGE=ghcr.io/iqgeo/utils-docker-gdal/gdal-ubuntu-24.04:3.13.3
```

## Publishing

[`.github/workflows/docker-image.yml`](./.github/workflows/docker-image.yml) ("Build and Deploy") runs on every push to `main` and can be run manually (`workflow_dispatch`).

1. **prepare** reads `GDAL_VERSION` from the `Dockerfile`, which is the single source of truth for the tag. If `ghcr.io/iqgeo/utils-docker-gdal/gdal-ubuntu-24.04:<version>` already exists, the run stops there, so a push that doesn't change the version doesn't overwrite a published image.
2. **build** compiles each architecture natively, on `ubuntu-latest` (amd64) and `ubuntu-24.04-arm` (arm64). It smoke tests the image with [`.github/scripts/smoke-test.sh`](./.github/scripts/smoke-test.sh), then pushes it by digest. The smoke test checks the Ubuntu, Python, GDAL and PROJ versions, the key drivers, a reprojection and GeoTIFF / GeoPackage round trips.
3. **merge** publishes the version tag as a multi-arch manifest, but only after both architectures succeed. It warns if the image can't be pulled anonymously.

To rebuild and **overwrite** an existing tag on purpose (for example after a failed or bad publish), run the workflow manually with **force** ticked.

> **First run:** the package doesn't exist until the first publish. If **prepare** fails with a registry error rather than "not published yet", run the workflow manually with **force** ticked.

## Updating GDAL or PROJ

[`.github/workflows/upstream-check.yml`](./.github/workflows/upstream-check.yml) runs weekly (and on demand). It opens an `Upstream update: ...` issue when there is:

- a newer GDAL release (a patch in the current series, or a newer series), or
- a newer PROJ patch release in the current PROJ series.

The issue lists the PROJ version that upstream shipped for each new GDAL release. When the Dockerfile catches up, the issue is closed automatically. Closing it by hand dismisses that set of versions, and a later upstream release opens a new issue. A newer PROJ minor on its own is listed for information only.

To update:

1. Set `ARG GDAL_VERSION=v<version>` in the `Dockerfile`.
2. Set `ARG PROJ_VERSION` to the PROJ that upstream ships for that GDAL release, unless you deliberately want a newer one. To check it yourself:

   ```bash
   docker run --rm ghcr.io/osgeo/gdal:ubuntu-small-<version> python3 -c \
     'from osgeo import osr; print("%d.%d.%d" % (osr.GetPROJVersionMajor(), osr.GetPROJVersionMinor(), osr.GetPROJVersionMicro()))'
   ```

3. For a new GDAL **minor** release, review what changed in upstream's `docker/ubuntu-small` since v3.12.2 (e.g. `https://github.com/OSGeo/gdal/compare/v3.12.2...v<version>`, path `docker/ubuntu-small`). Port anything that still applies to Ubuntu 24.04, such as new build options or dependencies. Ignore the Ubuntu 26.04 / Python 3.14 specific changes.
4. Merge to `main`. The new tag is published, and then the consumer's `GDAL_BASE_IMAGE` can be bumped.

## Building and testing locally

BuildKit is required (`docker buildx`). The build context is the repository root.

```bash
# Native architecture: about 4 minutes on a 12-CPU Apple Silicon Mac
docker buildx build --platform linux/arm64 --load -t gdal-test .

# The other architecture runs under QEMU and is about 3x slower
docker buildx build --platform linux/amd64 --load -t gdal-test-amd64 .

.github/scripts/smoke-test.sh gdal-test
```

The smoke test checks against the versions in the `Dockerfile` by default. Pass them explicitly to test another image, e.g. `.github/scripts/smoke-test.sh ghcr.io/osgeo/gdal:ubuntu-small-3.12.2 3.12.2 9.7.1`.

The other upstream build args (`GDAL_REPOSITORY`, `TARGET_ARCH`, `WITH_CCACHE`, `RSYNC_REMOTE`, ...) work as they do upstream.

## Security and updates

- **Ubuntu packages** are not refreshed here. The consumer (`dockerfile.minimal`) runs `apt-get upgrade` on top of this image and flattens the result, so OS fixes are applied each time the platform images are built.
- **GDAL and PROJ** are compiled from source, so they only change when this repository is updated. The weekly upstream check raises an issue for new releases.
- Builds run only on GitHub-hosted runners, never on self-hosted runners, because this is a public repository.
- Published tags are not overwritten unless **force** is used, so consumers get a stable image for a given version.

## One-time repository setup

1. Create the public repository `IQGeo/utils-docker-gdal` and push to `main`. This triggers the first build.
2. Make sure GitHub Actions (including the hosted `ubuntu-24.04-arm` runners) and Issues are enabled for the repository.
3. After the first publish, set the package visibility to **Public** in the [package settings](https://github.com/orgs/IQGeo/packages/container/utils-docker-gdal%2Fgdal-ubuntu-24.04/settings) if it isn't already. New packages can start private, and downstream CI pulls anonymously. Then check:

   ```bash
   docker logout ghcr.io
   docker pull ghcr.io/iqgeo/utils-docker-gdal/gdal-ubuntu-24.04:3.13.3
   ```

## Licence

The `Dockerfile` and `bh-set-envvars.sh` come from [OSGeo/gdal](https://github.com/OSGeo/gdal) and are available under the MIT licence or public domain, at the licensee's option (see the header of each file). GDAL itself is MIT licensed, and PROJ is MIT licensed.
