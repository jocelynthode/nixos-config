{
  config,
  lib,
  niri,
  pkgs,
  ...
}:
let
  cfg = config.aspects.graphical.niri;

  # v0.8.2 (the version in nixpkgs) closes override-redirect popups instantly,
  # which breaks Steam context menus. Fixed upstream after the release, so build
  # from the commit that fixes it until a new version is tagged.
  # https://github.com/Supreeeme/xwayland-satellite/issues/503
  xwaylandSatelliteSrc = pkgs.fetchFromGitHub {
    owner = "Supreeeme";
    repo = "xwayland-satellite";
    rev = "add2795134593faafce60e404a0a75df68e9ee0c";
    hash = "sha256-0TxfMgqW0/BLD4M942c5DCKYrtPvzsPJwvdcco4LQUM=";
  };

  xwaylandSatellite = pkgs.xwayland-satellite.overrideAttrs (_: {
    version = "0.8.2-unstable-2026-09-09";
    src = xwaylandSatelliteSrc;
    # buildRustPackage takes `cargoHash` from its own argument set instead of
    # `finalAttrs`, so `overrideAttrs` cannot change it: hash the vendored
    # crates (Cargo.lock changed upstream too) and set `cargoDeps` instead.
    cargoDeps = pkgs.rustPlatform.fetchCargoVendor {
      pname = "xwayland-satellite";
      version = "0.8.2-unstable-2026-09-09";
      src = xwaylandSatelliteSrc;
      hash = "sha256-s1gl9eR6Mt2QLrhfcowstPFjzwE/lz4PJhJzWYHoIHg=";
    };
  });
in
{
  imports = [
    niri.nixosModules.niri
  ];

  options.aspects.graphical.niri = {
    enable = lib.mkEnableOption "niri";
    workspaces = lib.mkOption {
      default = { };
      example = {
        "01" = {
          name = "browser";
          open-on-output = "DP-1";
        };
      };
    };
    outputs = lib.mkOption {
      default = { };
      description = "Per-output niri settings (e.g. variable-refresh-rate).";
    };
  };

  config = lib.mkIf cfg.enable (
    let
      niriSession = lib.getExe' config.programs.niri.package "niri-session";
    in
    {
      programs.uwsm = {
        enable = true;
        waylandCompositors.niri = {
          prettyName = "niri";
          comment = "niri compositor managed by UWSM";
          binPath = niriSession;
        };
      };

      niri-flake.cache.enable = false;
      programs.niri = {
        enable = true;
        package = pkgs.niri;
      };

      environment.systemPackages = with pkgs; [
        qt5.qtwayland
        qt6.qtwayland
        xwaylandSatellite
      ];

      environment.sessionVariables = {
        GDK_BACKEND = "wayland";
        QT_QPA_PLATFORM = "wayland;xcb";
        CLUTTER_BACKEND = "wayland";
        LIBSEAT_BACKEND = "logind";
        NIXOS_OZONE_WL = "1";
        _JAVA_AWT_WM_NONREPARENTING = "1";
        XKB_DEFAULT_LAYOUT = config.services.xserver.xkb.layout;
        XKB_DEFAULT_VARIANT = config.services.xserver.xkb.variant;
      };

      services.displayManager.regreet = {
        enable = true;
      };

      home-manager.users.jocelyn =
        {
          osConfig,
          ...
        }:
        {
          home.packages = [
            pkgs.imv
            pkgs.waypipe
            pkgs.wl-clipboard
            pkgs.ydotool
          ];

          programs.niri = {
            settings =
              let
                noctaliaMsg = [
                  "noctalia"
                  "msg"
                ];
                uwsmApp = [
                  "uwsm"
                  "app"
                  "--"
                ];
              in
              {
                prefer-no-csd = true;

                debug = {
                  # Allows notification actions and window activation from Noctalia.
                  honor-xdg-activation-with-invalid-serial = true;
                };

                hotkey-overlay = {
                  skip-at-startup = true;
                  hide-not-bound = true;
                };
                inherit (osConfig.aspects.graphical.niri) workspaces outputs;
                spawn-at-startup = [
                  # {
                  #   argv = [ "noctalia" ];
                  # }
                  {
                    argv = uwsmApp ++ [
                      "kitty"
                    ];
                  }
                  {
                    argv = uwsmApp ++ [
                      "firefox"
                    ];
                  }
                  {
                    argv = uwsmApp ++ [
                      "thunderbird"
                    ];
                  }
                  {
                    argv = uwsmApp ++ [
                      "feishin"
                    ];
                  }
                  {
                    argv = uwsmApp ++ [
                      "signal-desktop"
                    ];
                  }
                  {
                    argv = uwsmApp ++ [
                      "bitwarden"
                    ];
                  }
                ]
                ++ lib.optional config.aspects.games.steam.enable {
                  argv = uwsmApp ++ [
                    "steam"
                  ];
                };
                input = {
                  focus-follows-mouse.enable = true;
                  keyboard = {
                    xkb = {
                      layout = "fr,us";
                      variant = "ergol,";
                    };
                  };
                };
                gestures = {
                  hot-corners.enable = false;
                };
                layout = {
                  gaps = 12;
                  struts = {
                    top = 39;
                  };
                  border = {
                    active = {
                      color = config.lib.stylix.colors.withHashtag.base0E;
                    };
                  };

                  default-column-width = {
                    proportion = 1.0 / 2.0;
                  };

                  preset-column-widths = [
                    { proportion = 1.0 / 3.0; }
                    { proportion = 1.0 / 2.0; }
                    { proportion = 2.0 / 3.0; }
                    { proportion = 3.0 / 3.0; }
                  ];

                  preset-window-heights = [
                    { proportion = 1.0 / 3.0; }
                    { proportion = 1.0 / 2.0; }
                    { proportion = 2.0 / 3.0; }
                    { proportion = 3.0 / 3.0; }
                  ];
                };

                layer-rules = [
                  {
                    matches = [
                      { namespace = ".*notifications.*"; }
                    ];
                    block-out-from = "screen-capture";
                  }
                ];
                window-rules = [
                  {
                    matches = [
                      { app-id = "^xdg-desktop-portal-gtk$"; }
                      { app-id = "^xdg-desktop-portal-gnome$"; }
                    ];
                    open-floating = true;
                  }
                  {
                    matches = [
                      {
                        app-id = "kitty";
                        at-startup = true;
                      }
                    ];
                    open-on-workspace = "terminal";
                    open-maximized = true;
                  }
                  # {
                  #   matches = [
                  #     {
                  #       app-id = "kitty";
                  #     }
                  #   ];
                  #   background-effect = {
                  #     blur = true;
                  #   };
                  # }
                  {
                    matches = [
                      {
                        app-id = "firefox";
                        at-startup = true;
                      }
                      { app-id = "Bitwarden"; }
                    ];
                    open-on-workspace = "browser";
                    open-maximized = true;
                  }
                  {
                    matches = [
                      { app-id = "thunderbird"; }
                    ];
                    open-on-workspace = "mail";
                    open-maximized = true;
                  }
                  {
                    matches = [
                      { app-id = "feishin"; }
                    ];
                    open-on-workspace = "music";
                    open-maximized = true;
                    # background-effect = {
                    #   blur = true;
                    # };
                  }
                  {
                    matches = [
                      { app-id = "signal"; }
                    ];
                    open-on-workspace = "messenger";
                    block-out-from = "screen-capture";
                    open-maximized = true;
                  }
                  {
                    matches = [
                      { app-id = "vesktop"; }
                      { app-id = "slack"; }
                      { app-id = "info.mumble.Mumble"; }
                      { app-id = "element"; }
                    ];
                    open-on-workspace = "chat";
                    open-maximized = true;
                  }
                  {
                    matches = [
                      { app-id = "steam"; }
                    ];
                    open-on-workspace = "game";
                  }
                  {
                    matches = [
                      {
                        is-window-cast-target = true;
                      }
                    ];
                    focus-ring = {
                      active.color = "#ff2200";
                      inactive.color = config.lib.stylix.colors.withHashtag.base09;
                    };
                    border = {
                      inactive.color = config.lib.stylix.colors.withHashtag.base09;
                      active.color = "#ff2200";
                    };
                    shadow = {
                      color = "#ff2200";
                    };
                    tab-indicator = {
                      active.color = "#ff2200";
                      inactive.color = config.lib.stylix.colors.withHashtag.base09;
                    };
                  }
                ];

                binds = {
                  "Mod+Return".action.spawn = [
                    (lib.getExe config.programs.uwsm.package)
                    "app"
                    "--"
                    (lib.getExe pkgs.kitty)
                  ];

                  "Mod+n".action.spawn = noctaliaMsg ++ [
                    "panel-toggle"
                    "launcher"
                  ];

                  "Mod+q".action.focus-workspace = "browser";
                  "Mod+c".action.focus-workspace = "terminal";
                  "Mod+o".action.focus-workspace = "mail";
                  "Mod+p".action.focus-workspace = "game";
                  "Mod+w".action.focus-workspace = "extra";
                  "Mod+j".action.focus-workspace = "secondary";
                  "Mod+m".action.focus-workspace = "chat";
                  "Mod+d".action.focus-workspace = "music";
                  "Mod+y".action.focus-workspace = "messenger";

                  "Mod+Shift+q".action.move-window-to-workspace = "browser";
                  "Mod+Shift+c".action.move-window-to-workspace = "terminal";
                  "Mod+Shift+o".action.move-window-to-workspace = "mail";
                  "Mod+Shift+p".action.move-window-to-workspace = "game";
                  "Mod+Shift+w".action.move-window-to-workspace = "extra";
                  "Mod+Shift+j".action.move-window-to-workspace = "secondary";
                  "Mod+Shift+m".action.move-window-to-workspace = "chat";
                  "Mod+Shift+d".action.move-window-to-workspace = "music";
                  "Mod+Shift+y".action.move-window-to-workspace = "messenger";

                  "Mod+Left".action.focus-column-left = [ ];
                  "Mod+Right".action.focus-column-right = [ ];
                  "Mod+Up".action.focus-window-up = [ ];
                  "Mod+Down".action.focus-window-down = [ ];

                  "Mod+Shift+Left".action.move-column-left = [ ];
                  "Mod+Shift+Right".action.move-column-right = [ ];
                  "Mod+Shift+Up".action.move-workspace-up = [ ];
                  "Mod+Shift+Down".action.move-workspace-down = [ ];

                  "Mod+comma".action.consume-window-into-column = [ ];
                  "Mod+period".action.expel-window-from-column = [ ];

                  "Mod+z".action.set-column-width = [ "-10%" ];
                  "Mod+v".action.set-column-width = [ "+10%" ];
                  "Mod+Shift+z".action.set-window-height = [ "-10%" ];
                  "Mod+Shift+v".action.set-window-height = [ "+10%" ];

                  "Mod+r".action.fullscreen-window = [ ];
                  "Mod+Shift+r".action.maximize-column = [ ];
                  "Mod+t".action.toggle-window-floating = [ ];
                  # "Mod+space".action.toggle-overview = [ ];
                  "Mod+space".action = {
                    switch-layout = "next";
                  };
                  "Mod+x".action.close-window = [ ];
                  "Mod+minus".action.expand-column-to-available-width = [ ];
                  "Mod+Shift+minus".action.switch-preset-column-width = [ ];
                  "Mod+Shift+Ctrl+minus".action.switch-preset-window-height = [ ];
                  "Mod+k".action.set-dynamic-cast-window = [ ];
                  "Mod+Shift+k".action.set-dynamic-cast-monitor = [ ];
                  # "MouseForward" = {
                  #   repeat = false;
                  #   action = {
                  #     spawn = noctaliaMsg ++ [
                  #       "volume"
                  #       "muteInput"
                  #     ];
                  #
                  #   };
                  # };

                  "Print".action.screenshot = [
                    {
                      show-pointer = false;
                      # write-to-disk = false;
                    }
                  ];
                  "Ctrl+Print".action.screenshot-screen = [
                    {
                      write-to-disk = false;
                    }
                  ];
                  "Alt+Print".action.screenshot-window = [
                    {
                      write-to-disk = false;
                    }
                  ];

                  "Mod+a".action.spawn = [
                    (lib.getExe config.programs.uwsm.package)
                    "app"
                    "--"
                    (lib.getExe pkgs.wofi-ykman)
                  ];

                  "Mod+e".action.spawn = noctaliaMsg ++ [
                    "panel-toggle"
                    "session"
                  ];

                  "XF86AudioMute".action.spawn = noctaliaMsg ++ [
                    "mic-mute"
                  ];

                  "XF86AudioPlay".action.spawn = noctaliaMsg ++ [
                    "media"
                    "toggle"
                  ];

                  "XF86AudioRaiseVolume".action.spawn = noctaliaMsg ++ [
                    "volume-up"
                  ];

                  "XF86AudioLowerVolume".action.spawn = noctaliaMsg ++ [
                    "volume-down"
                  ];

                  "XF86AudioPrev".action.spawn = noctaliaMsg ++ [
                    "media"
                    "previous"
                  ];

                  "XF86AudioNext".action.spawn = noctaliaMsg ++ [
                    "media"
                    "next"
                  ];

                  "XF86MonBrightnessUp".action.spawn = noctaliaMsg ++ [
                    "brightness-up"
                    "all"
                  ];

                  "XF86MonBrightnessDown".action.spawn = noctaliaMsg ++ [
                    "brightness-down"
                    "all"
                  ];

                };
              };
          };

        };
    }
  );
}
