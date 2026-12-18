{
  description = "Minimal OmniWM build flake: devshell and source build";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

    # One input supplies both the checkout and the pinned
    # GhosttyKit.xcframework. Build a modified checkout with:
    #   nix build --override-input omniwm path:../OmniWM
    omniwm = {
      url = "github:OmniNull/OmniWM";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    { nixpkgs, omniwm, ... }:
    let
      system = "aarch64-darwin";
      pkgs = nixpkgs.legacyPackages.${system};

      swift = pkgs.callPackage ./swift.nix { };

      version = "unstable";

      swiftpmDeps = (pkgs.fetchSwiftPMDeps.override { inherit swift; }) {
        pname = "omniwm-deps";
        inherit version;
        src = omniwm;
        hash = "sha256-dpmivricJDhetGHsCgygcrYiUmsMm3cCKnpT5B9LBcs=";
      };

      # The SDK SwiftPM and clang are pointed at. ./sdk.nix explains why the
      # stock nixpkgs apple-sdk cannot be used as-is.
      appleSdkRoot = pkgs.callPackage ./sdk.nix { };
      appleSdk = "${appleSdkRoot}/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk";

      # Direct tools of the phases:
      #   Scripts/ghostty-preflight.sh -> lipo, shasum, awk, dirname
      #   swift build                  -> swift + swiftpm, git (dependency
      #   fetch)
      nativeBuildInputs = with pkgs; [
        swift
        swiftPackages.swiftpmHook
        darwin.binutils
        cctools
        perl
        git
        coreutils
        gawk
      ];
      buildInputs = with pkgs; [
        apple-sdk_26
      ];

      ghosttykit = omniwm.packages.${system}.ghosttykit;

      # Every flag the build needs that nixpkgs' SDK does not ship, in one
      # place, so that the package and the devshell link against identical
      # libraries:
      #   libcxx     - no C++ headers and no libc++.tbd in the SDK at all
      #   sqlite     - libsqlite3.* is stripped (headers come back via sdk.nix)
      #   zlib       - libz.tbd is stripped
      #   GhosttyKit - the vendored xcframework slice behind `-lghostty`
      #
      # Both SDK variables are needed: SDKROOT drives compilation, while the
      # link steps resolve the SDK through DEVELOPER_DIR (leaving it pointing at
      # the nixpkgs apple-sdk would link against the unusable 27.0 tbd files).
      exportSdkEnv = ''
        export DEVELOPER_DIR='${appleSdkRoot}'
        export SDKROOT='${appleSdk}'
        export MACOSX_DEPLOYMENT_TARGET=26.0
      '';

      # Tools the phases shell out to: mkdir/ln/rm/env (coreutils), awk (gawk),
      # shasum (perl) and lipo (cctools), as used by
      # Scripts/ghostty-preflight.sh, whose `#!/usr/bin/env bash` shebang
      # resolves bash through PATH; git is what SwiftPM shells out to for
      # dependency resolution. writeShellApplication puts them on PATH, adds
      # `set -o errexit -o nounset -o pipefail` and runs shellcheck at build
      # time, so the entry points need neither a hand-written strict-mode line
      # nor a PATH assumption.
      wrapperRuntimeInputs = with pkgs; [
        bash
        coreutils
        gawk
        perl
        cctools
        git
      ];

      # `shellHook` cannot add functions (nix only carries exported variables
      # into the devshell), so the devshell gets the phases as commands instead.
      # Same names, same bodies, run one after the other like a stdenv shell
      # would:
      #   configurePhase && buildPhase
      omniwmConfigurePhase = pkgs.writeShellApplication {
        name = "omniwmConfigurePhase";
        runtimeInputs = wrapperRuntimeInputs;
        text = ''
          ${exportSdkEnv}

          [[ -f Package.swift ]] || {
            echo "omniwm: run this from the OmniWM package root" >&2
            return 1
          }

          mkdir -p Frameworks
          ln -fns '${ghosttykit}' Frameworks/GhosttyKit.xcframework
          ln -fns '${./xcstringstool}' xcstringstool

          ./Scripts/ghostty-preflight.sh verify

          # devshell only: vendor the SwiftPM dependencies so that `swift build`
          # never needs the network. The nix build gets the same thing from
          # swiftpmUnpackHook's postUnpack hook.
          if [[ -n ''${OMNIWM_DEV_SETUP:-} && ! -e .build/workspace-state.json ]]; then
            # Sourced into an interactive shell, so do not leak `set -u`.
            nounset_was_on=0
            if [[ $- == *u* ]]; then nounset_was_on=1; fi
            rm -f Packages
            # The hook is stdenv setup code and needs appendToVar, which a
            # mkShellNoCC devshell does not have.
            set +u
            appendToVar() { :; }
            # shellcheck source=/dev/null
            source '${pkgs.swiftPackages.swiftpmUnpackHook}/nix-support/setup-hook'
            export swiftpmDeps='${swiftpmDeps}'
            NIX_BUILD_TOP=$PWD sourceRoot=. swiftpmUnpackDeps
            if [[ $nounset_was_on == 1 ]]; then set -u; fi
          fi
        '';
      };
      omniwmBuildPhase = pkgs.writeShellApplication {
        name = "omniwmBuildPhase";
        runtimeInputs = wrapperRuntimeInputs;
        text = ''
          a=(
            '${swift}/bin/swift' build
            -c "''${OMNIWM_SWIFT_CONFIG:-release}"
            --arch arm64
            --disable-sandbox
            -Xcc -isystem
            -Xcc '${pkgs.libcxx.dev}/include/c++/v1'
            -Xlinker -L'${pkgs.libcxx}/lib'
            -Xlinker -L'${pkgs.sqlite.out}/lib'
            -Xlinker -L'${pkgs.zlib}/lib'
            -Xlinker -L"$(./Scripts/ghostty-preflight.sh print-library-dir)"
            "$@"
          )
            "''${a[@]}"
        '';
      };
    in
    {
      devShells.${system}.default = pkgs.mkShellNoCC {
        packages = nativeBuildInputs ++ [
          omniwmConfigurePhase
          omniwmBuildPhase
        ];
        inherit buildInputs;

        # The apple-sdk setup hook from buildInputs runs before this, so these
        # assignments win. The shell writes nothing into the checkout: the
        # phases are opt-in commands (`configurePhase`, `buildPhase`).
        shellHook = ''
          ${exportSdkEnv}
          export OMNIWM_DEV_SETUP=1
        '';
      };

      packages.${system} =
        let
          # Bare SwiftPM products: the executables, their resource bundle, and
          # the NowPlaying dylib. MediaController loads the dylib from the
          # executable's own directory when there is no .app around it, so all
          # of them sit in $out/bin.
          bare = pkgs.stdenvNoCC.mkDerivation {
            pname = "omniwm";
            inherit
              version
              swiftpmDeps
              nativeBuildInputs
              buildInputs
              ;
            src = omniwm;

            # `@Entry` needs SwiftUI's SwiftUIMacros plugin, which ships only
            # inside Xcode's platform directory (not in the snapshot toolchain,
            # not in nixpkgs' apple-sdk). The patch expands those six entries
            # into the EnvironmentKey boilerplate the macro generates.
            patches = [ ./entry-macro.patch ];

            # The Makefile's `build` target, without the Makefile. The phases
            # are the standard nix ones; the bodies live in `phasesFile` so the
            # devshell runs exactly the same code. The wrappers are
            # subprocesses, though, so the SDK environment has to be exported by
            # the phase itself.
            configurePhase = ''
              runHook preConfigure

              # The nix source copy is read-only, and omniwmConfigurePhase links
              # into it with `ln -fns`.
              chmod -R u+w .
              export HOME=$TMPDIR

              ${exportSdkEnv}
              '${omniwmConfigurePhase}/bin/omniwmConfigurePhase'

              runHook postConfigure
            '';

            buildPhase = ''
              runHook preBuild

              ${exportSdkEnv}
              '${omniwmBuildPhase}/bin/omniwmBuildPhase'

              runHook postBuild
            '';

            installPhase = ''
              runHook preInstall

              ${exportSdkEnv}
              BIN="$('${omniwmBuildPhase}/bin/omniwmBuildPhase' --show-bin-path)"
              mkdir -p "$out/bin"

              cp "$BIN/OmniWM" "$BIN/omniwmctl" "$out/bin/"
              cp -r "$BIN/OmniWM_OmniWM.bundle" "$out/bin/"
              cp "$BIN/libOmniWMNowPlaying.dylib" "$out/bin/"

              runHook postInstall
            '';
          };

          # The Finder-launchable bundle, assembled the way
          # Scripts/package-app.sh does it. Left unsigned: the Nix sandbox has
          # no login-keychain access, so a local identity can only be applied
          # afterwards by copying the .app out of the store and signing it.
          app = pkgs.stdenvNoCC.mkDerivation {
            pname = "omniwm-app";
            inherit version;

            dontUnpack = true;
            dontConfigure = true;
            dontBuild = true;
            dontFixup = true;

            installPhase = ''
              runHook preInstall

              APP="$out/Applications/OmniWM.app"
              mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"

              cp '${bare}/bin/OmniWM' "$APP/Contents/MacOS/OmniWM"
              cp '${bare}/bin/omniwmctl' "$APP/Contents/MacOS/omniwmctl"
              cp '${omniwm}/Info.plist' "$APP/Contents/Info.plist"
              cp '${omniwm}/Resources/AppIcon.icns' "$APP/Contents/Resources/AppIcon.icns"
              cp -r '${bare}/bin/OmniWM_OmniWM.bundle' "$APP/Contents/Resources/"
              cp '${bare}/bin/libOmniWMNowPlaying.dylib' "$APP/Contents/Frameworks/"

              # The app resolves localizations from Contents/Resources/*.lproj;
              # SwiftPM nests them in its resource bundle, so hoist them the way
              # `localization.py package` does.
              shopt -s nullglob
              for lproj in '${bare}/bin/OmniWM_OmniWM.bundle/Contents/Resources/'*.lproj; do
                cp -r "$lproj" "$APP/Contents/Resources/"
              done

              mkdir -p "$APP/Contents/Resources/Licenses"
              cp '${omniwm}/Resources/Licenses/'*.txt "$APP/Contents/Resources/Licenses/"
              cp '${omniwm}/Sources/OmniWMLuau/LICENSE.txt' '${omniwm}/Sources/OmniWMLuau/lua_LICENSE.txt' \
                "$APP/Contents/Resources/Licenses/"

              # `programs.omniwm` puts this package on PATH, so expose
              # the executables in $out/bin as nixpkgs' omniwm package
              # does. The activation signing step reads the entitlements
              # from $out.
              mkdir -p "$out/bin"
              ln -s "$APP/Contents/MacOS/OmniWM" "$out/bin/OmniWM"
              ln -s "$APP/Contents/MacOS/omniwmctl" "$out/bin/omniwmctl"
              cp '${omniwm}/OmniWM.entitlements' "$out/OmniWM.entitlements"

              runHook postInstall
            '';
          };

        in
        {
          default = app;
          inherit
            bare
            app
            ;
        };
    };
}
