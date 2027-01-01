#!/usr/bin/env bash
# Runs the real dc-up on an example project and checks the container: test/dc-up.sh <python|mise>
# The container clones the last commit, so commit changes to install.sh and the config first.
# The container stays, and dc-up registers it in Rex if that is installed.
set -uo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd) || exit 1
project=${1:-}
case $project in
    python | mise) ;;
    *) echo "usage: test/dc-up.sh <python|mise>" >&2; exit 2 ;;
esac
cd "$repo/test/$project" || exit 1

failures=()
fail() { failures+=("$*"); }
same() { [ "$2" = "$3" ] || fail "$1 is '$2', not '$3'"; }
inside() { devcontainer exec "$@" </dev/null; }

# In the home folder, because Colima does not share the temp folder of macOS by default
tmp=$(mktemp -d "$HOME/.dc-up-test.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT
git -C "$repo" bundle create "$tmp/dotfiles.bundle" HEAD || exit 1
chmod a+r "$tmp/dotfiles.bundle"   # the container can have another user id

# Before dc-up, so that both use the same pull of the image
[ "$project" != python ] || expected=$(docker run --rm python:3.13 python --version)

# An existing container would keep the config of an earlier run
# shellcheck disable=SC2016 # zsh expands these
DC_REPO_URL=/tmp/dotfiles.bundle zsh -fc 'source "$1"; shift; dc-up "$@"' zsh "$repo/dc.zsh" \
    --no-agent --remove-existing-container \
    --mount "type=bind,source=$tmp/dotfiles.bundle,target=/tmp/dotfiles.bundle" 2>&1 | tee "$tmp/log" ||
    fail "dc-up failed"
# Its own warnings start like this, and most of them don't make it fail
warnings=$(grep '^dc-up:' "$tmp/log") && fail "$warnings"

for tool in tree-sitter ink python3 delta fd fzf lazygit rg zoxide nvim; do
    inside "$tool" --version || fail "$tool does not start"
done
inside rex version || fail "rex does not start"
# What Neovim does to build a language parser
inside bash -c 'echo "#include <stdlib.h>" | gcc -shared -x c - -o /tmp/parser.so' || fail "gcc can't build a parser"

# The project's own Python has to stay first on the path. Debian's package only adds python3.
minor=3.13
if [ "$project" = mise ]; then
    minor=3.12
    expected="Python $(inside mise current python)"
fi
[[ $expected == "Python $minor."* ]] || fail "the project's own Python is '$expected', not $minor"
for python in python python3; do
    same "$python" "$(inside "$python" --version)" "$expected"
    same "$python in a login zsh" "$(inside zsh -lc "$python --version")" "$expected"
done

# dc-up has just restarted sshd, so give it a moment
inside bash -c 'for _ in {1..10}; do (: </dev/tcp/127.0.0.1/2222) 2>/dev/null && exit 0; sleep 1; done; exit 1' ||
    fail "nothing listens on port 2222"
same "sshd's password login" "$(inside sudo /usr/sbin/sshd -T | awk '$1 == "passwordauthentication" { print $2 }')" no

# test/python publishes port 2222 and sets pull.ff itself, and dc-up has to respect both.
# For test/mise, sshd stays inside the container and pull.ff comes from git/gitconfig.
if [ "$project" = python ]; then network=yes ff=true; else network=no ff=only; fi
address=$(inside hostname -i)
[[ $address =~ ^[0-9.]+$ ]] || fail "expected one network address, not '$address'"
same "sshd on the container's network address" \
    "$(inside bash -c "(: </dev/tcp/$address/2222) 2>/dev/null && echo yes || echo no")" "$network"
# In a git worktree, .git points to a folder that the container doesn't have. So run git outside the project.
same "git's pull.ff" "$(inside git -C / config --global --includes pull.ff)" "$ff"

if [ ${#failures[@]} -gt 0 ]; then
    printf 'FAIL: %s\n' "${failures[@]}" >&2
    exit 1
fi
echo "PASS: $project"
