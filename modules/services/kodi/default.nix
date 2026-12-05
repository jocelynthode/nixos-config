{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.aspects.services.kodi;

  # Kodi must be built from this flake's `pkgs`, not `pkgs-stable`: kodi-gbm
  # dlopens the system graphics stack (/run/opengl-driver: mesa/gbm backend,
  # libgallium and the VAAPI driver). A pkgs-stable build links glibc 2.42,
  # while those drivers are built against the unstable glibc, so
  # gbm_create_device() fails with ENOENT and kodi exits with
  # "unable to init windowing system" before any GUI appears.
  kodi-gbm =
    let
      base = pkgs.kodi-gbm.override {
        inherit (pkgs) ffmpeg;
        x11Support = false;
      };

      libdvdcss-src = pkgs.fetchurl {
        url = "https://mirrors.kodi.tv/build-deps/sources/libdvdcss-1.5.0.tar.bz2";
        hash = "sha256-8gSp2KyKhBQJXVVjc+Wvm5W7fMcr8UZ9k2pIyWHoxHQ=";
      };

      libdvdread-src = pkgs.fetchurl {
        url = "https://mirrors.kodi.tv/build-deps/sources/libdvdread-7.0.1.tar.bz2";
        hash = "sha256-tp902c7qHtFztXneupn2acLLQvP9BtfSOzP/IiqmN2M=";
      };

      libdvdnav-src = pkgs.fetchurl {
        url = "https://mirrors.kodi.tv/build-deps/sources/libdvdnav-7.0.0.tar.bz2";
        hash = "sha256-E2PN+vbpLAtXRXkpm1SA9YZ/symJRRRooo8/QC7Eh4c=";
      };

      # Kodi 22.x needs SWIG >= 4.5.0 for its Python bindings, newer than the
      # swig in this nixpkgs.  Upstream nixpkgs is moving to 4.5.x in
      # NixOS/nixpkgs#554403; pin the release kodi's binding tests target.
      swig = pkgs.swig.overrideAttrs (_: {
        version = "4.5.0";
        src = pkgs.fetchFromGitHub {
          owner = "swig";
          repo = "swig";
          rev = "v4.5.0";
          hash = "sha256-NXN3Zx66PNpYNuFVCalHymb/GW0cUi5drjIXNOVMgb8=";
        };
      });
    in
    base.overrideAttrs (old: {
      version = "22.0rc2";
      kodiReleaseName = "Piers";

      src = pkgs.fetchFromGitHub {
        owner = "xbmc";
        repo = "xbmc";
        rev = "22.0rc2-Piers";
        hash = "sha256-Y5oJ7QMp6n2y4IxtTxgWO1Zgmcd+1B+4mNtRPODPwkk=";
      };

      patches = [ ];

      libdvdcss = libdvdcss-src;
      libdvdread = libdvdread-src;
      libdvdnav = libdvdnav-src;

      nativeBuildInputs = (old.nativeBuildInputs or [ ]) ++ [
        pkgs.libsysprof-capture
        pkgs.sysprof.dev
        pkgs.pcre2.dev
        pkgs.nlohmann_json
        pkgs.meson
        pkgs.ninja
      ];

      buildInputs = (old.buildInputs or [ ]) ++ [
        pkgs.crossguid
        pkgs.exiv2
      ];

      # 22.x builds the DVD libraries from source with ExternalProject and reads
      # the tarball location from <MODULE>_URL (uppercase). 21.x used the
      # lowercase libdvdcss_URL-style variables, so drop those from the
      # inherited 21.3 flags to avoid unused-variable warnings.  The inherited
      # SWIG path is dropped too; see the 4.5.0 build above.
      cmakeFlags =
        lib.filter (f: !(lib.hasPrefix "-Dlibdvd" f) && !(lib.hasPrefix "-DSWIG_EXECUTABLE" f)) (
          old.cmakeFlags or [ ]
        )
        ++ [
          "-DLIBDVDCSS_URL=${libdvdcss-src}"
          "-DLIBDVDREAD_URL=${libdvdread-src}"
          "-DLIBDVDNAV_URL=${libdvdnav-src}"
          "-DSWIG_EXECUTABLE=${lib.getExe swig}"
          "-DLIBXSLT_LIBRARY=${lib.getLib pkgs.libxslt}/lib/libxslt.so"
          "-DLIBXSLT_INCLUDE_DIR=${lib.getDev pkgs.libxslt}/include"
        ];

      # Adding ninja to nativeBuildInputs switches the cmake hook to the Ninja
      # generator, so the inherited 21.3 checkPhase (which shells out to make)
      # has to be adapted.
      checkPhase =
        lib.replaceString "make -j $NIX_BUILD_CORES kodi-test"
          "${lib.getExe pkgs.ninja} -j $NIX_BUILD_CORES kodi-test"
          old.checkPhase;
    });

  kodiPkg = if cfg.plugins == [ ] then kodi-gbm else kodi-gbm.withPackages (_: cfg.plugins);

  # Ensure kodi starts after power to tv is on
  kodiSession = pkgs.writeShellScript "kodi-session" ''
    PATH=${lib.makeBinPath [ pkgs.coreutils ]}
    set -u

    display_connected() {
      for status in /sys/class/drm/card*-*/status; do
        [ -r "$status" ] || continue
        [ "$(<"$status")" = connected ] && return 0
      done
      return 1
    }

    while true; do
      if ! display_connected; then
        echo "kodi-session: no connected display, waiting"
        until display_connected; do sleep 2; done
        echo "kodi-session: display connected"
      fi
      ${kodiPkg}/bin/kodi-standalone
      echo "kodi-session: kodi exited ($?), restarting in 5s"
      sleep 5
    done
  '';
in
{
  options.aspects.services.kodi = {
    enable = lib.mkEnableOption "kodi";

    openFirewall = lib.mkOption {
      type = lib.types.bool;
      default = true;
    };

    plugins = lib.mkOption {
      type = lib.types.listOf lib.types.package;
      default = [ ];
    };
  };

  config = lib.mkIf cfg.enable {
    aspects.base.backup.includePaths = [ "/var/lib/kodi" ];

    aspects.base.persistence.systemPaths = [
      {
        directory = "/var/lib/kodi";
        user = "kodi";
        group = "kodi";
      }
    ];

    environment.systemPackages = [ kodiPkg ];

    users.users.kodi = {
      isSystemUser = true;
      home = "/var/lib/kodi";
      createHome = true;
      group = "kodi";
      extraGroups = [
        "input"
        "video"
        "audio"
        "media"
      ];
    };

    users.groups.kodi = { };

    # greetd owns tty1 for the kodi session (it Conflicts with
    # getty@tty1.service), so there is deliberately no getty autologin.
    services.greetd = {
      enable = true;
      settings = {
        initial_session = {
          command = "${kodiSession}";
          user = "kodi";
        };
        default_session = {
          command = "${pkgs.greetd}/bin/agreety --cmd ${pkgs.bash}/bin/bash";
        };
      };
    };

    # greetd runs initial_session only while /run/greetd.run is absent (it uses
    # that runfile to tell a first start after boot from a restart), so a plain
    # `systemctl restart greetd` would land on the agreety greeter instead of
    # kodi. Drop the runfile on every start.
    systemd.services.greetd.serviceConfig.ExecStartPre =
      "${lib.getExe' pkgs.coreutils "rm"} -f /run/greetd.run";

    networking.firewall = lib.mkIf cfg.openFirewall {
      allowedTCPPorts = [
        8088 # HTTP interface
        9090 # JSON-RPC
      ];
      allowedUDPPorts = [
        1900 # UPnP / SSDP Discovery
        3702 # WS-Discovery
        9777 # Event server
      ];
    };

    services.pulseaudio.enable = false;
    services.pipewire.enable = false;

    hardware.graphics.enable = true;
  };
}
