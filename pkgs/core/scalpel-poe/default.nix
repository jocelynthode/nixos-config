{
  bash,
  buildNpmPackage,
  fetchFromGitHub,
  fetchurl,
  grim,
  lib,
  libx11,
  libxcb,
  libxext,
  libxfixes,
  libxrandr,
  libxrender,
  libxt,
  libxtst,
  makeWrapper,
  niri,
  node-gyp,
  nodejs_22,
  pkgs,
  python3,
  stdenv,
}:

let
  version = "1.1.1-rc4-unstable-2026-12-30";

  src = fetchFromGitHub {
    owner = "scalpelpoe";
    repo = "scalpel";
    rev = "c026b48a45e297f6efe8ea07ad44ef815551c5c6";
    hash = "sha256-UPx5DxQ8PHNs//9qd0XZ2Dk6Nr97MdtXshry73wx2a8=";
  };

  electron =
    pkgs.callPackage "${pkgs.path}/pkgs/development/tools/electron/binary/generic.nix" { } "32.3.3"
      {
        "x86_64-linux" = "sha256-Dh8VQEkuSOO4gF+HxQlsO5mZXEwbWB7lfpyDZTi66BM=";
        headers = "sha256-Kl3wdfmRbmSo4pC+yxV91O11GqScmvY11059QB2iVI0=";
      };

  messageFormatPlugin = fetchurl {
    url = "https://cdn.jsdelivr.net/npm/@inlang/plugin-message-format@4/dist/index.js";
    hash = "sha256-4HWYlGjFzgggrAAwBEpkWjyXmYc0ixZXuK9tcWtq1wQ=";
  };

  runtimeLibs = [
    libx11
    libxcb
    libxext
    libxfixes
    libxrandr
    libxrender
    libxt
    libxtst
    stdenv.cc.cc.lib
  ];
in
buildNpmPackage {
  pname = "scalpel-poe";
  inherit version src;

  npmDepsHash = "sha256-8zUgrzJMD3qVIQCxEpqBh47UMaM6UbrgCW8ZYRiJzI0=";
  makeCacheWritable = true;
  nodejs = nodejs_22;

  patches = [
    ./0001-niri-backend.patch
    ./0002-layout-aware-key-injection.patch
    ./0003-niri-focus-handoff.patch
  ];

  postPatch = ''
    cp ${messageFormatPlugin} message-format-plugin.js
    substituteInPlace project.inlang/settings.json \
      --replace-fail 'https://cdn.jsdelivr.net/npm/@inlang/plugin-message-format@4/dist/index.js' './message-format-plugin.js'
  '';

  env = {
    ELECTRON_SKIP_BINARY_DOWNLOAD = "1";
    SHARP_IGNORE_GLOBAL_LIBVIPS = "1";
    NODE_ENV = "development";
    CFLAGS = "-Wno-error=incompatible-pointer-types";
    CXXFLAGS = "-Wno-error=incompatible-pointer-types";
  };

  npmRebuildFlags = [ "--ignore-scripts" ];
  dontPatchELF = true;

  nativeBuildInputs = [
    makeWrapper
    node-gyp
    python3
  ];

  buildInputs = runtimeLibs;

  preBuild = ''
    patch -p1 < patches/uiohook-napi+1.5.4.patch

    export HOME=$TMPDIR
    export XDG_CACHE_HOME=$TMPDIR/cache
    mkdir -p "$XDG_CACHE_HOME"

    nodeGyp=${node-gyp}/lib/node_modules/node-gyp/bin/node-gyp.js

    pushd node_modules/electron-overlay-window
    ${nodejs_22}/bin/node "$nodeGyp" rebuild --nodedir=${electron.headers}
    popd

    pushd node_modules/uiohook-napi
    rm -rf prebuilds
    ${nodejs_22}/bin/node "$nodeGyp" rebuild --nodedir=${electron.headers}
    popd
  '';

  installPhase = ''
    runHook preInstall

    ./node_modules/.bin/electron-builder --linux dir --x64 --publish never \
      -c.npmRebuild=false \
      -c.electronDist=${electron.dist} \
      -c.electronVersion=${electron.version}

    mkdir -p $out/libexec/scalpel-poe
    cp -a dist/linux-unpacked/. $out/libexec/scalpel-poe/

    makeWrapper $out/libexec/scalpel-poe/scalpel $out/bin/scalpel-poe \
      --set XDG_SESSION_TYPE x11 \
      --add-flags "--ozone-platform=x11" \
      --prefix PATH : ${
        lib.makeBinPath [
          bash
          grim
          niri
        ]
      } \
      --prefix LD_LIBRARY_PATH : ${lib.makeLibraryPath runtimeLibs}

    install -Dm644 resources/icon.png $out/share/icons/hicolor/256x256/apps/scalpel-poe.png
    mkdir -p $out/share/applications
    cat > $out/share/applications/scalpel-poe.desktop <<'EOF'
    [Desktop Entry]
    Name=Scalpel
    Comment=Path of Exile's First Fourth-Party Tool
    Exec=scalpel-poe %U
    Terminal=false
    Type=Application
    Icon=scalpel-poe
    StartupWMClass=scalpel
    Categories=Game;
    EOF

    runHook postInstall
  '';

  meta = {
    description = "Path of Exile overlay for price checking, filter editing and more";
    homepage = "https://github.com/scalpelpoe/scalpel";
    changelog = "https://github.com/scalpelpoe/scalpel/releases/tag/v1.1.1-rc4";
    license = lib.licenses.agpl3Only;
    sourceProvenance = with lib.sourceTypes; [
      fromSource
      binaryNativeCode
    ];
    maintainers = [ lib.maintainers.jocelynthode ];
    platforms = [ "x86_64-linux" ];
    mainProgram = "scalpel-poe";
  };
}
