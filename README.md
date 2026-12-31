# OrbitBits Packaging

Central package repositories for OrbitBits Linux packages.

This repository is the GitHub Pages publishing target for all OrbitBits `.deb`,
`.rpm` and Arch Linux (`.pkg.tar.zst`) packages. Product repositories, such as
`orbitbits/tildr`, `orbitbits/smog` and the `argvus/*` repositories, build the
package files, then ask this repository to import them into `gh-pages`.

## Branch layout

```text
main
  _data/
  _layouts/
  _sass/
  assets/
  tools/rb/
  .github/workflows/
  README.md

gh-pages
  index.html
  keys/
    orbitbits.gpg
  deb/
    index.html
    dists/
    pool/
  rpm/
    index.html
    repodata/
    x86_64/
  arch/
    orbitbits.conf
    x86_64/
```

The generated repository is assembled in `public/` during CI and deployed to
`gh-pages`:

```text
public/
  index.html
  deb/
    index.html
    dists/
    pool/
  rpm/
    index.html
    repodata/
    x86_64/
```

Do not edit `public/` by hand.

## Client URLs

Repository metadata URLs:

- `https://packages.orbitbits.com/deb/dists/stable/main/binary-amd64/Packages.gz`
- `https://packages.orbitbits.com/deb/dists/stable/Release`
- `https://packages.orbitbits.com/rpm/repodata/repomd.xml`

APT:

```sh
curl -fsSL https://packages.orbitbits.com/keys/orbitbits.gpg \
  | sudo gpg --dearmor -o /usr/share/keyrings/orbitbits.gpg

echo "deb [signed-by=/usr/share/keyrings/orbitbits.gpg] https://packages.orbitbits.com/deb stable main" \
  | sudo tee /etc/apt/sources.list.d/orbitbits.list

sudo apt update
```

RPM:

```sh
sudo rpm --import https://packages.orbitbits.com/keys/orbitbits.gpg
sudo dnf config-manager addrepo --from-repofile=https://packages.orbitbits.com/rpm/orbitbits.repo
sudo dnf install <package>
```

Arch Linux (repository name `orbitbits`):

```sh
curl -fsSL https://packages.orbitbits.com/keys/orbitbits.gpg -o /tmp/orbitbits.gpg
gpg --show-keys --with-fingerprint /tmp/orbitbits.gpg
# Continue only if the fingerprint is DE28 149E 82A4 6E51 82C4 2E71 6FC4 9061 3020 3368
sudo pacman-key --add /tmp/orbitbits.gpg
sudo pacman-key --lsign-key DE28149E82A46E5182C42E716FC4906130203368

curl -fsSL https://packages.orbitbits.com/arch/orbitbits.conf | sudo tee -a /etc/pacman.conf
sudo pacman -Syu argvus
```

### Migrating from the previous ARGVUS repository

Remove the old configuration before adding `[orbitbits]`. The previous
instructions installed it as `/etc/pacman.d/argvus.conf`, loaded by an
`Include = /etc/pacman.d/argvus.conf` line in `/etc/pacman.conf`: delete that
line. Also delete any `[argvus]` or `[argvus-extras]` section written directly in
`/etc/pacman.conf`, then follow the commands above.

Development builds installed from the old repository may have a higher version
than the first releases. Check with `pacman -Qs argvus`; `sudo pacman -Syuu`
downgrades them to the versions in the configured repositories.

The old repositories stay online but receive no new releases. To roll back,
restore the previous configuration and run `sudo pacman -Syuu`.

## Local usage

Install the repository tools:

```sh
sudo apt-get update
sudo apt-get install -y dpkg-dev apt-utils createrepo-c rpm gnupg libarchive-tools zstd
bundle install
```

Build the local repository:

```sh
make build
```

`make arch` needs `repo-add` (pacman), or set `ARCH_TOOLS_IMAGE` to run it in a
container. `make test` checks the request validation and the pacman repository
with synthetic packages and a throwaway key.

Build or serve only the Jekyll site:

```sh
make jekyll-build
make jekyll-serve
make serve
```

## Publishing model

Package-specific repositories should not deploy package indexes themselves.
They should build package artifacts and trigger this repository to import them:

- DEB artifacts are imported into `gh-pages` under `deb/pool/main/...`.
- RPM artifacts are imported into `gh-pages` under `rpm/<arch>/...`.
- Arch packages (`any` and `x86_64`) are imported into `gh-pages` under `arch/x86_64/`.

Only the repositories in [tools/config/publishers.yml](tools/config/publishers.yml)
may publish. An Arch publication does not rebuild or re-sign APT and RPM.

When this repository receives a dispatch or manual publish request, GitHub
Actions checks out the current `gh-pages`, imports the new package files,
rebuilds the metadata of the published format, signs repository metadata with the OrbitBits GPG
key, generates temporary Jekyll pages for package directories, builds the Jekyll
site, and deploys the updated `public/` tree back to GitHub Pages.

Jekyll owns the main site pages, shared CSS, SEO tags, footer, and directory
layouts. Ruby scripts in `tools/rb/` assemble repository payload and generate
temporary `_pages/` entries for dynamic package directories such as `deb/`,
`rpm/`, `arch/`, `keys/`, and nested metadata directories.

Required GitHub Actions secrets:

- `GPG_PRIVATE_KEY` (only the key with the fingerprint above is accepted)
- `GPG_PASSPHRASE`
- `ARGVUS_ACTIONS_READ_TOKEN` (reads the runs and artifacts of the `argvus` repositories; Actions: read)

See [docs/publishing-from-package-repos.md](docs/publishing-from-package-repos.md)
for the publication contract, workflow snippets, required permissions and recovery.

## GitLab publishing

The packages are also published to GitLab Pages, by the GitLab project `orbitbits/packaging` (branch `main`). The pipeline builds the same tree from its own `gh-pages` branch. The GitHub address is unchanged.

- Repository address: `https://packaging-148e3c.gitlab.io`
- pacman repository: `https://packaging-148e3c.gitlab.io/arch/$arch`
- Client configuration: `https://packaging-148e3c.gitlab.io/arch/orbitbits.conf`

Arch Linux (repository name `orbitbits`), with the GitLab address:

```sh
curl -fsSL https://packaging-148e3c.gitlab.io/keys/orbitbits.gpg -o /tmp/orbitbits.gpg
gpg --show-keys --with-fingerprint /tmp/orbitbits.gpg
# Continue only if the fingerprint is DE28 149E 82A4 6E51 82C4 2E71 6FC4 9061 3020 3368
sudo pacman-key --add /tmp/orbitbits.gpg
sudo pacman-key --lsign-key DE28149E82A46E5182C42E716FC4906130203368

curl -fsSL https://packaging-148e3c.gitlab.io/arch/orbitbits.conf | sudo tee -a /etc/pacman.conf
sudo pacman -Syu argvus
```

Configure only one of the two addresses on a machine. Each platform builds its own copy, so the files of one version can differ.

Required CI/CD variables of `orbitbits/packaging` on GitLab (protected):

- `GPG_PRIVATE_KEY` (type File): the OrbitBits package signing key. The pipeline rejects any other key.
- `GPG_PASSPHRASE` (masked): the passphrase of that key.

The GitLab pipeline does not use `ORBITBITS_PACKAGING_TOKEN`. Source projects on GitLab need no secret. See [docs/publishing-from-package-repos.md](docs/publishing-from-package-repos.md#gitlab-projects) for the contract.
