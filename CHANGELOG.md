# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.5.0] - 2026-12-04

### Added

- Windows binaries, for windows/amd64 and windows/arm64: built with the
  `cross` strategy and `linker: zig` against a sysroot of static libraries
  (MSYS2's packages: the README has the recipe), for the MinGW ABI
  (`x86_64-windows-gnu`, `aarch64-windows-gnu`). The binary is named
  `<binary>.exe`, in `dist/`, in its archives and as a `binary` asset;
  `{{ .Binary }}` stays the bare name. A windows platform is built and
  checked at the merge like any other, where it used to be skipped with a
  warning.
- `check` refuses a windows platform built otherwise than by the cross
  strategy, linked with `cc`, or with `static: true`, and warns that the
  aliases of a build are left out of windows, whose archives hold no
  symbolic links.
- The aqua entry describes zip archives too: the zip of a platform that has
  no tar.gz, which makes a windows zip installable with aqua (and with mise,
  through it). A system archived as zip beside others in tar.gz gets an
  `overrides` entry, and the asset name then ends with `{{.Format}}`; a
  project archived as zip everywhere, which had no entry at all, gets
  `format: zip`. A zip whose name, folder or binaries differ from the tar.gz
  archives is left out with a warning. The entry lists bare binary names, read from a non-windows
  archive when there is one: aqua looks for `<name>.exe` itself on windows.
- crystalreleaser itself is released for windows/amd64 and windows/arm64
  (zip archives), cross-compiled with zig against the static libraries of
  `scripts/windows-sysroot.sh` (`mise release:windows-sysroot`). Each binary
  embeds the notices of its own C runtime only: mingw-w64 and libunwind on
  windows, musl and libgcc elsewhere.

### Changed

- crystalreleaser's release workflow can be run by hand as a rehearsal: the
  same jobs build snapshots and the last one merges them without publishing
  (docs/github-actions.md shows how to do the same).
- crystalreleaser's own binaries are built with `-Dwithout_iconv`: on
  windows iconv would be the LGPL libiconv, linked statically. GitHub's
  responses are read as UTF-8, whatever charset they announce: the stdlib's
  conversion needs iconv.
- A windows platform is no longer skipped: a configuration that declares
  one must now give it `strategy: cross` and a `cross.sysroot`, keep
  `cross.linker: zig`, and drop `static: true`; `check` refuses it otherwise,
  where it used to pass with a warning. A build or a merge without it now
  reports it missing.

### Fixed

- A cross build of a binary whose name holds a dot (`binary: foo.bar`)
  failed to link: crystal wrote the object to the binary's own name. It is
  now told the object's path itself.
- The cross builds of one program no longer share crystal's cache: two
  platforms compiled at the same time took each other's object. Each has
  its own cache, outside crystal's, which crystal prunes.
- A cross build compiled against the versions of the build machine's C
  libraries, not the sysroot's: crystal reads them from `pkg-config`, which
  picked for instance the OpenSSL bindings of Homebrew or of the CI runner
  for a binary linked to the sysroot's OpenSSL. The `.pc` files of the
  sysroot are now searched first.
- crystalreleaser compiles for windows: the docker strategy bound the POSIX
  `getuid`/`getgid`, which windows lacks. On a windows host the docker
  builds run as root, which can write the volumes of any image.
- On windows, a `dist` on another drive than the project is refused for the
  docker strategy, as a `dist` outside the project already was.
- On a windows host, paths are written and compared with "/": the paths of
  artifacts.json (a split build made there could not be merged elsewhere),
  the archive members under a `dst`, the path of the build in the docker
  container, and the checks that keep dist/ out of archives and a merge
  inside its split folder.

## [0.4.0] - 2026-11-18

### Added

- `nfpms[].rpm.signature` signs the .rpm packages, so that they install on a
  distribution whose rpm verifies signatures by default (rpm 6, Fedora 43 and
  later, refuses an unsigned package). `key` and `passphrase` are templates
  reading the private key and its passphrase from the environment; the
  signature is made by the `gpg` of the machine that runs the release, in a
  private temporary directory, and neither secret is ever logged nor passed
  as a command argument. The package carries an OpenPGP v4 signature of its
  header, RSA or Ed25519, which rpm 4.16 (RHEL 9) and rpm 6.1 both verify.
  Without the section, the packages are written as before.
- The public key of signed packages is added to the release as
  `RPM-GPG-KEY-<package_name>`, for `rpm --import`.
- A release with signed packages tries the key, its passphrase and `gpg`
  before any build, by signing one byte. A snapshot without the key warns
  and leaves the packages unsigned.
- A signature is dated at the commit, so that a release run again writes the
  same signed .rpm and resumes its draft.
- `aliases` on a build: other names the binary is installed under, each a
  symbolic link to it, next to it (`aliases: [donico-manager]` for a binary
  `donico`). The link is written in the tar.gz archives, in the .deb and
  .rpm packages (in `bindir`), and as a second `files` entry of the aqua
  registry entry; `build --split` records the aliases with the binary, so
  that `release --merge` writes them too. `check` refuses an alias that is
  not a plain file name, that is the installed name of a build or another
  alias, and a build with aliases archived as `zip` or `binary`, which
  cannot hold a link. The Homebrew formula is the project's own `install`:
  `bin.install_symlink "donico" => "donico-manager"`.

### Changed

- `check` warns about a `static_libs` list written empty (`static_libs: []`),
  which was accepted in silence and links nothing. A key that is absent or
  has no value (`static_libs:`, `static_libs: ~`) stays silent.

## [0.3.0] - 2026-11-18

### Changed

- **Breaking:** `static_libs` is a list, one entry per Homebrew formula, so
  that a build can link the libraries of several formulas statically
  (`openssl@4` and `libssh2`). The single mapping of 0.2.x is refused with
  the line to write instead: turn `formula:` and `libs:` into the first
  entry of the list (`- formula: openssl@4`). The `lib/pkgconfig` of every
  formula comes first in `PKG_CONFIG_PATH`, in the order they are written,
  and `check` refuses a formula written twice, and a library written twice
  or taken from two formulas.

### Fixed

- The libgcc notice of `crystalreleaser licenses` names the license the GCC
  Runtime Library Exception 3.1 applies to, GPL-3.0-or-later, instead of
  GPL-2.0/LGPL-2.1

## [0.2.1] - 2026-11-17

### Fixed

- `static_libs` puts the formula's `lib/pkgconfig` first in
  `PKG_CONFIG_PATH` for the build: Crystal declares the OpenSSL API of the
  version pkg-config reports, which was the OpenSSL Homebrew had linked
  (openssl@3 on macos-26-intel) rather than the formula whose archives are
  linked.

## [0.2.0] - 2026-11-17

### Added

- `static_libs` on a build: the native darwin builds link the listed
  libraries of a Homebrew formula statically (`formula: openssl@4`,
  `libs: [ssl, crypto]`), and stop before compiling when the formula or an
  archive is missing.
- Every darwin build checks the libraries its binary loads with `otool -L`
  and fails when one is outside `/usr/lib` and `/System/Library`.

### Changed

- crystalreleaser's own darwin binaries link OpenSSL 4 through
  `static_libs`; `scripts/static-libs.sh` and `scripts/check-darwin-linkage.sh`
  are gone.

### Fixed

- The aqua registry entry is written the way aqua registries write theirs,
  list indented under `packages:`: a registry that concatenates the entries
  of its packages took the old one for invalid YAML.

## [0.1.0] - 2026-11-17

### Added

- `init`, `check`, `build`, `release`, `changelog` and `licenses` commands.
- `.crystalreleaser.yml` configuration, defaults derived from `shard.yml`,
  static validation of every key and template.
- Builds: native, docker (static musl, amd64 and arm64) and cross (zig or cc
  with a sysroot), run in parallel.
- Split builds (`build --split`) and their merge (`release --merge`) to
  release darwin and linux binaries from several runners.
- Reproducible tar.gz and zip archives, both written natively; zip entries
  keep their Unix permissions.
- `checksums.txt`, changelog from git, `artifacts.json` and `metadata.json`.
- GitHub release: created as a draft and published once every asset is
  uploaded, resumed by a rerun, with retries and rate-limit handling.
- Native `.deb` and `.rpm` packages, with versioned dependencies written in
  each format's own syntax.
- Homebrew formula and aqua registry entry, written to `dist/` and pushed to
  their repositories; `skip_upload` keeps pre-releases out of them.
- Docker builds in an image built on the stable Alpine with Alpine's own
  Crystal (`docker.alpine`, `docker.packages`), in the project's own
  Dockerfile (`docker.dockerfile`, `docker.target`), or in a given image.
- `binary` archive format, the binary itself under a name of its own, and
  `checksum.split`, one `<asset>.sha256` per asset.
- `release.make_latest`; the release is pinned to the built commit.
- Configuration files in packages (`contents[].type: config` and
  `config|noreplace`).
- Formula and registry entry generated before the release is published and
  pushed after it; formulae that pass `brew audit --strict`.
- darwin binaries that link OpenSSL statically and only depend on libraries
  macOS ships.
- `.crystalreleaser.example.yml`, a complete commented configuration.
