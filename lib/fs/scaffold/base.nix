# The default component supplies the Nix daemon. Site overlays can override it.
{ pkgs, supervisionPackages, ... }:
let
  nixDaemon = pkgs.writeShellApplication {
    name = "system-image-nix-daemon";
    runtimeInputs = [
      pkgs.execline
      pkgs.nix
      supervisionPackages.s6
    ];
    text = builtins.readFile ./scripts/nix-daemon.sh;
  };
in
{
  image.order = 0;
  services.nix-daemon = {
    process.argv = [ "${nixDaemon}/bin/system-image-nix-daemon" ];
    s6 = {
      notificationFd = 3;
      timeoutUp = 60000;
    };
  };
}
