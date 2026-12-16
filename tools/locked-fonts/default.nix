{
  lib,
  pkgs,
}:
pkgs.stdenvNoCC.mkDerivation {
  pname = "locked-fonts-v3";
  version = "3.0.0";

  dontUnpack = true;
  dontBuild = true;

  installPhase = ''
    runHook preInstall

    install -d $out/share/fonts/truetype $out/share/fonts/opentype
    install -m644 ${./files}/*.ttf $out/share/fonts/truetype/
    install -m644 ${./files}/*.otf $out/share/fonts/opentype/

    runHook postInstall
  '';

  meta = {
    description = "Locked v3 thesis font suite (Goeist, Gelasio, Solway, XCharter Math Rounded, LXGW WenKai, Baloo, and alternates)";
    license = lib.licenses.ofl;
    platforms = lib.platforms.all;
  };
}
