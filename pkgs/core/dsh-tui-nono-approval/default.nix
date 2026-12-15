{ stdenv }:
stdenv.mkDerivation {
  pname = "dsh-tui-nono-approval";
  version = "0.1.0";

  src = ./.;

  dontConfigure = true;
  dontBuild = true;

  installPhase = ''
    runHook preInstall
    install -Dm644 index.js "$out/share/dsh-tui-nono-approval/index.js"
    runHook postInstall
  '';
}
