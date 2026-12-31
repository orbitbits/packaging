# Publishing from package repositories

Product repositories should build artifacts, then publish them to this
repository. They should not publish APT, RPM or pacman metadata directly.

## Recommended flow

1. Build the package in the product repository.
2. Upload the package as a short-lived GitHub Actions artifact.
3. Trigger `orbitbits/packaging` with the workflow `run_id` and artifact name.
4. Let `orbitbits/packaging` import the artifact into `gh-pages`, regenerate
   metadata, sign it, and deploy GitHub Pages.

## DEB example

```yaml
- name: Trigger packaging publish
  env:
    GH_TOKEN: ${{ secrets.ORBITBITS_PACKAGING_TOKEN }}
  run: |
    gh api repos/orbitbits/packaging/dispatches \
      -f event_type=publish-package \
      -f client_payload[package_type]=deb \
      -f client_payload[source_repository]=orbitbits/tildr \
      -f client_payload[run_id]="${{ github.run_id }}" \
      -f client_payload[artifact_pattern]="tildr-deb"
```

## RPM example

```yaml
- name: Trigger packaging publish
  env:
    GH_TOKEN: ${{ secrets.ORBITBITS_PACKAGING_TOKEN }}
  run: |
    gh api repos/orbitbits/packaging/dispatches \
      -f event_type=publish-package \
      -f client_payload[package_type]=rpm \
      -f client_payload[source_repository]=orbitbits/tildr \
      -f client_payload[run_id]="${{ github.run_id }}" \
      -f client_payload[artifact_pattern]="tildr-rpm"
```

## Arch example

Run it in a job that depends on the build, only for releases:

```yaml
publish:
  needs: build
  runs-on: ubuntu-latest
  permissions: {}
  steps:
    - name: Trigger packaging publish
      env:
        GH_TOKEN: ${{ secrets.ORBITBITS_PACKAGING_TOKEN }}
      run: |
        gh api repos/orbitbits/packaging/dispatches \
          -f event_type=publish-package \
          -f 'client_payload[package_type]=arch' \
          -f "client_payload[source_repository]=${GITHUB_REPOSITORY}" \
          -f "client_payload[run_id]=${GITHUB_RUN_ID}" \
          -f 'client_payload[artifact_pattern]=argvus-example-*'
```

## Publication contract

| Field | Value |
|-------|-------|
| `event_type` | `publish-package` |
| `package_type` | `deb`, `rpm` or `arch` |
| `source_repository` | `owner/name`, listed in `tools/config/publishers.yml` |
| `run_id` | Actions run that holds the artifacts |
| `tag` | Alternative to `run_id`: download the GitHub Release assets |
| `artifact_pattern` | Artifact name or glob with `*` |

A request is rejected when:

- a field has an unexpected format, or the repository is not authorized for the type;
- the run belongs to another repository or a fork, was started by a pull request,
  or has failed jobs;
- for Arch, the run is not `release.yml` on a `v*` tag push (pointing to the built
  commit), a manual run on `main`, or a push to the publisher's `release_branch`.

Arch packages are additionally rejected when the package name is not allowed for
the repository, the file name disagrees with `.PKGINFO`, the version is `0.0.0`,
the file exceeds 100 MiB, or a published file name would get different content
(increase `pkgrel`). Publishing the same file again changes nothing.

## Pacman database

- A package version is listed only when its `argvus*` dependencies are satisfied
  by the repository. Until the whole set required by `argvus` has been released,
  `argvus` and the components that depend on it are stored but not listed.
- The last three versions of each package are kept.
- `repo-add` runs in a container without network or keys; packages and databases
  are signed with detached signatures on the runner.

## Adding a repository

Add it to `tools/config/publishers.yml` with its types and, for Arch, the package
names it may publish. Set `release_branch` (for example `main`) when its release
workflow starts on a push to that branch and creates the `v*` tag itself; a push to
that branch is then accepted for Arch.

## Recovery

- **A publication failed:** nothing was deployed. Fix the cause and re-run it, or
  start *Publish Package Repositories* manually with `package_type`,
  `source_repository` and `run_id` (artifacts expire) or `tag` (GitHub Release).
- **Rebuild without new packages:** start the workflow manually with no inputs.
- **Bad publication:** `gh-pages` holds a single commit, so there is nothing to
  revert. Delete the bad package file (for Arch, also its `.sig`) from
  `gh-pages`, commit and push that, then start *Publish Package Repositories*
  manually with no inputs. It rebuilds and signs the metadata from the remaining
  files, so the previous version is offered again if it is still kept. Clients
  that already installed the package are not downgraded: release a higher
  version.
- **Size:** the build fails above 950 MB; GitHub Pages is limited to 1 GB. Each
  publication replaces the branch with a single commit, so removed packages do
  not accumulate in the Git history.

## Signing key

The private key exists only in the `GPG_PRIVATE_KEY` secret of this repository and
in OrbitBits offline backups. Add it with
`gh secret set GPG_PRIVATE_KEY --repo orbitbits/packaging < private.asc`; never
commit it or copy it to source repositories.

## Required token

Source repositories need `ORBITBITS_PACKAGING_TOKEN` to send the dispatch: a
fine-grained token limited to `orbitbits/packaging` with **Contents: read and
write** (required by the dispatch API). In the `argvus` organization, create it as
an organization secret visible only to the repositories that publish.

That permission also allows pushing to this repository, so protect `main` (require
pull requests, no bypass for the token owner if possible) and restrict who can push
to `gh-pages`. A GitHub App installation token is a better long-term option: it is
short-lived and not tied to a person, with the same permission.

Downloading Arch packages from the `argvus` repositories needs a second token,
`ARGVUS_ACTIONS_READ_TOKEN`, held by this repository (not by the source repositories).
Actions artifacts are not public, so `ORBITBITS_PACKAGING_TOKEN` cannot read them:
its owner is `orbitbits`, while the artifacts belong to the `argvus` runs. Create
`ARGVUS_ACTIONS_READ_TOKEN` as a fine-grained token with resource owner `argvus`,
limited to the publishing repositories, with **Actions: read** and **Metadata: read**.
It is used to read the run, list its artifacts and download them, and to check the
run's jobs. A GitHub App installed on `argvus` with
the same permissions is the better long-term option.

The `argvus` source workflows keep artifacts for one day (`retention-days: 1`) and create a
GitHub Release with the source archives only; the Arch path does not depend on its assets.

## GitLab projects

A GitLab project publishes through the `publish` job of its own pipeline. The project includes the shared pipeline and sets only the inputs that differ from the defaults:

```yaml
include:
  - project: orbitbits/packaging
    ref: main
    file: /ci/gitlab/arch-package.yml
    inputs:
      pkgbuild_dir: packaging/arch/remote
```

A version tag `v*` runs the `package` job (validation, build, `SHA256SUMS`; the artifact is kept one day), the `release` job and the `publish` job. The `publish` job triggers a pipeline of `orbitbits/packaging` on `main` with `source_repository` (the project path) and `pipeline_id`, using `CI_JOB_TOKEN`. That pipeline downloads the artifact of the `package` job, then validates, signs and publishes the package to the GitLab Pages repository.

### Request checks on GitLab

`tools/rb/validate_request_gitlab.rb` rejects a request when:

- `source_repository` or `pipeline_id` has an unexpected format;
- the repository is not listed in `tools/config/publishers.yml`, is not allowed to publish Arch packages, is a fork, or its project path does not match;
- the pipeline does not belong to the project, was not started by a push or from the web, or was not started by a version tag;
- the tag does not point to the commit that the pipeline built;
- the pipeline has a failed or cancelled job that is not allowed to fail, or it has no successful `package` job.

The Arch checks of `tools/rb/import_arch.rb` also apply, as for GitHub, because both platforms run that script: allowed package name, no `0.0.0`, file name and version that match the tag, `SHA256SUMS`, and no change of an already published file.

### Settings of `orbitbits/packaging` on GitLab

- The `argvus` group is in the job token allowlist.
- Git push with the job token is allowed, because the pipeline replaces the `gh-pages` branch.
- GitLab Pages access is enabled for everyone.
- The resource group `package-repositories` uses the process mode `oldest_first`.
- Protected variables: `GPG_PRIVATE_KEY` (type File) and `GPG_PASSPHRASE` (masked). See the README.

### Recovery on GitLab

- **Rebuild without new packages:** start a pipeline on `main` by hand with no inputs. It rebuilds and signs the metadata from the files of the `gh-pages` branch.

## Domain note

This repository publishes one static GitHub Pages tree at
`https://packages.orbitbits.com`:

- `https://packages.orbitbits.com/deb/` contains `dists/` and `pool/` for APT
- `https://packages.orbitbits.com/rpm/` contains aggregate RPM metadata in
  `repodata/` plus architecture-specific repositories such as `x86_64/`
- `https://packages.orbitbits.com/keys/` contains the single OrbitBits package
  signing public key
- `https://packages.orbitbits.com/arch/x86_64/` is the pacman repository
- `orbitbits.list`, `orbitbits.repo` and `arch/orbitbits.conf` client
  configuration files

GitHub Pages stores a single `CNAME` file per repository, so this repository is
configured for `packages.orbitbits.com`.
