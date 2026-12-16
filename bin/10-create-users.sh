#!/bin/bash

set -eu
#shellcheck source=common.sh
. /srv/common.sh

for ((i=0; i<$(cfg_count_user); i++)); do
    user=$(cfg_get_account_user "$i") || die "$user"
    uid=$(cfg_get_account_uid "$i") || die "$uid"

    if ! id "$user" >/dev/null 2>&1; then
        echo "Creating $user with uid=$uid"
        adduser -D -s /usr/bin/git-shell -u "$uid" "$user"

        # sshd does not allow to login if no password is set
        random_pwd=$(cat /proc/sys/kernel/random/uuid)
        echo "$user":"$random_pwd" | chpasswd

        cp -R /srv/conf/git-shell-commands /home/"$user"/git-shell-commands
        chmod -R 755 /home/"$user"/git-shell-commands
    else
        current_uid=$(id -u "$user")
        current_shell=$(awk -F: -v u="$user" '$1 == u { print $7 }' /etc/passwd)
        if [[ "$current_shell" != "/usr/bin/git-shell" ]]; then
            die "Fatal, user '$user' is a system account (shell='$current_shell')."
        elif [[ "$current_uid" != "$uid" ]]; then
            die "Fatal, cannot change UID (from $current_uid to $uid). Please re-create container."
        else
            continue
        fi
    fi
done
