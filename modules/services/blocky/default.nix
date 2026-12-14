{
  config,
  lib,
  pkgs,
  ...
}:
{
  options.aspects.services.blocky.enable = lib.mkEnableOption "blocky";

  config =
    let
      allowlist = pkgs.writeText "allowlist.txt" ''
        s.youtube.com
      '';
      denylist = pkgs.writeText "denylist.txt" ''
        # Remove Microsoft VSCode tunnel access
        /^(.+[_.-])?tunnels\.api\.visualstudio\.com/
        /^(.+[_.-])?devtunnels\.ms/

        # LG
        /(^|\.)ibs\.lgappstv\.com/
        /(^|\.)lgsmartad\.com/
        /(^|\.)smartshare\.lgtvsdp\.com/
        /(^|\.)rdx2\.lgtvsdp\.com/
        /^[a-rt-z][a-z]{10,14}$/
        /(^|\.)lgtvcommon\.com/

        # Samsung
        /(^|\.)giraffic\.com$/
        /(^|\.)internetat\.tv$/
        /(^|\.)pavv\.co\.kr$/
        /(^|\.)samsungcloudsolution\.net$/
        /(^|\.)samsungelectronics\.com$/
        /(^|\.)samsungrm\.net$/

        # Vizio
        /(\.|^)tvinteractive\.tv$/

        # Other
        /^api\..*\.hismarttv\.com$/
      '';
    in
    lib.mkIf config.aspects.services.blocky.enable {
      networking = {
        firewall = {
          allowedTCPPorts = [
            53
            853
          ];
          allowedUDPPorts = [ 53 ];
        };
        # Prevent things from not resolving prior to blocky start
        networkmanager.insertNameservers = [
          "94.140.14.140"
          "76.76.2.0"
        ];
      };

      services.nginx = {
        virtualHosts."dns.tekila.ovh" = {
          http2 = false; # CVE-2026-123007
          onlySSL = true;
          enableACME = true;
          locations = {
            "/dns-query" = {
              proxyPass = "https://127.0.0.1:4443/dns-query";
              extraConfig = "access_log off;";
            };
          };
        };
        streamConfig = ''
          server {
            listen 0.0.0.0:853 ssl;
            listen [::]:853 ssl;
            proxy_ssl on;
            proxy_pass 127.0.0.1:8853;
            ssl_certificate         /var/lib/acme/dns.tekila.ovh/fullchain.pem;
            ssl_certificate_key     /var/lib/acme/dns.tekila.ovh/key.pem;
            ssl_trusted_certificate /var/lib/acme/dns.tekila.ovh/chain.pem;
          }
        '';
      };

      services.blocky = {
        enable = true;
        settings = {
          ports = {
            dns = 53;
            https = 4443;
            tls = 8853;
          };
          upstreams.groups = {
            default = [
              "https://dns.mullvad.net/dns-query"
              "https://ns0.fdn.fr/dns-query"
              "https://ns1.fdn.fr/dns-query"
              "https://doh.dns4all.eu/dns-query"
              "https://doh.libredns.gr/dns-query"
            ];
          };
          # For initially solving DoH/DoT Requests when no system Resolver is available.
          bootstrapDns = [
            {
              upstream = "https://dns.quad9.net/dns-query";
              ips = [
                "9.9.9.9"
                "149.112.112.112"
              ];
            }
            {
              upstream = "https://doh.dns4all.eu/dns-query";
              ips = [ "194.0.5.3" ];
            }
            {
              upstream = "https://dns.mullvad.net/dns-query";
              ips = [ "194.242.2.2" ];
            }
            {
              upstream = "https://1.1.1.1/dns-query";
            }
          ];
          blocking = {
            blockType = "zeroIP";
            blockTTL = "30m";
            denylists = {
              ads = [
                "https://raw.githubusercontent.com/AdAway/adaway.github.io/master/hosts.txt"
                "https://pgl.yoyo.org/adservers/serverlist.php?hostformat=hosts&mimetype=plaintext&useip=0.0.0.0"
                "https://perflyst.github.io/PiHoleBlocklist/SmartTV.txt"
                "${denylist}"
              ];
            };
            allowlists = {
              ads = [ "${allowlist}" ];
            };
            clientGroupsBlock = {
              default = [ "ads" ];
            };
          };
          log = {
            level = "warn";
            privacy = true;
          };
        };
      };
    };
}
