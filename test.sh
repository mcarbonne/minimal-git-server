#!/bin/bash

set -e

safe_tput()
{
    if [[ -t 1 ]] && [[ -n "${TERM:-}" ]]; then
        tput "$@" 2>/dev/null || true
    fi
}

SSH_OPTS=(-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o BatchMode=yes -o ConnectTimeout=1)

execute_cmd_as()
{
    local user="$1"
    shift
    echo "Executing ($user) $*"
    ssh "${SSH_OPTS[@]}" -p 20222 "${user}@localhost" "$*"
}

execute_cmd()
{
    execute_cmd_as git "$*"
}

git_ls_remote()
{
    local user="$1"
    local repo_path="$2"
    GIT_SSH_COMMAND="ssh ${SSH_OPTS[*]}" \
        git ls-remote "ssh://${user}@localhost:20222${repo_path}"
}

check_mode()
{
    local expected="$1"
    local target="$2"
    local actual
    actual=$(docker exec test-minimal-git-server stat -c '%a' "$target")
    [ "$actual" = "$expected" ]
}

wait_container_ready()
{
    local timeout="${1:-15}"
    local deadline=$((SECONDS + timeout))
    while [ "$SECONDS" -lt "$deadline" ]; do
        if [ "$(docker inspect -f '{{.State.Running}}' test-minimal-git-server 2>/dev/null)" != "true" ]; then
            return 1
        fi
        if execute_cmd "help" > /dev/null 2>&1; then
            return 0
        fi
        sleep 0.2
    done
    return 1
}

run_config_test()
{
    local cfg="$1"
    local cfg_file
    cfg_file=$(mktemp)
    printf '%s\n' "$cfg" > "$cfg_file"
    local rc=0
    docker run --rm \
        -v "$cfg_file:/srv/config.yml:ro" \
        test-minimal-git-server true || rc=$?
    rm -f "$cfg_file"
    return "$rc"
}

run_config_test_expect_error()
{
    local expected_err="$1"
    local cfg="$2"
    local output rc=0
    output=$(run_config_test "$cfg" 2>&1) || rc=$?
    [ "$rc" -ne 0 ] && printf '%s\n' "$output" | grep -qF "$expected_err"
}

expect_pass()
{
    if "$@" > /dev/null 2>&1; then
        echo -en "$*\t"; safe_tput setaf 2; echo "OK"; safe_tput sgr0
    else
        echo -en "$*\t"; safe_tput setaf 1; echo "KO"; safe_tput sgr0
        exit 1
    fi
}

expect_fail()
{
    if ! "$@" > /dev/null 2>&1; then
        echo -en "$*\t"; safe_tput setaf 2; echo "OK"; safe_tput sgr0
    else
        echo -en "$*\t"; safe_tput setaf 1; echo "KO"; safe_tput sgr0
        exit 1
    fi
}

test_folder=$(mktemp -d)
echo "test folder: $test_folder"
cleanup()
{
    docker rm -f test-minimal-git-server > /dev/null 2>&1 || true
    if [ -n "${test_folder:-}" ] && [ -d "$test_folder" ]; then
        docker run --rm --entrypoint /bin/sh -v "$test_folder:/cleanup" test-minimal-git-server \
            -c 'rm -rf /cleanup/* /cleanup/.[!.]* /cleanup/..?*' > /dev/null 2>&1 || true
        rm -rf "$test_folder" 2>/dev/null || true
    fi
}
trap cleanup EXIT
mkdir "$test_folder/ssh"
mkdir "$test_folder/git"
ssh-keygen -q -t ed25519 -N "" -f "$test_folder/id_test"
SSH_OPTS+=(-o IdentitiesOnly=yes -i "$test_folder/id_test")

cat > "$test_folder/config.yml" << EOM
external_hostname: localhost
external_port: 20222
accounts:
  - user: git
    uid: 4000
    keys:
      - "$(cat "$test_folder/id_test.pub")"
  - user: git2
    uid: 4001
    keys:
      - "$(cat "$test_folder/id_test.pub")"
EOM



docker stop test-minimal-git-server > /dev/null 2>&1 || true
docker rm test-minimal-git-server > /dev/null 2>&1 || true

docker build -t test-minimal-git-server .
docker run -v "${test_folder}"/ssh:/srv/ssh -v "${test_folder}"/git:/srv/git -v "${test_folder}"/config.yml:/srv/config.yml:ro \
        --name test-minimal-git-server -d -p 20222:22 test-minimal-git-server


expect_pass wait_container_ready

expect_pass execute_cmd "create abc123"
expect_fail execute_cmd "create abc123" # test cannot override
expect_pass execute_cmd "exists abc123"

# test rename
expect_pass execute_cmd "rename abc123 abc456"
expect_fail execute_cmd "exists abc123"
expect_pass execute_cmd "exists abc456"

# test rename to subfolder
expect_pass execute_cmd "rename abc456 toto/abc456"
expect_fail execute_cmd "exists abc456"
expect_pass execute_cmd "exists toto/abc456"
expect_pass execute_cmd "show toto/abc456"
expect_fail execute_cmd "show toto"
expect_fail execute_cmd "show 123"

# test remove
expect_pass execute_cmd "remove toto/abc456"
expect_fail execute_cmd "exists toto/abc456"


# test remove parent folder
expect_pass execute_cmd "create toto/abc/123"
expect_pass execute_cmd "remove toto"
expect_fail execute_cmd "exists toto/abc/123"

# test permissions
expect_pass check_mode 711 /srv/git
expect_pass check_mode 700 /srv/git/git
expect_pass check_mode 700 /srv/git/git2
expect_pass check_mode 644 /srv/env

# test multi-user isolation
expect_pass execute_cmd_as git "create secret_repo"
expect_pass git_ls_remote git /srv/git/git/secret_repo
expect_fail git_ls_remote git2 /srv/git/git/secret_repo
expect_fail execute_cmd_as git2 "exists ../git/secret_repo"
expect_fail execute_cmd_as git2 "show ../git/secret_repo"
expect_fail execute_cmd_as git2 "remove ../git/secret_repo"
expect_fail execute_cmd_as git2 "rename ../git/secret_repo stolen"

# test path traversal protection
expect_fail execute_cmd_as git2 "create ../../../tmp/evil_repo"
expect_pass docker exec test-minimal-git-server test ! -e /tmp/evil_repo
expect_fail execute_cmd_as git2 "create /tmp/evil_repo"
expect_pass docker exec test-minimal-git-server test ! -e /tmp/evil_repo
expect_fail execute_cmd_as git2 "create a/../b"
expect_fail execute_cmd_as git2 "create ./x"
expect_fail execute_cmd_as git2 "remove ."

# test second user can still manage its own repos (and traversal on own repos is still rejected)
expect_pass execute_cmd_as git2 "create own_repo"
expect_pass execute_cmd_as git2 "exists own_repo"
expect_fail execute_cmd_as git2 "exists ./own_repo"
expect_fail execute_cmd_as git2 "exists a/../own_repo"
expect_pass git_ls_remote git2 /srv/git/git2/own_repo
expect_pass execute_cmd_as git2 "remove own_repo"

# verify first user's repo is untouched and clean up
expect_pass execute_cmd_as git "exists secret_repo"
expect_pass execute_cmd_as git "remove secret_repo"

# test container restart preserves git-shell-commands and help
expect_pass docker restart test-minimal-git-server
expect_pass wait_container_ready
expect_pass docker exec test-minimal-git-server grep -q "create" /srv/conf/git-shell-commands/help
expect_pass execute_cmd "create restart_repo"
expect_pass execute_cmd "exists restart_repo"
expect_pass execute_cmd "remove restart_repo"

# test config validation (invalid UIDs, system accounts, edge cases)
expect_pass run_config_test_expect_error "Illegal uid '0'" $'external_hostname: localhost\nexternal_port: 20222\naccounts:\n  - user: bad\n    uid: 0'
expect_pass run_config_test_expect_error "Illegal uid '00'" $'external_hostname: localhost\nexternal_port: 20222\naccounts:\n  - user: bad\n    uid: "00"'
expect_pass run_config_test_expect_error "Illegal uid '04000'" $'external_hostname: localhost\nexternal_port: 20222\naccounts:\n  - user: bad\n    uid: "04000"'
expect_pass run_config_test_expect_error "Illegal uid '22'" $'external_hostname: localhost\nexternal_port: 20222\naccounts:\n  - user: bad\n    uid: 22'
expect_pass run_config_test_expect_error "Illegal user 'root'" $'external_hostname: localhost\nexternal_port: 20222\naccounts:\n  - user: root\n    uid: 4000'
expect_pass run_config_test_expect_error "system account" $'external_hostname: localhost\nexternal_port: 20222\naccounts:\n  - user: nobody\n    uid: 65534'
expect_pass run_config_test_expect_error "Illegal user 'null'" $'external_hostname: localhost\nexternal_port: 20222\naccounts:\n  - uid: 4000'
expect_pass run_config_test $'external_hostname: localhost\nexternal_port: 20222\naccounts: []'
expect_pass run_config_test $'external_hostname: localhost\nexternal_port: 20222\naccounts:\n  - user: nokeys\n    uid: 4002'

safe_tput setaf 2; echo "All test OK"; safe_tput sgr0