#!/bin/bash

set -e

safe_tput()
{
    if [[ -t 1 ]] && [[ -n "${TERM:-}" ]]; then
        tput "$@" 2>/dev/null || true
    fi
}

execute_cmd_as()
{
    local user="$1"
    shift
    echo "Executing ($user) $*"
    ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -p 20222 "${user}@localhost" "$*"
}

execute_cmd()
{
    execute_cmd_as git "$*"
}

git_ls_remote()
{
    local user="$1"
    local repo_path="$2"
    GIT_SSH_COMMAND="ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null" \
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
mkdir "$test_folder/ssh"
mkdir "$test_folder/git"

cat > "$test_folder/config.yml" << EOM
external_hostname: localhost
external_port: 20222
accounts:
  - user: git
    uid: 4000
    keys:
      - "$(cat ~/.ssh/id_rsa.pub)"
  - user: git2
    uid: 4001
    keys:
      - "$(cat ~/.ssh/id_rsa.pub)"
EOM



docker stop test-minimal-git-server > /dev/null 2>&1 || true
docker rm test-minimal-git-server > /dev/null 2>&1 || true

docker build -t test-minimal-git-server .
docker run -v "${test_folder}"/ssh:/srv/ssh -v "${test_folder}"/git:/srv/git -v "${test_folder}"/config.yml:/srv/config.yml:ro \
        --name test-minimal-git-server -d -p 20222:22 test-minimal-git-server


sleep 5 # wait container to be ready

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

safe_tput setaf 2; echo "All test OK"; safe_tput sgr0