#!/usr/bin/env bash
# Make the account databases match a generation's declared accounts, or with
# --bootstrap ensure the baseline accounts before any generation applies.
# Shadow performs every mutation. Applying is not atomic, but it is
# idempotent: rerunning converges.
set -euo pipefail
umask 077

usage='usage: system-reconcile-accounts RESOURCES | --bootstrap ACCOUNTS'
resources=""
append=()
if [[ ${1:?${usage}} == --bootstrap ]]; then
    accounts=${2:?${usage}}
    # Bootstrap never removes a membership: it only ensures the baseline.
    append=(--append)
else
    resources=$(realpath -e -- "$1")
    accounts=${resources}/accounts
fi
account_dir=/data/etc
homes=/data/homes
current=/run/current-system
system_tree=/run/nix-supervise/system
user_trees=/run/nix-supervise/users

fail() { printf 'system-reconcile-accounts: %s\n' "$*" >&2; exit 1; }

# Refuse a path below a symlinked or non-directory parent.
safe_path() {
    local parent=${1%/*}
    while [[ -n ${parent} ]]; do
        [[ ! -L ${parent} ]] || fail "refusing symlinked parent: ${parent}"
        [[ ! -e ${parent} || -d ${parent} ]] || fail "parent is not a directory: ${parent}"
        parent=${parent%/*}
    done
}

# Print an existing account's identity: UID:GID from passwd, GID from group.
identity() {
    awk -F: -v database="$1" -v name="$2" \
        '$1 == name { print (database == "passwd" ? $3 ":" $4 : $3); exit }' "${account_dir}/$1"
}

# Shadow locks each database write; this lock serializes whole applies.
(umask 022; mkdir -p /run/lock)
exec {apply_lock}> /run/lock/system-accounts
flock -x "${apply_lock}"

safe_path "${account_dir}/passwd"
for name in passwd group shadow gshadow subuid subgid; do
    [[ ! -L ${account_dir}/${name} ]] || fail "account database is symlinked: ${account_dir}/${name}"
done

# Check every declaration before the first write. An existing account keeps
# its identity: changing a UID or GID needs an explicit migration of the
# files that identity owns.
declare -A declared=()
while IFS=: read -r kind name id gid _ <&3; do
    case ${kind} in
        group)
            declared[group:${name}]=1
            existing=$(identity group "${name}")
            [[ -z ${existing} || ${existing} == "${id}" ]] || fail "${name}: refusing a GID migration"
            ;;
        system | user)
            declared[passwd:${name}]=1
            existing=$(identity passwd "${name}")
            [[ -z ${existing} || ${existing} == "${id}:${gid}" ]] ||
                fail "${name}: UID/GID migration requires explicit ownership migration first"
            if [[ ${kind} == user ]]; then
                home=${homes}/${name}
                safe_path "${home}"
                [[ ! -L ${home} && (! -e ${home} || -d ${home}) ]] || fail "invalid home: ${home}"
            fi
            ;;
        members) ;;
        *) fail "unknown account record: ${kind}" ;;
    esac
done 3< "${accounts}"

# The configuration is the only source of accounts: a generation removes
# whatever it does not declare. Homes are retained.
if [[ -n ${resources} ]]; then
    safe_path "${current}"
    [[ ! -e ${current} || -L ${current} ]] || fail "${current} must be a symlink"

    removed_users=() removed_uids=() removed_groups=() removed_gids=()
    while IFS=: read -r name _ id _; do
        [[ -n ${declared[passwd:${name}]:-} ]] || { removed_users+=("${name}"); removed_uids+=("${id}"); }
    done < "${account_dir}/passwd"
    while IFS=: read -r name _ id _; do
        [[ -n ${declared[group:${name}]:-} ]] || { removed_groups+=("${name}"); removed_gids+=("${id}"); }
    done < "${account_dir}/group"

    # Stop what runs as a disappearing identity, a user's supervision tree
    # included. The running processes say so themselves; before the first
    # apply of a boot there is no live tree and nothing to stop.
    services=()
    if [[ -L ${system_tree}/live ]]; then
        for service in "${system_tree}"/scan/*/; do
            # A service that is down has no process.
            pid=$(s6-svstat -o pid "${service}")
            [[ -r /proc/${pid}/status ]] || continue
            owner=$(awk '$1 == "Uid:" { uid = $2 } $1 == "Gid:" { print uid, $2 }' "/proc/${pid}/status")
            read -r uid gid <<< "${owner}"
            if [[ " ${removed_uids[*]} " == *" ${uid} "* || " ${removed_gids[*]} " == *" ${gid} "* ]]; then
                services+=("$(basename "${service}")")
            fi
        done
    fi
    if ((${#services[@]})); then s6-rc -l "${system_tree}/live" -d change "${services[@]}"; fi

    for index in "${!removed_users[@]}"; do
        /bin/userdel -- "${removed_users[index]}"
        # The tree runner keys runtime state by UID; a later account with the
        # same UID must not inherit it.
        rm -rf -- "${user_trees:?}/${removed_uids[index]}"
    done
    for name in "${removed_groups[@]}"; do
        # userdel has already removed a user's private group.
        existing=$(identity group "${name}")
        if [[ -n ${existing} ]]; then /bin/groupdel -- "${name}"; fi
    done
fi

while IFS=: read -r kind name id gid home shell description <&3; do
    case ${kind} in
        group)
            existing=$(identity group "${name}")
            if [[ -z ${existing} ]]; then /bin/groupadd --gid "${id}" -- "${name}"; fi
            ;;
        system)
            existing=$(identity passwd "${name}")
            # No home and no subordinate IDs. The SYS_UID_MAX override only
            # silences useradd's warning about fixed UIDs above login.defs' range.
            if [[ -z ${existing} ]]; then
                /bin/useradd --system --no-create-home -K "SYS_UID_MAX=${id}" --no-user-group \
                    --uid "${id}" --gid "${gid}" --home "${home}" --shell "${shell}" \
                    --comment "${description}" -- "${name}"
            fi
            ;;
        user)
            existing=$(identity passwd "${name}")
            settings=(--gid "${gid}" --home "${home}" --shell "${shell}" --comment "${description}")
            if [[ -n ${existing} ]]; then
                /bin/usermod "${settings[@]}" -- "${name}"
            else
                /bin/useradd --uid "${id}" --no-user-group --create-home --skel /var/empty \
                    "${settings[@]}" -- "${name}"
            fi
            # Also repairs homes for adopted accounts or an interrupted hook.
            /bin/provision-user-home "${name}"
            ;;
        members)
            /bin/groupmod "${append[@]}" --users "${id}" -- "${name}"
            ;;
        *) ;;
    esac
done 3< "${accounts}"

# Select the generation's package environment, and keep it from the garbage
# collector for as long as it is selected.
if [[ -n ${resources} ]]; then
    ln -sfn -- "${resources}" "${current}.new"
    mv -fT -- "${current}.new" "${current}"
    (umask 022; mkdir -p /nix/var/nix/gcroots)
    ln -sfn -- "${current}" /nix/var/nix/gcroots/current-system
fi
