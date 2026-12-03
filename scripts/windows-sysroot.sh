#!/usr/bin/env bash
# Builds the sysroots of the windows binaries of crystalreleaser:
# sysroots/windows-amd64/lib and sysroots/windows-arm64/lib, the static
# libraries the cross strategy links with zig (see .crystalreleaser.yml), and
# their pkg-config files.
#
#   bash scripts/windows-sysroot.sh [output folder, default: sysroots]
#
# gc, pcre2, openssl and zlib come from MSYS2's clang64 and clangarm64
# packages, pinned to a version and to the sha256 of the file served when
# they were chosen. From repo.msys2.org itself: mirror.msys2.org redirects to
# a third-party mirror, and the origin keeps the versions it replaces (it
# still served gc 8.2.8-1, of 2024-09, two years later). MSYS2 ships libyaml
# as a DLL only: it is compiled here, from its release tarball, with zig.
#
# Needs curl, tar with zstd support, sha256sum (or shasum) and zig.
set -euo pipefail

OUT="${1:-sysroots}"
MSYS2=https://repo.msys2.org/mingw
LIBYAML_URL=https://github.com/yaml/libyaml/releases/download/0.2.5/yaml-0.2.5.tar.gz
LIBYAML_SHA256=c642ae9b75fee120b2d96c712538bd2cf283228d2337df2cf2988e3c02678ef4

# arch | MSYS2 repository | zig target | sha256 | package
PACKAGES='
amd64 clang64    x86_64-windows-gnu  18361c544d9441e7d930390bf3f51ede1e54e0d08576b956119b4cd8135e1289 mingw-w64-clang-x86_64-gc-8.2.12-1-any.pkg.tar.zst
amd64 clang64    x86_64-windows-gnu  e85d1a750adace50e929b9fcd99f41b7bf6850b50f3a2eed52684233329c9826 mingw-w64-clang-x86_64-pcre2-10.49-2-any.pkg.tar.zst
amd64 clang64    x86_64-windows-gnu  5d8e2a70399c854284f1ad695cdda68cc60b57953725e643a4d43315634c7f3f mingw-w64-clang-x86_64-openssl-4.1.0-1-any.pkg.tar.zst
amd64 clang64    x86_64-windows-gnu  346b9f1fec4339ed3a7ca0280de060bdfe8e52294193331c40629ca741a9b109 mingw-w64-clang-x86_64-zlib-1.4-2-any.pkg.tar.zst
arm64 clangarm64 aarch64-windows-gnu 211acd25eecd3401abc73a9c5a8e3b6d0be9e8b1e7549259caed83d9e16a8169 mingw-w64-clang-aarch64-gc-8.2.12-1-any.pkg.tar.zst
arm64 clangarm64 aarch64-windows-gnu aaf8c4ade10e86f702cf3e5844363826ebb4c548bef83529b40053cbc119c6c1 mingw-w64-clang-aarch64-pcre2-10.49-2-any.pkg.tar.zst
arm64 clangarm64 aarch64-windows-gnu 3117cdcbf162d092bf01239675f0b9596dbac37b84c4f6374e6ab5283230201f mingw-w64-clang-aarch64-openssl-4.1.0-1-any.pkg.tar.zst
arm64 clangarm64 aarch64-windows-gnu ff28742649461c300f8817cc106252ad817aab9611f391c8112ba73f30dafa70 mingw-w64-clang-aarch64-zlib-1.4-2-any.pkg.tar.zst
'

# Only what crystalreleaser links: a package also holds DLLs, import
# libraries and tools, none of which belongs in a static build.
LIBS="libgc.a libpcre2-8.a libssl.a libcrypto.a libz.a"
# Their pkg-config files: crystal picks the bindings of a library, OpenSSL
# above all, from the version pkg-config gives, and the cross builder has it
# read the sysroot's .pc files before the build machine's.
PCS="bdw-gc.pc libpcre2-8.pc libssl.pc libcrypto.pc openssl.pc zlib.pc"

sha256() {
  if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1
}

fetch() {
  local url="$1" sha="$2" file="$3"
  curl --retry 3 --retry-all-errors -fsSL -o "$file" "$url"
  local got
  got="$(sha256 "$file")"
  if [ "$got" != "$sha" ]; then
    echo "windows-sysroot: sha256 mismatch for $url: $got" >&2
    exit 1
  fi
}

command -v zig >/dev/null || { echo "windows-sysroot: zig is not installed" >&2; exit 1; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

fetch "$LIBYAML_URL" "$LIBYAML_SHA256" "$WORK/yaml.tar.gz"
tar -xzf "$WORK/yaml.tar.gz" -C "$WORK"

for arch in amd64 arm64; do
  root="$WORK/$arch"
  mkdir -p "$root/extract" "$root/lib/pkgconfig"
  while read -r pkg_arch repo target sha package; do
    [ "$pkg_arch" = "$arch" ] || continue
    fetch "$MSYS2/$repo/$package" "$sha" "$WORK/$package"
    tar --zstd -xf "$WORK/$package" -C "$root/extract"
    zig_target="$target"
  done <<< "$PACKAGES"
  for lib in $LIBS; do
    cp "$root/extract/"*/lib/"$lib" "$root/lib/"
  done
  for pc in $PCS; do
    cp "$root/extract/"*/lib/pkgconfig/"$pc" "$root/lib/pkgconfig/"
  done

  # libyaml: every source of src/, as its own build compiles them, into one .a.
  mkdir -p "$root/yaml"
  for source in "$WORK"/yaml-0.2.5/src/*.c; do
    zig cc -target "$zig_target" -O2 -c -I"$WORK/yaml-0.2.5/include" -DYAML_DECLARE_STATIC \
      -DYAML_VERSION_MAJOR=0 -DYAML_VERSION_MINOR=2 -DYAML_VERSION_PATCH=5 -DYAML_VERSION_STRING='"0.2.5"' \
      "$source" -o "$root/yaml/$(basename "$source" .c).o"
  done
  zig ar rcs "$root/lib/libyaml.a" "$root"/yaml/*.o

  rm -rf "$OUT/windows-$arch"
  mkdir -p "$OUT/windows-$arch"
  mv "$root/lib" "$OUT/windows-$arch/lib"
  echo "windows-sysroot: $OUT/windows-$arch/lib: $(cd "$OUT/windows-$arch/lib" && echo *.a pkgconfig/*.pc)"
done
