# shellcheck shell=sh
# Shared by the hooks in this folder.

# GUI programs start git with a minimal PATH
PATH="$PATH:$HOME/.local/share/mise/shims:/opt/homebrew/bin:/usr/local/bin:/home/linuxbrew/.linuxbrew/bin"

# gitleaks can't read a coloured diff and would report no leaks
export GIT_CONFIG_COUNT=2
export GIT_CONFIG_KEY_0=color.ui GIT_CONFIG_VALUE_0=false
export GIT_CONFIG_KEY_1=color.diff GIT_CONFIG_VALUE_1=false

cd "$(git rev-parse --show-toplevel)" || exit 1

block() {
  echo "Blocked: $1" >&2
  exit 1
}

command -v gitleaks >/dev/null 2>&1 ||
  block "gitleaks is not installed, so the changes can't be checked for leaks. Install it (github.com/gitleaks/gitleaks) and try again."

git diff --quiet -- .gitleaks.toml ||
  block ".gitleaks.toml has changes that are not staged, so the check may differ from the committed rules."

# usage: scan git|stdin [options]
scan() {
  command=$1
  shift
  gitleaks "$command" --redact --verbose --no-banner --no-color --config .gitleaks.toml "$@"
}

# Commit and tag addresses are public too
check_address() {
  case "$1" in
    *@users.noreply.github.com | noreply@github.com) ;;
    *) block "a commit or tag would publish your email address. Run: git config user.email <your GitHub noreply address>, then make the commit or tag again." ;;
  esac
}
