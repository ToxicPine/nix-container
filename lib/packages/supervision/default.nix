{
  supervisionPackages,
  pkgs,
}:

let
  inherit (supervisionPackages) treeRunner;

  s6LinuxInit = import ./s6-linux-init {
    inherit pkgs treeRunner;
  };
in
{
  inherit (s6LinuxInit) installInitTreeCommands;

  packages = [ supervisionPackages.runtimeTools ] ++ s6LinuxInit.packages;
}
