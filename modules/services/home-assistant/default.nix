{
  config,
  lib,
  pkgs,
  ...
}:
let
  mkAuthProxy = import ../nginx/_auth.nix { inherit lib; };
  # See https://github.com/NixOS/nixpkgs/pull/587352 TODO cleanup
  esphomePackage = pkgs.buildFHSEnv {
    name = "esphome-device-builder";
    inherit (pkgs.esphome-device-builder) meta;
    runScript = lib.getExe pkgs.esphome-device-builder;
    targetPkgs =
      p: with p; [
        zlib
        zstd
        ncurses
        libusb1
        udev
      ];
  };
in
{
  options.aspects.services.home-assistant.enable = lib.mkEnableOption "home-assistant";

  config = lib.mkIf config.aspects.services.home-assistant.enable {
    aspects.base.backup = {
      includePaths = [
        "/var/lib/hass"
        "/var/lib/zigbee2mqtt"
        "/var/lib/mosquitto"
      ];
      excludePaths = [
        "/var/lib/private/esphome/.platformio"
        "/var/lib/private/esphome/.esphome"
      ];
    };

    aspects.base.persistence.systemPaths = [
      {
        directory = "/var/lib/hass";
        user = "hass";
        group = "hass";
      }
      {
        directory = "/var/lib/zigbee2mqtt";
      }
      {
        directory = "/var/lib/mosquitto";
      }
      {
        directory = "/var/lib/esphome";
        user = "esphome";
        group = "esphome";
      }
    ];

    services.nginx.virtualHosts."hass.tekila.ovh" = mkAuthProxy {
      port = 8123;
      extraPaths = {
        "/" = {
          extraConfig = ''
            allow  144.2.64.196/32;
            deny   all;
          '';
        };
      };
    };

    networking.firewall.allowedTCPPorts = [
      8080
      8123
    ];

    catppuccin.home-assistant.enable = false;

    services = {
      esphome = {
        enable = true;
        package = esphomePackage;
        address = "0.0.0.0";
        openFirewall = true;
      };
      mosquitto = {
        enable = true;
        listeners = [
          {
            address = "127.0.0.1";
            acl = [ "topic readwrite #" ];
            settings = {
              allow_anonymous = false;
            };
            users = {
              hass = {
                acl = [
                  "readwrite #"
                ];
                passwordFile = config.sops.secrets."mqtt/hass".path;
              };
              "${config.services.zigbee2mqtt.settings.mqtt.user}" = {
                acl = [
                  "readwrite #"
                ];
                passwordFile = config.sops.secrets."mqtt/zigbee2mqtt".path;
              };
            };
          }
        ];
      };
      zigbee2mqtt = {
        enable = true;
        settings = {
          permit_join = false;
          frontend = true;
          advanced = {
            log_level = "info";
            log_namespaced_levels = {
              "z2m:mqtt" = "warning";
            };
            last_seen = "ISO_8601_local";
          };
          availability = {
            enabled = true;
            active = {
              timeout = 10;
            };
            passive = {
              timeout = 1500;
            };
          };
          device_options = {
            retain = true;
          };
          mqtt = {
            base_topic = "zigbee2mqtt";
            server = "mqtt://localhost:1883";
            user = "zigbee2mqtt";
            password = "!secret password";
          };
          serial = {
            port = "/dev/serial/by-id/usb-Nabu_Casa_SkyConnect_v1.0_0222f2dc9bb3ed11977243aca7669f5d-if00-port0";
            adapter = "ember";
            rtscts = false;
          };
        };
      };
      postgresql = {
        ensureDatabases = [
          "hass"
        ];
        ensureUsers = [
          {
            name = "hass";
            ensureDBOwnership = true;
          }
        ];
      };
      home-assistant = {
        enable = true;
        extraPackages =
          python3Packages: with python3Packages; [
            psycopg2
          ];
        extraComponents = [
          "airvisual"
          "brother"
          "co2signal"
          "dlna_dmr"
          "esphome"
          "homeassistant_sky_connect"
          "ipp"
          "jellyfin"
          "kodi"
          "met"
          "twinkly"
          "upnp"
          "utility_meter"
          "mqtt"
        ];
        customComponents = with pkgs.home-assistant-custom-components; [
          browser-mod
          groupe-e
        ];
        customLovelaceModules = with pkgs.home-assistant-custom-lovelace-modules; [
          mini-graph-card
          mushroom
        ];
        config = {
          recorder = {
            db_url = "postgresql://@/hass";
            purge_keep_days = 30;
          };
          # https://www.home-assistant.io/integrations/default_config/
          default_config = { };
          api = { };
          "automation ui" = "!include automations.yaml";
          sensor = [
            {
              platform = "hddtemp";
              disks = config.hardware.sensor.hddtemp.drives;
            }
          ];
        };
      };
    };

    sops.secrets = {
      "mqtt/hass" = {
        sopsFile = ../../../secrets/${config.networking.hostName}/secrets.yaml;
        owner = "mosquitto";
        restartUnits = [ "mosquitto.service" ];
      };
      "mqtt/zigbee2mqtt" = {
        sopsFile = ../../../secrets/${config.networking.hostName}/secrets.yaml;
        owner = "mosquitto";
        restartUnits = [ "mosquitto.service" ];
      };
      zigbee2mqtt = {
        sopsFile = ../../../secrets/${config.networking.hostName}/secrets.yaml;
        path = "/var/lib/zigbee2mqtt/secret.yaml";
        owner = "${config.systemd.services.zigbee2mqtt.serviceConfig.User}";
        group = "${config.systemd.services.zigbee2mqtt.serviceConfig.Group}";
        restartUnits = [ "zigbee2mqtt.service" ];
      };
      home-assistant = {
        sopsFile = ../../../secrets/${config.networking.hostName}/secrets.yaml;
        owner = "hass";
        path = "/var/lib/hass/secrets.yaml";
        restartUnits = [ "home-assistant.service" ];
      };
    };
  };
}
