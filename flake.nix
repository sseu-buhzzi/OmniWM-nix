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

      # Direct tools of `make build`:
      #   Scripts/ghostty-preflight.sh -> lipo, shasum, awk, dirname
      #   swift build                  -> swift + swiftpm, git (dependency fetch)
      tools = with pkgs; [
        swift
        swiftpm
        cctools
        perl
        git
        coreutils
        gawk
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

        swift build --arch arm64

        runHook postBuild
      '';
    in
    {
      devShells.${system}.default = pkgs.mkShellNoCC {
        packages = tools;
      };

      # Equivalent to entering the devshell and running the build procedure.
      # Not expected to succeed: the checkout needs a Swift 6.5 toolchain and
      # network for its SwiftPM dependency.
      packages.${system}.default = pkgs.stdenvNoCC.mkDerivation {
        pname = "omniwm-build";
        version = "unstable";

        src = omniwm;

        nativeBuildInputs = tools;

        dontConfigure = true;
        buildPhase = buildScript;
        installPhase = "mkdir -p $out";
      };
    };
}
