export ZSH="$HOME/.oh-my-zsh"
export ZSH_CUSTOM="${ZSH_CUSTOM:-$ZSH/custom}"

if [[ -f "$ZSH_CUSTOM/themes/spaceship.zsh-theme" ]] || [[ -f "$ZSH_CUSTOM/themes/spaceship/spaceship.zsh-theme" ]] || [[ -f "$ZSH/themes/spaceship.zsh-theme" ]]; then
  ZSH_THEME="spaceship"
else
  ZSH_THEME="robbyrussell"
fi

plugins=(git z fzf)
if [[ -d "$ZSH_CUSTOM/plugins/zsh-autosuggestions" ]] || [[ -d "$ZSH/plugins/zsh-autosuggestions" ]]; then
  plugins+=(zsh-autosuggestions)
fi

if [[ -x /opt/homebrew/bin/brew ]]; then
  eval "$(/opt/homebrew/bin/brew shellenv)"
elif [[ -x /usr/local/bin/brew ]]; then
  eval "$(/usr/local/bin/brew shellenv)"
fi

source "$ZSH/oh-my-zsh.sh"

[[ $- == *i* ]] && stty -ixon 2>/dev/null

zmodload zsh/complist
zstyle ':completion:*' menu select
bindkey -M menuselect 'h' vi-backward-char
bindkey -M menuselect 'j' vi-down-line-or-history
bindkey -M menuselect 'k' vi-up-line-or-history
bindkey -M menuselect 'l' vi-forward-char
bindkey -M menuselect '\e' send-break
bindkey -M menuselect '\r' accept-line

bindkey '^ ' autosuggest-accept
bindkey '^P' up-line-or-search
bindkey '^N' down-line-or-search

if command -v nvim >/dev/null 2>&1; then
  export EDITOR='nvim'
  export VISUAL='nvim'
  alias vim='nvim'
else
  export EDITOR='vim'
  export VISUAL='vim'
fi

[[ -f "$HOME/.local/bin/env" ]] && source "$HOME/.local/bin/env"
[[ -d "$HOME/.local/bin" ]] && export PATH="$HOME/.local/bin:$PATH"
[[ -d "/usr/local/go/bin" ]] && export PATH="$PATH:/usr/local/go/bin"
[[ -d "$HOME/.luarocks/bin" ]] && export PATH="$HOME/.luarocks/bin:$PATH"
[[ -d "$HOME/.cargo/bin" ]] && export PATH="$HOME/.cargo/bin:$PATH"

# fnm (fast Node version manager) — Graphite CLI depends on Node
[[ -s "$HOME/.local/bin/fnm" ]] && eval "$(fnm env --use-on-cd --shell zsh)"

export BUN_INSTALL="$HOME/.bun"
[[ -s "$BUN_INSTALL/_bun" ]] && source "$BUN_INSTALL/_bun"
[[ -d "$BUN_INSTALL/bin" ]] && export PATH="$BUN_INSTALL/bin:$PATH"

export FLYCTL_INSTALL="$HOME/.fly"
[[ -d "$FLYCTL_INSTALL/bin" ]] && export PATH="$FLYCTL_INSTALL/bin:$PATH"

export PNPM_HOME="$HOME/.local/share/pnpm"
[[ -d "$PNPM_HOME" ]] && export PATH="$PNPM_HOME:$PATH"

[[ -f "$HOME/.zsh_secrets" ]] && source "$HOME/.zsh_secrets"

claude() {
  (
    unset ANTHROPIC_BASE_URL
    unset ANTHROPIC_AUTH_TOKEN
    command claude "$@"
  )
}

z-claude() {
  if [[ -z "${MY_ZAI_AUTH_TOKEN:-}" ]]; then
    echo "[warn] MY_ZAI_AUTH_TOKEN is not set" >&2
    return 1
  fi

  ANTHROPIC_BASE_URL="https://api.z.ai/api/anthropic" \
  ANTHROPIC_AUTH_TOKEN="$MY_ZAI_AUTH_TOKEN" \
  ANTHROPIC_DEFAULT_OPUS_MODEL="glm-5.1" \
  ANTHROPIC_DEFAULT_SONNET_MODEL="glm-5.1" \
  ANTHROPIC_DEFAULT_HAIKU_MODEL="glm-5.1" \
  command claude --model GLM-5.1 "$@"
}

claude-update() {
  local dotfiles_dir="$HOME/repos/dotfiles"
  local message="Update CLAUDE.md (or settings.json if necessary) within ${dotfiles_dir}/.claude with this guidance: $1"
  z-claude -p "$message" --dangerously-skip-permissions | cat
  commit && git push
}

tmux-help() {
  local message="How to do this in tmux: $1. Keep it super short, only answer this question specifically"
  claude --model haiku --effort low -p "$message" --dangerously-skip-permissions | cat
}

clearn() {
  local prompt
  if [ -t 0 ]; then
    prompt="$*"
  else
    prompt=$(</dev/stdin)
  fi

  if [[ -z "$prompt" ]]; then
    prompt="Use learn-mode. Ask me what I want to learn, then tutor me without giving direct answers or copyable solutions."
  else
    prompt="Use learn-mode. Tutor me through this without giving direct answers or copyable solutions: ${prompt}"
  fi

  codex --sandbox read-only --ask-for-approval never -- "$prompt"
}

claude-commit() {
  z-claude -p "commit changes"
}

if [[ -x "$HOME/.bun/bin/bun" && -f "$HOME/.claude/plugins/marketplaces/thedotmack/plugin/scripts/worker-service.cjs" ]]; then
  claude-mem() {
    "$HOME/.bun/bin/bun" "$HOME/.claude/plugins/marketplaces/thedotmack/plugin/scripts/worker-service.cjs" "$@"
  }
fi

if [[ -n "$SSH_TTY" ]]; then
  cb() { printf '\033]52;c;%s\a' "$(base64 | tr -d '\n')" > /dev/tty; }
elif command -v pbcopy >/dev/null 2>&1; then
  alias cb='pbcopy'
elif command -v xclip >/dev/null 2>&1; then
  alias cb='xclip -sel clipboard'
fi

if command -v starship >/dev/null 2>&1; then
  eval "$(starship init zsh)"
fi
link_shared_definitions() {
  local dotfiles_dir="${DOTFILES_DIR:-${${(%):-%N}:A:h:h}}"
  local agents_source="$dotfiles_dir/shared/agents/pi-codex"
  local skills_source="$dotfiles_dir/shared/skills"
  local agent_name base agent_dir
  local -a omp_agent_names=(check-runner enemy explorer git-commit-specialist reader strategist surveyor technical-architect ui-designer ui-implementer)
  local -a pi_agent_names=(check-runner enemy explorer git-commit-specialist reader strategist surveyor technical-architect ui-designer ui-implementer)
  local -a omp_bases=("$HOME/.omp/agent")

  [[ -d "$agents_source" ]] || return 0

  for base in "$HOME"/.omp/profiles/*/agent(N/); do
    omp_bases+=("$base")
  done

  for base in "${omp_bases[@]}"; do
    agent_dir="$base/agents"
    mkdir -p "$agent_dir"
    for agent_name in "${omp_agent_names[@]}"; do
      [[ -e "$agent_dir/$agent_name.md" || -L "$agent_dir/$agent_name.md" ]] && continue
      ln -s "$agents_source/$agent_name.md" "$agent_dir/$agent_name.md"
    done

    if [[ -d "$skills_source" && ! -e "$base/skills" ]]; then
      ln -s "$skills_source" "$base/skills"
    fi
  done

  agent_dir="$HOME/.pi/agent/agents"
  mkdir -p "$agent_dir"
  for agent_name in "${pi_agent_names[@]}"; do
    [[ -e "$agent_dir/$agent_name.md" || -L "$agent_dir/$agent_name.md" ]] && continue
    ln -s "$agents_source/$agent_name.md" "$agent_dir/$agent_name.md"
  done
}

link_shared_definitions

alias mini="ssh mbn@mini-1"
alias nihao="omp --profile china"
alias mix="omp --profile mix --plan-yolo --plan-yolo-into=anthropic/claude-opus-5-6:medium"
alias omp-claude="omp --profile claude"
alias omp-codex="omp --profile codex"

export NVM_DIR="$HOME/.nvm"
[ -s "$NVM_DIR/nvm.sh" ] && \. "$NVM_DIR/nvm.sh"  # This loads nvm
[ -s "$NVM_DIR/bash_completion" ] && \. "$NVM_DIR/bash_completion"  # This loads nvm bash_completion


export PATH="$HOME/.local/bin:$PATH"
