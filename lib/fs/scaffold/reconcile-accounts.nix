# One account application program, used by early bootstrap and runtime refresh.
{ pkgs, supervisionPackages }:
pkgs.writeShellApplication {
  name = "system-reconcile-accounts";
  extraShellCheckFlags = [ "--enable=all" ];
  inheritPath = false;
  runtimeInputs = [
    pkgs.coreutils
    pkgs.gawk
    pkgs.util-linux
    supervisionPackages.s6
    supervisionPackages.s6Rc
  ];
  text = ''
    export PATH="''${PATH}:/run/current-system/sw/bin:/bin:/sbin:/usr/bin:/usr/sbin"
  ''
  + builtins.readFile ./scripts/reconcile-accounts.sh;
}
