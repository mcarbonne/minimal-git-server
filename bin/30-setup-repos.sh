#!/bin/bash

set -eu
#shellcheck source=common.sh
. /srv/common.sh

mkdir -p /srv/git
chmod 711 /srv/git

for ((i=0; i<$(cfg_count_user); i++)); do
    user=$(cfg_get_account_user "$i") || die "$user"

    echo "Setting up repos for $user"
    if [ ! -d /srv/git/"$user" ]; then
        echo "Warning: missing repo folder, creating it"
        mkdir -p /srv/git/"$user"
    fi

    chown -R "$user":"$user" /srv/git/"$user"
    chmod 700 /srv/git/"$user"
done
