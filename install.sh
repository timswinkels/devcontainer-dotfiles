#!/usr/bin/env bash
# Runs inside the container: links the config in this repo and prepares the shell.
# `dc-up` (dc.zsh) starts it. Safe to run more than once.
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

log()  { printf '[dotfiles] %s\n' "$*"; }
warn() { printf '[dotfiles] WARNING: %s\n' "$*" >&2; }

# The tools come from features.json or the project's image. This only reports what is missing.
check_tools() {
    local cmd missing=()
    for cmd in nvim lazygit delta zoxide ink; do
        command -v "$cmd" >/dev/null 2>&1 || missing+=("$cmd")
    done
    [ ${#missing[@]} -eq 0 ] ||
        warn "Missing: ${missing[*]}. Add them to features.json or the project's image."
}

# usage: link <source> <target>. An existing target is kept as <target>.bak, .bak.1, .bak.2, ...
link() {
    local src="$1" dst="$2" bak="$2.bak" n=1
    mkdir -p "$(dirname "$dst")"
    if [ -L "$dst" ] && [ "$(readlink "$dst")" = "$src" ]; then
        return 0
    fi
    if [ -e "$dst" ] || [ -L "$dst" ]; then
        while [ -e "$bak" ] || [ -L "$bak" ]; do
            bak="$dst.bak.$n"
            n=$((n + 1))
        done
        # Moving fails when the project mounts its own file here
        mv "$dst" "$bak" || { warn "Could not move $dst, so it is not linked"; return 0; }
        warn "Moved existing $dst to $bak"
    fi
    ln -s "$src" "$dst"
    log "Linked $dst -> $src"
}

setup_git_identity() {
    # dc-up passes these from the host. git/gitconfig includes the file written here.
    local dst="$HOME/.gitconfig.local"
    if [ -z "${DC_GIT_NAME:-}" ] || [ -z "${DC_GIT_EMAIL:-}" ]; then
        warn "No git name and email: set both in ~/.gitconfig.local on your computer"
        return 0
    fi
    [ ! -L "$dst" ] || rm "$dst"   # writing through a link would change the file behind it
    git config --file "$dst" user.name "$DC_GIT_NAME"
    git config --file "$dst" user.email "$DC_GIT_EMAIL"
}

setup_ssh_agent() {
    # The socket is owned by the VM user. ~/.zshrc does this too, but the agent-skills feature
    # already needs the agent before the first shell.
    local sock="${SSH_AUTH_SOCK:-}"
    if [ -S "$sock" ] && [ ! -w "$sock" ]; then
        sudo -n chown "$(id -u)" "$sock" 2>/dev/null || warn "No access to the ssh-agent at $sock"
    fi
}

setup_known_hosts() {
    local key known_hosts="$HOME/.ssh/known_hosts"
    mkdir -p "$HOME/.ssh"
    chmod 700 "$HOME/.ssh"
    # Published by GitHub (api.github.com/meta) and GitLab (docs.gitlab.com/user/gitlab_com)
    # grep: without ssh-keygen a second run would add them again. \n: the last line may be unfinished
    for key in \
        "github.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl" \
        "gitlab.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAfuCHKVTjquxvt6CM6tdG4SLp1Btn/nOeHHE5UOzRdf"; do
        grep -qsF "$key" "$known_hosts" ||
            ssh-keygen -F "${key%% *}" -f "$known_hosts" >/dev/null 2>&1 ||
            printf '\n%s\n' "$key" >> "$known_hosts"
    done
}

setup_zsh() {
    local dst="$HOME/.zshrc" set_tz=""
    if [ -f "$dst" ] && grep -qF "# >>> dotfiles-managed" "$dst"; then
        return 0
    fi
    # dc-up passes the host's timezone. Without it the container keeps its own.
    # Only plain names: it ends up in a shell file.
    [[ ${TZ:-} =~ ^[A-Za-z0-9_+/-]+$ ]] && set_tz="export TZ='$TZ'"
    cat >> "$dst" <<EOF

# >>> dotfiles-managed >>>
${set_tz}
alias vim="nvim"
alias v="nvim"
alias ls="ls -la"
# The host's ssh-agent, mounted by dc-up
if [ -S /run/host-services/ssh-auth.sock ]; then
    export SSH_AUTH_SOCK=/run/host-services/ssh-auth.sock
    # The socket is owned by the VM user; chown it if this user can't write to it
    [ -w "\$SSH_AUTH_SOCK" ] || sudo -n chown "\$(id -u)" "\$SSH_AUTH_SOCK" 2>/dev/null || true
fi
if command -v zoxide >/dev/null; then eval "\$(zoxide init zsh --cmd cd)"; fi
# <<< dotfiles-managed <<<
EOF
    log "Added a block to $dst"
}

install_nvim_plugins() {
    command -v nvim >/dev/null 2>&1 || return 0
    local lock="$REPO/nvim/lazy-lock.json" locked
    log "Installing nvim plugins (at most 5 minutes)..."
    # The first start doesn't know LazyVim's own plugins yet: it removes them from the lock file
    # and installs their newest versions. So put the file back and go to the locked versions.
    locked="$(cat "$lock" 2>/dev/null || true)"
    timeout 200 nvim --headless +qa 2>&1 | sed 's/^/[dotfiles] [nvim] /' || true
    [ -z "$locked" ] || printf '%s\n' "$locked" > "$lock"
    timeout 100 nvim --headless "+Lazy! restore" +qa 2>&1 | sed 's/^/[dotfiles] [nvim] /' ||
        warn "Installing the nvim plugins failed, nvim tries again when it starts"
}

log "Installing from $REPO as $(id -un)"
check_tools
link "$REPO/nvim" "$HOME/.config/nvim"
link "$REPO/lazygit" "$HOME/.config/lazygit"
link "$REPO/git/gitconfig" "$HOME/.gitconfig"
setup_git_identity
setup_ssh_agent
setup_known_hosts
setup_zsh
install_nvim_plugins
log "Done"
