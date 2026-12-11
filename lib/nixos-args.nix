{ inputs }:
{
  mkHostSpecialArgs =
    system:
    inputs
    // {
      pkgs-stable = import inputs.nixpkgs-stable {
        inherit system;
        config = {
          allowUnfree = true;
          # 26.11 marks flask-wtf broken pending wtforms 3.3.0, but it and
          # calibre-web 0.6.27 are built in cache.nixos.org.
          problems.handlers.flask-wtf.broken = "warn";
        };
      };
      pkgs-master = import inputs.nixpkgs-master {
        inherit system;
        config.allowUnfree = true;
      };
    };
}
