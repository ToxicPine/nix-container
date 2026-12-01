# Prepare the declared accounts and their reconciliation command. Shadow
# performs the actual mutations; this layer adds private groups, checks
# consistency and renders what the command applies.
{
  pkgs,
  schema,
  supervisionPackages,
  users,
  explicitGroups,
  sw,
}:
let
  inherit (pkgs) lib;
  inherit (schema) check;
  baseline = import ./baseline-accounts.nix { inherit lib; };
  groups = lib.foldl' (
    result: name:
    let
      user = users.${name};
    in
    check (!(result ? ${name}) || result.${name}.gid == user.gid)
      "private group ${name} disagrees with users.${name}.gid"
      (
        result
        // {
          ${name} =
            result.${name} or {
              inherit (user) gid;
              members = [ ];
            };
        }
      )
  ) explicitGroups (lib.attrNames users);
  withBaseline = declared: {
    users = baseline.users // declared.users;
    groups = baseline.groups // declared.groups;
  };
  # One record per line, colon-separated like the databases they describe;
  # the schema keeps colons and newlines out of every field. Groups precede
  # the users that need them, and memberships follow both.
  render =
    declared:
    let
      all = withBaseline declared;
      record = fields: lib.concatMapStringsSep ":" toString fields;
      user =
        kind: name: u:
        record [
          kind
          name
          u.uid
          u.gid
          u.home
          u.shell
          u.description
        ];
      members =
        name: group:
        lib.unique (
          group.members ++ lib.attrNames (lib.filterAttrs (_: u: lib.elem name u.extraGroups) all.users)
        );
    in
    lib.concatLines (
      lib.mapAttrsToList (
        name: group:
        record [
          "group"
          name
          group.gid
        ]
      ) all.groups
      ++ lib.mapAttrsToList (user "system") baseline.users
      ++ lib.mapAttrsToList (user "user") declared.users
      ++ lib.mapAttrsToList (
        name: group:
        record [
          "members"
          name
          (lib.concatStringsSep "," (members name group))
        ]
      ) all.groups
    );
  empty = {
    users = { };
    groups = { };
  };
  resources = pkgs.linkFarm "system-resources" [
    {
      name = "sw";
      path = sw;
    }
    {
      name = "accounts";
      path = pkgs.writeText "system-accounts" (render {
        inherit users groups;
      });
    }
  ];
in
assert check (
  lib.intersectLists (lib.attrNames users) (lib.attrNames baseline.users) == [ ]
) "built-in users belong to the container backend" true;
assert check (
  lib.intersectLists (lib.attrNames groups) (lib.attrNames baseline.groups) == [ ]
) "built-in groups belong to the container backend" true;
assert builtins.seq (schema.accounts (withBaseline {
  inherit users groups;
})) true;
{
  inherit
    users
    groups
    resources
    ;
  # Boot ensures these before any generation applies.
  baselineAccounts = pkgs.writeText "baseline-accounts" (render empty);
  reconcileAccounts = import ./reconcile-accounts.nix { inherit pkgs supervisionPackages; };
}
