{
  lib,
  stdenv,
  fetchurl,
  dpkg,
  autoPatchelfHook,
  wrapGAppsHook3,
  cairo,
  gdk-pixbuf,
  glib,
  glib-networking,
  gtk3,
  libayatana-appindicator,
  libgcc,
  libsoup_3,
  openssl,
  webkitgtk_4_1,
}:
let
  version = "0.9.6-hotfix.7";
in
stdenv.mkDerivation {
  pname = "little-genius";
  inherit version;

  # The AppImage carries its own Ubuntu WebKit build; taking the .deb keeps
  # cairo/gtk3/libsoup/webkitgtk from nixpkgs instead.
  src = fetchurl {
    url = "https://api.avakot.org/lg/dl/deb/${version}";
    hash = "sha256-IWrIxc4evqrPTge0zDXUrLAmJhClGULr1HMcDxodEKY=";
  };

  nativeBuildInputs = [
    dpkg
    autoPatchelfHook
    wrapGAppsHook3
  ];

  buildInputs = [
    cairo
    gdk-pixbuf
    glib
    # GIO's TLS backend: without it libsoup fails every https fetch with
    # "TLS support is not available" and the webviews render imageless.
    glib-networking
    gtk3
    libgcc
    libsoup_3
    openssl
    webkitgtk_4_1
  ];

  # Loaded with dlopen(), so autoPatchelfHook cannot see it: the app aborts at
  # startup without it.
  runtimeDependencies = [ libayatana-appindicator ];

  unpackPhase = "dpkg-deb -x $src .";

  installPhase = ''
    runHook preInstall
    mkdir -p $out/bin $out/share
    cp -a usr/bin/. $out/bin/
    cp -a usr/share/. $out/share/
    runHook postInstall
  '';

  preFixup = ''
    gappsWrapperArgs+=(
      # The Wayland backend crashes the WebKit view (tauri-apps/tauri#8541).
      --set-default GDK_BACKEND x11
      # The app otherwise disables WebKit's DMA-BUF renderer itself, which costs
      # a full-window copy per frame and pins a core while the UI is on screen.
      --set-default WEBKIT_DISABLE_DMABUF_RENDERER 0
    )
  '';

  meta = {
    description = "Soulframe companion app with live inventory sync";
    homepage = "https://lg.avakot.org";
    maintainers = [ lib.maintainers.jocelynthode ];
    platforms = [ "x86_64-linux" ];
    sourceProvenance = with lib.sourceTypes; [ binaryNativeCode ];
    mainProgram = "little-genius";
  };
}
