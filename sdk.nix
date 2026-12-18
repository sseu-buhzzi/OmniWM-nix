# nixpkgs' apple-sdk strips a number of headers and libraries that the macOS
# toolchain expects to find inside the SDK (see upstream
# pkgs/by-name/ap/apple-sdk/metadata/disallowed-packages.json).
#
# The one that breaks this package is sqlite3: `SQLite3.modulemap` survives the
# stripping, so `import SQLite3` hard-fails on the missing `sqlite3.h` instead of
# resolving to another copy on disk.
#
# This derivation re-exports the SDK as a symlink farm and materialises only the
# SDK directory itself, so the two sqlite headers can be added back.
#
# 26.5 and not 27.0: 27.0's libSystem.tbd carries an `arm64e.x1` target that the
# nix cctools ld64-956.6 TAPI parser rejects ("malformed file"), which breaks
# every link step.
{ apple-sdk_26, sqlite, runCommand }:

runCommand "apple-sdk-26.5-sqlite" { } ''
  src=${apple-sdk_26}
  base=$src/Platforms/MacOSX.platform/Developer/SDKs/MacOSX26.5.sdk
  sdk=$out/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk

  # Mirror a directory with symlinks; the caller replaces the entries that need
  # to be writable.
  link_children() {
    mkdir -p "$2"
    for entry in "$1"/*; do
      ln -s "$entry" "$2/$(basename "$entry")"
    done
  }

  link_children "$src" "$out"
  rm "$out/Platforms"
  link_children "$src/Platforms" "$out/Platforms"
  rm "$out/Platforms/MacOSX.platform"
  link_children "$src/Platforms/MacOSX.platform" "$out/Platforms/MacOSX.platform"
  rm "$out/Platforms/MacOSX.platform/Developer"
  link_children "$src/Platforms/MacOSX.platform/Developer" \
    "$out/Platforms/MacOSX.platform/Developer"
  rm "$out/Platforms/MacOSX.platform/Developer/SDKs"
  mkdir -p "$out/Platforms/MacOSX.platform/Developer/SDKs"

  # Every other SDK stays a symlink; MacOSX.sdk becomes the real directory.
  for entry in "$src/Platforms/MacOSX.platform/Developer/SDKs"/*; do
    case "$(basename "$entry")" in
      MacOSX.sdk | MacOSX26.sdk | MacOSX26.5.sdk) continue ;;
    esac
    ln -s "$entry" "$out/Platforms/MacOSX.platform/Developer/SDKs/"
  done

  link_children "$base" "$sdk"
  rm "$sdk/usr"
  link_children "$base/usr" "$sdk/usr"
  rm "$sdk/usr/include"
  link_children "$base/usr/include" "$sdk/usr/include"
  install -m644 ${sqlite.dev}/include/sqlite3.h \
    ${sqlite.dev}/include/sqlite3ext.h "$sdk/usr/include/"

  # Keep the conventional names resolvable so that anything asking for the
  # versioned SDK still lands on the patched copy.
  ln -s MacOSX.sdk "$out/Platforms/MacOSX.platform/Developer/SDKs/MacOSX26.5.sdk"
  ln -s MacOSX.sdk "$out/Platforms/MacOSX.platform/Developer/SDKs/MacOSX26.sdk"
''
