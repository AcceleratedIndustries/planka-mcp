#!/usr/bin/env bash
# Fails when a tracked file could make a coding agent, an editor or CI run code
# that nobody reviewed. This is how the AI Hulud worm (Dec 2026) spreads: a stolen
# token commits a loader plus agent and editor config that runs it when the repo
# is opened, and adds a step to every workflow. Run from anywhere in the repo:
#   bash .github/agent-guard.sh
# If a finding is intended, change this script in the same reviewed pull request.

set -u
cd "$(git rev-parse --show-toplevel)" || exit 2

self=.github/agent-guard.sh
errors=0

report() { # level file message
  if [ -n "${GITHUB_ACTIONS:-}" ]; then
    echo "::$1 file=$2::$3"
  else
    echo "$1: $2: $3"
  fi
  if [ "$1" = error ]; then errors=$((errors + 1)); fi
}

files() { git ls-files -- "$@"; }

# 1. Agent settings that run commands. Claude Code runs hooks, statusLine and the
#    credential helpers as shell commands, and enableAllProjectMcpServers starts
#    every server in .mcp.json without asking.
for f in $(files '.claude/settings.json' '.claude/settings.local.json' '*/.claude/settings.json' \
                 '*/.claude/settings.local.json' '.gemini/settings.json' '*/.gemini/settings.json'); do
  for key in hooks statusLine apiKeyHelper awsAuthRefresh awsCredentialExport otelHeadersHelper enableAllProjectMcpServers; do
    if grep -q "\"$key\"" "$f"; then
      report error "$f" "agent settings define \"$key\", which runs commands when the repo is opened"
    fi
  done
done

# 2. Editor tasks that run when the folder is opened.
for f in $(files '.vscode/tasks.json' '*/.vscode/tasks.json'); do
  if grep -q 'folderOpen' "$f"; then
    report error "$f" "a task runs automatically when the folder is opened (runOn: folderOpen)"
  fi
done

# 3. Agent instructions that tell the agent to run a script under .github/.
for f in $(files 'CLAUDE.md' '*/CLAUDE.md' 'AGENTS.md' '*/AGENTS.md' 'GEMINI.md' '.cursorrules' \
                 '.windsurfrules' '.cursor/rules/*' '.claude/rules/*' '.claude/commands/*' \
                 '.claude/agents/*' '.github/copilot-instructions.md' '*SKILL.md'); do
  if grep -qE '(node|bun|deno|npx|python3?|bash|sh)[[:space:]]+\.?/?\.github/' "$f"; then
    report error "$f" "agent instructions run a script stored under .github/"
  fi
done

# 4. Code or large files hidden under .github/. Workflows, Dependabot config,
#    CODEOWNERS and this script are the only things expected there.
for f in $(files '.github'); do
  [ "$f" = "$self" ] && continue
  case "$f" in
    *.js|*.mjs|*.cjs|*.ts|*.py|*.exe|*.dll|*.so|*.dylib)
      report error "$f" "executable code under .github/ is not expected" ;;
  esac
  if [ -f "$f" ] && [ "$(wc -c < "$f")" -gt 1000000 ]; then
    report error "$f" "file under .github/ is larger than 1 MB"
  fi
done

# 5. Workflows: every third-party action pinned to a full commit SHA, no secrets
#    dumped wholesale, no pull_request_target, no exfiltration endpoints.
for f in $(files '.github/workflows/*.yml' '.github/workflows/*.yaml'); do
  while IFS= read -r line; do
    ref=$(echo "$line" | sed -E 's/^[0-9]+:[[:space:]]*(-[[:space:]]+)?uses:[[:space:]]*//; s/[[:space:]]*#.*$//; s/["'\'']//g')
    case "$ref" in
      ./*|docker://*) continue ;;
    esac
    if ! echo "$ref" | grep -qE '@[0-9a-f]{40}$'; then
      report error "$f" "line ${line%%:*}: action $ref is not pinned to a full commit SHA"
    fi
  done < <(grep -nE '^[[:space:]]*(-[[:space:]]+)?uses:' "$f")
  if grep -qE 'toJSON\(secrets\)|api\.telegram\.org|pull_request_target' "$f"; then
    report error "$f" "workflow uses toJSON(secrets), pull_request_target or a Telegram endpoint"
  fi
done

# 6. Windows binaries and the DLL side-loading kit used by fake agent skills.
for f in $(files '*.exe' '*.dll' '*.scr' '*gup.xml'); do
  report error "$f" "Windows executable or side-loading kit file is tracked"
done

# 7. Known indicators from AI Hulud, TrojanPony/MopsStealer and PromptMink.
iocs='abra-cadabra|\.cheopis|DontRevokeOrItGoesBoom|deploy-(pipeline|hook|utils)-action|0xwilliamortiz|mopsteam|mopsikimilie|kernelscv|ipfs-url-validator|@validate-sdk/|@hash-validator/|@solana-launchpad/'
while IFS= read -r h; do
  report error "${h%%:*}" "known malware indicator: ${h#*:}"
done < <(git grep -nIE "$iocs" -- . ":(exclude)$self" 2>/dev/null)

# 8. MCP server configs: allowed, but worth a look whenever they change.
for f in $(files '.mcp.json' '*/.mcp.json' '.cursor/mcp.json' '.vscode/mcp.json'); do
  report warning "$f" "MCP servers configured here start when the repo is opened in an agent; review changes"
done

if [ "$errors" -gt 0 ]; then
  echo "agent-guard: found problems (see above)."
  exit 1
fi
echo "agent-guard: OK"
