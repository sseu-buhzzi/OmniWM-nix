{
  cpio,
  fetchurl,
  pbzx,
  stdenvNoCC,
  xar,
}:

let
  date = "2026-12-01";
  snapshot = "swift-DEVELOPMENT-SNAPSHOT-${date}-a";
in
stdenvNoCC.mkDerivation {
  pname = "swift";
  version = "6.5-dev-${date}";

  src = fetchurl {
    url = "https://download.swift.org/development/xcode/${snapshot}/${snapshot}-osx.pkg";
    hash = "sha256-ahf/U3eIWSa6undkIxgOR5VAu5M3oqOKVVGfd3UnODo=";
  };
  nativeBuildInputs = [
    xar
    pbzx
    cpio
  ];

  dontStrip = true;
  dontPatch = true;
  dontFixup = true;

  unpackPhase = ''
    runHook preUnpack

    mkdir pkg.d payload.d
    (
      cd pkg.d
      xar -xf "$src"
    )
    gzip -dc "pkg.d/${snapshot}-osx-package.pkg/Payload" | (
      cd payload.d
      cpio -dim --no-absolute-filenames
    )

    runHook postUnpack
  '';
  installPhase = ''
    runHook preInstall

    mkdir -p "$out"
    cp -a payload.d/usr "$out"
    ln -rs "$out/usr/bin" "$out"

    runHook postInstall
  '';
}
