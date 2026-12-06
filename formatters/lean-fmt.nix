{
  lib,
  stdenv,
  fetchFromGitHub,
  lean4,
}:
stdenv.mkDerivation (finalAttrs: {
  pname = "lean-fmt";
  version = "4.35.0";

  src = fetchFromGitHub {
    owner = "jcreinhold";
    repo = "lean-fmt";
    tag = "v${finalAttrs.version}";
    hash = "sha256-jIgeAE5km36uFre/EPymroFNSt2ixM7v7qrM13QBD7g=";
  };

  nativeBuildInputs = [lean4];

  buildPhase = ''
    runHook preBuild
    export HOME="$TMPDIR"
    lake build lean-fmt artifactExtractor
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    install -Dm755 .lake/build/bin/lean-fmt "$out/bin/lean-fmt"
    install -Dm755 .lake/build/bin/lean-fmt-artifact-extract "$out/bin/lean-fmt-artifact-extract"
    runHook postInstall
  '';

  meta = {
    description = "Code formatter and linter for Lean 4";
    homepage = "https://github.com/jcreinhold/lean-fmt";
    license = lib.licenses.asl20;
    mainProgram = "lean-fmt";
    platforms = lean4.meta.platforms;
  };
})
