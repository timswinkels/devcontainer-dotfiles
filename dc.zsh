# Commands for the devcontainer CLI. Load this file from ~/.zshrc:
#   source <this repo>/dc.zsh
#
# Run these in the project folder:
#   dc-build   build the project's image, without my tools
#   dc-up      start the container, add my tools (features.json) and apply this repo's
#              config. --no-agent as the first option leaves out the ssh-agent; other
#              options go to `devcontainer up`
#   dc         open zsh in the container
#   dc-exec    run a command in the container
#
# WARNING: these two act on ALL dev containers on this machine, not only this project's:
#   dc-stop    stop them, and everything else in their compose projects
#   dc-rm      the same, but remove them
#
# SSH agent: Colima (`forwardAgent: true` in ~/.colima/default/colima.yaml) links
# the host agent to /run/host-services/ssh-auth.sock in its VM — the same path
# Docker Desktop uses — so dc-up bind-mounts it and every dc* sets SSH_AUTH_SOCK.
#
# Git identity: only the name and email from ~/.gitconfig.local go to the container, as
# values. Never mount a git config file: git runs commands from it (core.pager,
# core.fsmonitor, aliases, ...), so a container that can write to it gets to run code
# wherever else that file is used, on the host or in other containers.
#
# Agent skills: the agent-skills feature clones DC_SKILLS_REPO in the container. Never mount the
# host's own clone, for the same reason: Claude on the host follows those files too.
#
# docker exec: the container's PATH can start with a folder that its user can write to, and these
# commands can run as root. So call /bin/sh, and set PATH where root runs programs by name.

DC_REPO_DIR=${${(%):-%x}:A:h}
# What containers clone. Set it to use a fork, or a git bundle inside the container.
: ${DC_REPO_URL:=https://github.com/timswinkels/devcontainer-dotfiles}
DC_SSH_SOCK=/run/host-services/ssh-auth.sock
# DC_SKILLS_REPO: git URL of a repo with agent skills. Not set here: this repo is public, and
# without it the agent-skills feature does nothing.

alias dc-build='devcontainer build'
dc-up() {
  # Any code in the container can use the ssh-agent. Leaving it out does not make an untrusted
  # project safe: its devcontainer.json can run commands on the host and mount host files.
  local -a mounts
  if [[ $1 == --no-agent ]]; then
    shift
  else
    mounts=(--mount "type=bind,source=$DC_SSH_SOCK,target=$DC_SSH_SOCK")
  fi
  # install.sh writes these into the container, except the last one
  local -a settings
  local zone=$(readlink /etc/localtime 2>/dev/null)
  [[ $zone == */zoneinfo/?* ]] && settings+=(--remote-env "TZ=${zone#*/zoneinfo/}")
  local name=$(git config --file ~/.gitconfig.local user.name 2>/dev/null)
  local email=$(git config --file ~/.gitconfig.local user.email 2>/dev/null)
  [[ -n $name ]] && settings+=(--remote-env "DC_GIT_NAME=$name")
  [[ -n $email ]] && settings+=(--remote-env "DC_GIT_EMAIL=$email")
  [[ -n $DC_SKILLS_REPO ]] && settings+=(--remote-env "AGENT_SKILLS_REPO=$DC_SKILLS_REPO")
  local features
  features=$(jq -ce . "$DC_REPO_DIR/features.json") || { print -u2 "dc-up: can't read features.json, or it is not valid JSON"; return 1; }
  local result
  result=$(devcontainer up \
    --dotfiles-repository "$DC_REPO_URL" \
    --dotfiles-target-path '~/devcontainer-dotfiles' \
    --dotfiles-install-command install.sh \
    --additional-features "$features" \
    "${mounts[@]}" \
    --remote-env "SSH_AUTH_SOCK=$DC_SSH_SOCK" \
    "${settings[@]}" \
    "$@") || {
    print -r -- "$result"
    # Not when an existing container did not start
    local id=$(jq -r '.containerId // empty' <<<"$result" 2>/dev/null)
    [[ $(docker inspect --format '{{.State.Running}}' "$id" 2>/dev/null) == true ]] && _dc_sshd_local "$result"
    # A container keeps a 'done' mark for these commands, also when they failed. After any other error,
    # running dc-up again is enough.
    if [[ $(jq -r '.description // empty' <<<"$result" 2>/dev/null) == *(onCreate|updateContent|postCreate|postStart)Command* ]]; then
      print -u2 "dc-up: setup is not finished, and the next dc-up may skip the step that failed."
      _dc_say_recreate
    fi
    return 1
  }
  print -r -- "$result"
  _dc_sshd_local "$result"
  _dc_ssh_agent "$result"
  _dc_rex_register "$result"
  # These options end the setup before the dotfiles, and a later dc-up still installs them
  (( ${@[(I)--(skip-post-create|skip-non-blocking-commands|prebuild)*]} )) || _dc_dotfiles "$result"
}

_dc_say_recreate() {
  print -u2 "       Fix the cause, then run the same command with --remove-existing-container added at the end."
  print -u2 "       That deletes everything that exists only in the container, such as commits you haven't pushed."
}

# The sshd feature listens on port 2222 for every container on the same network.
# Rex doesn't need that (see ssh_config), so keep it inside the container, unless the
# project publishes the port: that traffic arrives on the container's network address.
_dc_sshd_local() {
  local id
  id=$(jq -r '.containerId // empty' <<<"$1" 2>/dev/null)
  [[ -n $id ]] || return 0
  docker exec -u root "$id" /bin/sh -c '
    PATH=/usr/sbin:/usr/bin:/sbin:/bin
    [ -x /usr/sbin/sshd ] && [ ! -e /etc/ssh/sshd_config.d/00-local.conf ] || exit 0
    [ -d /etc/ssh/sshd_config.d ] || exit 1
    { [ -n "$1" ] || echo "ListenAddress 127.0.0.1"; echo "PasswordAuthentication no"; } > /etc/ssh/sshd_config.d/00-local.conf
    [ ! -x /etc/init.d/ssh ] || /etc/init.d/ssh restart' sh "$(docker port "$id" 2222 2>/dev/null)" >/dev/null 2>&1 ||
    print -u2 "dc-up: could not limit sshd to the container itself"
}

# The ssh-agent socket is shared by all containers, and one with another user id can take it over.
# Give it back to this container's user, and update the skills again because that needed it.
_dc_ssh_agent() {
  local id user
  id=$(jq -r '.containerId // empty' <<<"$1" 2>/dev/null)
  user=$(jq -r '.remoteUser // empty' <<<"$1" 2>/dev/null)
  [[ -n $id && -n $user ]] || return 0
  docker exec -u "$user" -e "SSH_AUTH_SOCK=$DC_SSH_SOCK" -e "AGENT_SKILLS_REPO=$DC_SKILLS_REPO" "$id" /bin/sh -c '
    [ -S "$SSH_AUTH_SOCK" ] && [ ! -w "$SSH_AUTH_SOCK" ] || exit 0
    sudo -n chown "$(id -u)" "$SSH_AUTH_SOCK" || exit 1
    ! command -v agent-skills-update >/dev/null || agent-skills-update' ||
    print -u2 "dc-up: no access to the ssh-agent in the container"
}

# The devcontainer CLI ignores a failed clone or install.sh, and doesn't try again. So look for the
# last line of the block that install.sh adds to ~/.zshrc after every step that can stop it.
_dc_dotfiles() {
  local id user
  id=$(jq -r '.containerId // empty' <<<"$1" 2>/dev/null)
  user=$(jq -r '.remoteUser // empty' <<<"$1" 2>/dev/null)
  [[ -n $id && -n $user ]] || return 0
  # Only 3 means that it is missing: docker has its own exit codes for when it fails itself
  docker exec -u "$user" "$id" /bin/sh -c '
    PATH=/usr/sbin:/usr/bin:/sbin:/bin
    [ -e ~/.zshrc ] || exit 3
    grep -qxF "# <<< dotfiles-managed <<<" ~/.zshrc
    [ $? -ne 1 ] || exit 3' >/dev/null 2>&1
  (( $? == 3 )) || return 0
  print -u2 "dc-up: the config from this repo is missing or incomplete in the container, and the next dc-up does not add it."
  _dc_say_recreate
}

# Rex: the rex and sshd features (features.json) run a Rex server in the
# container on its Unix socket only. Register the container as the Rex host
# `dc-<folder name>` at ssh://<remoteUser>@dc-<container id>, which
# ssh_config (included from ~/.ssh/config) reaches through
# `docker exec ... sshd -i`, and authorize the ssh-agent's keys for the remote user.
_dc_rex_register() {
  command -v rex >/dev/null || return 0
  local id user folder name endpoint
  id=$(jq -r '.containerId // empty' <<<"$1" 2>/dev/null)
  user=$(jq -r '.remoteUser // empty' <<<"$1" 2>/dev/null)
  [[ -n $id && -n $user ]] || return 0
  # The project chooses the user name, and one with an @ in it would send Rex to another machine
  if [[ $user == -* || $user == *[^A-Za-z0-9_.-]* ]]; then
    print -u2 "dc-up: unusual user name in the container, not registered in Rex"
    return 0
  fi
  # Projects whose features were overridden may lack rex or sshd: nothing to do.
  docker exec "$id" /bin/sh -c 'command -v rex && test -x /usr/sbin/sshd' >/dev/null 2>&1 || return 0
  folder=$(docker inspect --format '{{ index .Config.Labels "devcontainer.local_folder" }}' "$id") || return 0
  name=${${${folder:t}:l}//[^a-z0-9-]/-}
  endpoint="ssh://$user@dc-${id:0:12}"
  ssh-add -L 2>/dev/null | awk '/^ssh-/ {print $1, $2}' | docker exec -i -u "$user" "$id" /bin/sh -c '
    PATH=/usr/sbin:/usr/bin:/sbin:/bin
    umask 077; mkdir -p ~/.ssh; touch ~/.ssh/authorized_keys
    while IFS= read -r key; do
      grep -qxF "$key" ~/.ssh/authorized_keys || printf "%s\n" "$key" >> ~/.ssh/authorized_keys
    done'
  local current
  current=$(rex hosts --json 2>/dev/null \
    | jq -r --arg l "dc-$name" '.hosts[] | select(.host.label == $l) | .host.endpoints | join(" ")')
  if [[ -z $current ]]; then
    rex hosts add "dc-$name" "$endpoint" >/dev/null || return 0
  elif [[ $current != $endpoint ]]; then
    rex hosts edit "dc-$name" --endpoint "$endpoint" >/dev/null || return 0
  fi
  print -r -- "Rex: connect to dc-$name (rex -S dc-$name ls, or the Rex app)"
}

alias dc-exec='devcontainer exec --remote-env "SSH_AUTH_SOCK=$DC_SSH_SOCK"'
alias dc='devcontainer exec --remote-env "SSH_AUTH_SOCK=$DC_SSH_SOCK" zsh'

dc-stop() {
  local projects p
  projects=$(docker ps -aq --filter "label=devcontainer.local_folder" \
    | xargs -r docker inspect --format '{{ index .Config.Labels "com.docker.compose.project" }}' 2>/dev/null \
    | sort -u | grep -v '^$')
  for p in ${(f)projects}; do
    docker ps -q --filter "label=com.docker.compose.project=$p" | xargs -r docker stop
  done
  docker ps -q --filter "label=devcontainer.local_folder" | xargs -r docker stop
}

dc-rm() {
  local projects p
  projects=$(docker ps -aq --filter "label=devcontainer.local_folder" \
    | xargs -r docker inspect --format '{{ index .Config.Labels "com.docker.compose.project" }}' 2>/dev/null \
    | sort -u | grep -v '^$')
  for p in ${(f)projects}; do
    docker ps -aq --filter "label=com.docker.compose.project=$p" | xargs -r docker rm -f
  done
  docker ps -aq --filter "label=devcontainer.local_folder" | xargs -r docker rm -f
}
