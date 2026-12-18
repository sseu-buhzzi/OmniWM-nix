{
  description = "Minimal OmniWM build flake: devshell and source build";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

    # One input supplies both the checkout and the pinned GhosttyKit.xcframework.
    # Build a modified checkout with:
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

      # Direct tools of `make build`:
      #   Scripts/ghostty-preflight.sh -> lipo, shasum, awk, dirname
      #   swift build                  -> swift + swiftpm, git (dependency fetch)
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
        apple-sdk_27
      ];

      ghosttykit = omniwm.packages.${system}.ghosttykit;

      # The Makefile's `build` target, without the Makefile: link the pinned
      # GhosttyKit (what `make setup` does), verify it, then run SwiftPM.
      buildScript = ''
        runHook preBuild

        chmod -R u+w .
        mkdir -p Frameworks
        ln -fns ${ghosttykit} Frameworks/GhosttyKit.xcframework

        ./Scripts/ghostty-preflight.sh verify

        export LIBRARY_PATH="$(./Scripts/ghostty-preflight.sh print-library-dir)''${LIBRARY_PATH:+:''${LIBRARY_PATH}}"
        export HOME=$TMPDIR

        swift build --arch arm64 --disable-sandbox

        runHook postBuild
      '';
    in
    {
      devShells.${system}.default = pkgs.mkShellNoCC {
        packages = nativeBuildInputs;
        inherit buildInputs;
      };

      # Equivalent to entering the devshell and running the build procedure.
      # Not expected to succeed: the checkout needs a Swift 6.5 toolchain and
      # network for its SwiftPM dependency.
      packages.${system}.default = pkgs.stdenvNoCC.mkDerivation {
        pname = "omniwm-build";
        inherit version swiftpmDeps nativeBuildInputs buildInputs;
        src = omniwm;

        dontConfigure = true;
        buildPhase = buildScript;
        installPhase = "mkdir -p $out";
      };
    };
}
