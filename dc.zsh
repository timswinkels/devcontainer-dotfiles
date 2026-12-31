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
# Claude skills: dc-up clones them from DC_SKILLS_REPO in the container. Never mount the host's
# own clone, for the same reason: Claude on the host follows those files too.

DC_REPO_DIR=${${(%):-%x}:A:h}
# What containers clone. Set it to use a fork, or a git bundle inside the container.
: ${DC_REPO_URL:=https://github.com/timswinkels/devcontainer-dotfiles}
DC_SSH_SOCK=/run/host-services/ssh-auth.sock
# DC_SKILLS_REPO: git URL of a repo with skills/<name>/SKILL.md and optionally agents/*.md, for
# Claude Code in the container. Not set here: without it dc-up adds no skills.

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
  # install.sh writes these into the container
  local -a settings
  local zone=$(readlink /etc/localtime 2>/dev/null)
  [[ $zone == */zoneinfo/?* ]] && settings+=(--remote-env "TZ=${zone#*/zoneinfo/}")
  local name=$(git config --file ~/.gitconfig.local user.name 2>/dev/null)
  local email=$(git config --file ~/.gitconfig.local user.email 2>/dev/null)
  [[ -n $name ]] && settings+=(--remote-env "DC_GIT_NAME=$name")
  [[ -n $email ]] && settings+=(--remote-env "DC_GIT_EMAIL=$email")
  local result
  result=$(devcontainer up \
    --dotfiles-repository "$DC_REPO_URL" \
    --dotfiles-target-path '~/devcontainer-dotfiles' \
    --dotfiles-install-command install.sh \
    --additional-features "$(jq -c . "$DC_REPO_DIR/features.json")" \
    "${mounts[@]}" \
    --remote-env "SSH_AUTH_SOCK=$DC_SSH_SOCK" \
    "${settings[@]}" \
    "$@") || { print -r -- "$result"; return 1; }
  print -r -- "$result"
  _dc_sshd_local "$result"
  _dc_claude_skills "$result"
  _dc_rex_register "$result"
}

# The sshd feature listens on port 2222 for every container on the same network.
# Rex doesn't need that (see ssh_config), so keep it inside the container.
_dc_sshd_local() {
  local id
  id=$(jq -r '.containerId // empty' <<<"$1" 2>/dev/null)
  [[ -n $id ]] || return 0
  docker exec -u root "$id" sh -c '
    [ -x /usr/sbin/sshd ] && [ ! -e /etc/ssh/sshd_config.d/00-local.conf ] || exit 0
    [ -d /etc/ssh/sshd_config.d ] || exit 1
    printf "ListenAddress 127.0.0.1\nPasswordAuthentication no\n" > /etc/ssh/sshd_config.d/00-local.conf
    [ ! -x /etc/init.d/ssh ] || /etc/init.d/ssh restart' >/dev/null 2>&1 ||
    print -u2 "dc-up: could not limit sshd to the container itself"
}

# Clones DC_SKILLS_REPO into Claude's config folder in the container, or pulls it, and links its
# skills and agents. That folder can hold other skills, and can be a volume: it only touches its
# own links.
_dc_claude_skills() {
  [[ -n $DC_SKILLS_REPO ]] || return 0
  local id user
  id=$(jq -r '.containerId // empty' <<<"$1" 2>/dev/null)
  user=$(jq -r '.remoteUser // empty' <<<"$1" 2>/dev/null)
  [[ -n $id && -n $user ]] || return 0
  docker exec -u "$user" -e "SSH_AUTH_SOCK=$DC_SSH_SOCK" -e "DC_SKILLS_REPO=$DC_SKILLS_REPO" "$id" sh -c '
    warn() { echo "dc-up: $*" >&2; }
    dst=${CLAUDE_CONFIG_DIR:-$HOME/.claude}
    mkdir -p "$dst/skills" "$dst/agents" && cd "$dst" || exit 1
    # Fail instead of waiting for a password
    export GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND="ssh -o BatchMode=yes -o ConnectTimeout=10"
    # The same as in install.sh, for a shell that does not read ~/.zshrc
    [ ! -S "$SSH_AUTH_SOCK" ] || [ -w "$SSH_AUTH_SOCK" ] ||
      sudo -n chown "$(id -u)" "$SSH_AUTH_SOCK" 2>/dev/null

    if [ ! -e skills-repo ]; then
      git clone -q -- "$DC_SKILLS_REPO" skills-repo || exit 1
    elif [ -n "$(git -C skills-repo status --porcelain)" ]; then
      warn "$dst/skills-repo has uncommitted changes, so it is not updated"
    else
      git -C skills-repo remote set-url origin "$DC_SKILLS_REPO"
      git -C skills-repo pull -q --ff-only || warn "could not update $dst/skills-repo"
    fi

    # Skills that are gone from the repo
    for link in skills/* agents/*.md; do
      case $(readlink "$link") in
        ../skills-repo/*) [ -e "$link" ] || rm "$link" ;;
      esac
    done
    n=0
    for item in skills-repo/skills/*/ skills-repo/agents/*.md; do
      [ -e "$item" ] || continue
      item=${item%/}
      link=${item#skills-repo/}
      if [ "$(readlink "$link")" != "../$item" ]; then
        if [ -e "$link" ] || [ -L "$link" ]; then
          warn "$dst/$link already exists, so the one from the repo is not used"
          continue
        fi
        ln -s "../$item" "$link" || continue
      fi
      n=$((n + 1))
    done
    echo "Claude: $n skills and agents from $dst/skills-repo ($(git -C skills-repo log -1 --format="%h %s"))"' ||
    print -u2 "dc-up: could not get the Claude skills from $DC_SKILLS_REPO"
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
  docker exec "$id" sh -c 'command -v rex && test -x /usr/sbin/sshd' >/dev/null 2>&1 || return 0
  folder=$(docker inspect --format '{{ index .Config.Labels "devcontainer.local_folder" }}' "$id") || return 0
  name=${${${folder:t}:l}//[^a-z0-9-]/-}
  endpoint="ssh://$user@dc-${id:0:12}"
  ssh-add -L 2>/dev/null | awk '/^ssh-/ {print $1, $2}' | docker exec -i -u "$user" "$id" sh -c '
    umask 077; mkdir -p ~/.ssh; touch ~/.ssh/authorized_keys
    while IFS= read -r key; do
      grep -qxF "$key" ~/.ssh/authorized_keys || printf "%s\n" "$key" >> ~/.ssh/authorized_keys
    done'
  local current
  current=$(rex hosts --json 2>/dev/null \
    | jq -r --arg l "dc-$name" '.hosts[] | select(.host.label == $l) | .host.endpoints | join(" ")')
  if [[ -z $current ]]; then
    rex hosts add "dc-$name" "$endpoint" >/dev/null
  elif [[ $current != $endpoint ]]; then
    rex hosts edit "dc-$name" --endpoint "$endpoint" >/dev/null
  fi
  print -r -- "Rex: connect to dc-$name (rex -S dc-$name ls, or the Rex app)"
}

alias dc-exec='devcontainer exec --remote-env "SSH_AUTH_SOCK=$DC_SSH_SOCK"'
alias dc='devcontainer exec --remote-env "SSH_AUTH_SOCK=$DC_SSH_SOCK" zsh'

dc-stop() {
  local projects
  projects=$(docker ps -aq --filter "label=devcontainer.local_folder" \
    | xargs -r docker inspect --format '{{ index .Config.Labels "com.docker.compose.project" }}' 2>/dev/null \
    | sort -u | grep -v '^$')
  for p in ${(f)projects}; do
    docker ps -q --filter "label=com.docker.compose.project=$p" | xargs -r docker stop
  done
  docker ps -q --filter "label=devcontainer.local_folder" | xargs -r docker stop
}

dc-rm() {
  local projects
  projects=$(docker ps -aq --filter "label=devcontainer.local_folder" \
    | xargs -r docker inspect --format '{{ index .Config.Labels "com.docker.compose.project" }}' 2>/dev/null \
    | sort -u | grep -v '^$')
  for p in ${(f)projects}; do
    docker ps -aq --filter "label=com.docker.compose.project=$p" | xargs -r docker rm -f
  done
  docker ps -aq --filter "label=devcontainer.local_folder" | xargs -r docker rm -f
}
