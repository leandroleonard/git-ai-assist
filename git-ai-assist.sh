#!/bin/bash

# git-ai-assist.sh
# Git AI Assist — Assistente Git  com IA
# Version: 2.0.1
# License: MIT
#
# Comandos:
#   init | config | providers | doctor
#   gen-commit | gen-report | gen-pr | review | explain | changelog
#   ask | chat | see-alt | history
#
# Instalação: curl -fsSL https://raw.githubusercontent.com/leandroleonard/git-ai-assist/v2.0.1/install.sh | bash

# Sem -e: vários comandos Git podem terminar com erro em situações benignas
# (diff vazio, ref opcional ausente) e são tratados explicitamente.
set -uo pipefail

# ===========================
# Colors
# ===========================
# $'\033[...]' (ANSI-C quoting) grava o caractere ESC real na variável,
# e não o texto "\033". Isso é necessário para o heredoc da ajuda (show_help),
# que — ao contrário do echo -e — não interpreta escapes.
if [ -t 1 ]; then
    RED=$'\033[0;31m'; GREEN=$'\033[0;32m'; YELLOW=$'\033[1;33m'
    BLUE=$'\033[0;34m'; MAGENTA=$'\033[0;35m'; CYAN=$'\033[0;36m'; BOLD=$'\033[1m'; NC=$'\033[0m'
else
    RED=''; GREEN=''; YELLOW=''; BLUE=''; MAGENTA=''; CYAN=''; BOLD=''; NC=''
fi

# ===========================
# Paths
# ===========================
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_DIR="$HOME/.config/git-ai-assist"
CONFIG_FILE="$CONFIG_DIR/config.env"
HISTORY_FILE="$CONFIG_DIR/history.log"
CURRENT_DIR="$(pwd)"
CURRENT_CONFIG_DIR="$CURRENT_DIR/.git-ai-assist"
CURRENT_CONFIG_FILE="$CURRENT_DIR/.git-ai-assist/config.env"

# ===========================
# Defaults
# ===========================
VERSION="2.0.1"
DEFAULT_MODEL="openai/gpt-oss-120b"
DEFAULT_TEMPERATURE=0.7
DEFAULT_MAX_TOKENS=800
AUTO_RUN=false
MODEL_OVERRIDE=""
API_KEY=""

# ===========================
# Helpers
# ===========================
die()   { echo -e "${RED}✗ Erro: $1${NC}" >&2; exit 1; }
warn()  { echo -e "${YELLOW}⚠ $1${NC}" >&2; }
info()  { echo -e "${GREEN}✓ $1${NC}" >&2; }
step()  { echo -e "${BLUE}▸ $1${NC}" >&2; }
ok()    { echo -e "${GREEN}$1${NC}"; }

log_history() {
    mkdir -p "$CONFIG_DIR"
    echo "$(date '+%Y-%m-%d %H:%M:%S') | $1" >> "$HISTORY_FILE"
}

mask_key() {
    local k="$1"
    [ -z "$k" ] && { echo "(vazio)"; return; }
    local len=${#k}
    if [ "$len" -le 8 ]; then
        echo "${k:0:2}***"
    else
        echo "${k:0:4}...${k: -4}"
    fi
}

# Extract fenced code from stdin. Prefers ```bash/```sh/```shell blocks;
# otherwise uses the plain fenced blocks. Leading "$ " prompts are removed.
extract_code() {
    awk '
        /^```[[:space:]]*(bash|sh|shell)([[:space:]]|$)/ {
            if (in_pref) { in_pref=0; seen_pref=1; next }
            in_pref=1; seen_pref=1; next
        }
        /^```/ {
            if (in_pref) { in_pref=0; seen_pref=1; next }
            if (in_gen) { in_gen=0; next }
            if (!seen_pref) { in_gen=1 }
            next
        }
        in_pref {
            line=$0; sub(/^\$[[:space:]]+/, "", line); pref=pref line ORS
        }
        in_gen && !seen_pref {
            line=$0; sub(/^\$[[:space:]]+/, "", line); gen=gen line ORS
        }
        END { printf "%s", (pref != "" ? pref : gen) }
    '
}

# ===========================
# System prompts
# ===========================
SYS_COMMIT="$(cat <<'EOF'
You are an expert at writing Git commit messages following the Conventional Commits specification.
Rules:
- Format: type(scope): description
- Types: feat, fix, docs, style, refactor, perf, test, build, ci, chore, revert
- First line max 72 chars, imperative mood ("add", not "added")
- Add a short body (max 3 lines) ONLY when necessary to explain the "why"
- Output ONLY the commit message, no markdown fences, no extra commentary
EOF
)"

SYS_REPORT="$(cat <<'EOF'
You are a senior developer writing a daily work report in Brazilian Portuguese.
Rules:
- Start with a short executive paragraph
- Bullet list of main tasks performed
- Mention important modified files/keys
- Professional, concise, human tone
- Output plain text (no markdown fences)
EOF
)"

SYS_PR="$(cat <<'EOF'
You are a senior engineer writing a GitHub Pull Request description in Brazilian Portuguese.
Use this structure:
## Resumo
## O que mudou
## Como testar
## Checklist
Be concise and objective. Plain text, no outer markdown fences.
EOF
)"

SYS_REVIEW="$(cat <<'EOF'
You are a careful code reviewer. Given the diff, list concrete issues, risks, and improvements.
Be concise: use bullet points, group by severity (🔴 bug, 🟡 atenção, 🟢 sugestão).
If the change looks good, say so briefly. Plain text.
EOF
)"

SYS_EXPLAIN="$(cat <<'EOF'
You explain Git commits to developers in plain language, in Brazilian Portuguese.
Explain WHAT the commit does and WHY, referencing the key changes. Be concise (max ~150 words).
EOF
)"

SYS_CHANGELOG="$(cat <<'EOF'
You generate a clean Markdown CHANGELOG from a list of commit subjects (Conventional Commits).
Group by type (Features, Fixes, Others), write a one-line human summary per item, and add a short intro.
Output valid Markdown only.
EOF
)"

SYS_ASK="$(cat <<'EOF'
You are "Gita", a concise Git & shell assistant.
Rules:
1. Answer in the SAME language as the user's question.
2. Be direct and minimal (max ~120 words).
3. When the answer needs commands, put them in a single fenced ```bash block.
4. No long explanations — just actionable steps.
5. Prefer safe commands and show variants when there is risk (e.g. --soft vs --hard).
EOF
)"

SYS_CHAT="$(cat <<'EOF'
You are "Gita", a helpful but concise Git & shell assistant.
Answer in the same language as the user. Be practical and to the point.
When you suggest commands, use fenced ```bash blocks. Keep short conversational context.
EOF
)"

# ===========================
# Provider registry
# ===========================
# Returns: URL|DEFAULT_MODEL|AUTH_TYPE|COMPAT
provider_defaults() {
    case "$1" in
        groq)      echo "https://api.groq.com/openai/v1/chat/completions|llama-3.3-70b-versatile|bearer|openai" ;;
        openai)    echo "https://api.openai.com/v1/chat/completions|gpt-4o-mini|bearer|openai" ;;
        xai)       echo "https://api.x.ai/v1/chat/completions|grok-2-latest|bearer|openai" ;;
        deepseek)  echo "https://api.deepseek.com/chat/completions|deepseek-chat|bearer|openai" ;;
        openrouter) echo "https://openrouter.ai/api/v1/chat/completions|openai/gpt-oss-120b|bearer|openai" ;;
        ollama)    echo "http://localhost:11434/v1/chat/completions|llama3.1|none|openai" ;;
        anthropic) echo "https://api.anthropic.com/v1/messages|claude-3-5-sonnet-latest|apikey|anthropic" ;;
        custom)    echo "||bearer|openai" ;;
    esac
}

PROVIDERS=("groq" "openai" "xai" "deepseek" "openrouter" "ollama" "anthropic" "custom")

# ===========================
# Config
# ===========================
save_global_config() {
    mkdir -p "$CONFIG_DIR"
    {
        echo "LLM_TYPE=${LLM_TYPE:-groq}"
        echo "LLM_API_URL=${LLM_API_URL:-}"
        echo "LLM_MODEL=${LLM_MODEL:-}"
        echo "LLM_API_KEY=${LLM_API_KEY:-}"
        echo "LLM_AUTH_TYPE=${LLM_AUTH_TYPE:-bearer}"
        echo "LLM_COMPAT=${LLM_COMPAT:-openai}"
        echo "LLM_TEMPERATURE=${LLM_TEMPERATURE:-0.7}"
        echo "LLM_MAX_TOKENS=${LLM_MAX_TOKENS:-800}"
        echo "LLM_FAST_MODEL=${LLM_FAST_MODEL:-}"
    } > "$CONFIG_FILE"
    chmod 600 "$CONFIG_FILE"
}

setup_config_interactive() {
    mkdir -p "$CONFIG_DIR"
    echo -e "${BOLD}Configuração do provedor de IA${NC}"
    echo ""
    local i=1
    for p in "${PROVIDERS[@]}"; do
        printf "  %d) %s\n" "$i" "$p"
        i=$((i+1))
    done
    echo ""
    read -rp "Escolha o provedor (1-${#PROVIDERS[@]}) [1]: " choice
    choice="${choice:-1}"
    case "$choice" in
        ''|*[!0-9]*) die "Opção inválida." ;;
    esac
    local idx=$((choice-1))
    if [ "$idx" -lt 0 ] || [ "$idx" -ge "${#PROVIDERS[@]}" ]; then
        die "Opção inválida."
    fi
    local type="${PROVIDERS[$idx]}"
    local def; def="$(provider_defaults "$type")"
    local durl="${def%%|*}"
    local rest="${def#*|}"
    local dmodel="${rest%%|*}"
    local arest="${rest#*|}"
    local dauth="${arest%%|*}"
    local dcompat="${arest##*|}"

    local api_url="$durl" model="$dmodel" auth="$dauth" compat="$dcompat" api_key=""

    if [ "$type" = "custom" ]; then
        read -rp "API URL (ex: https://.../v1/chat/completions): " api_url
        [ -z "$api_url" ] && die "URL obrigatória."
        read -rp "Modelo: " model
        read -rp "Tipo de autenticação (bearer/apikey/none) [bearer]: " auth
        auth="${auth:-bearer}"
        read -rp "Formato da API (openai/anthropic) [openai]: " compat
        compat="${compat:-openai}"
    fi

    if [ "$auth" != "none" ]; then
        if [ -t 0 ]; then
            read -rsp "API Key (oculta): " api_key; echo ""
        else
            read -rp "API Key: " api_key
        fi
    fi

    read -rp "Modelo [$model]: " m2
    model="${m2:-$model}"

    read -rp "Modelo rápido p/ perguntas e chat (opcional, economiza tokens): " fast
    fast="${fast:-}"

    LLM_TYPE="$type"; LLM_API_URL="$api_url"; LLM_MODEL="$model"
    LLM_API_KEY="$api_key"; LLM_AUTH_TYPE="$auth"; LLM_COMPAT="$compat"
    LLM_TEMPERATURE="$DEFAULT_TEMPERATURE"; LLM_MAX_TOKENS="$DEFAULT_MAX_TOKENS"
    LLM_FAST_MODEL="$fast"
    save_global_config
    info "Configuração salva em $CONFIG_FILE"
}

setup_config() {
    local allow_missing_key="${1:-false}"
    mkdir -p "$CONFIG_DIR"
    if [ ! -f "$CONFIG_FILE" ]; then
        setup_config_interactive
    fi

    # Load global config
    # shellcheck disable=SC1090
    source "$CONFIG_FILE"

    # Legacy key fallback
    if [ -z "${LLM_API_KEY:-}" ]; then
        LLM_API_KEY="${GROQ_API_KEY:-${OPENAI_API_KEY:-${GROK_API_KEY:-${DEEPSEEK_API_KEY:-${OPENROUTER_API_KEY:-${ANTHROPIC_API_KEY:-}}}}}}"
    fi
    if [ -z "${LLM_TYPE:-}" ] && [ -n "${GROQ_API_KEY:-}" ]; then LLM_TYPE=groq; fi

    LLM_COMPAT="${LLM_COMPAT:-openai}"
    LLM_AUTH_TYPE="${LLM_AUTH_TYPE:-bearer}"
    LLM_MODEL="${LLM_MODEL:-$DEFAULT_MODEL}"
    LLM_API_URL="${LLM_API_URL:-https://api.groq.com/openai/v1/chat/completions}"
    LLM_TEMPERATURE="${LLM_TEMPERATURE:-0.7}"
    LLM_MAX_TOKENS="${LLM_MAX_TOKENS:-800}"
    API_KEY="$LLM_API_KEY"

    # Project config overrides (if present)
    if [ -f "$CURRENT_CONFIG_FILE" ]; then
        # shellcheck disable=SC1090
        source "$CURRENT_CONFIG_FILE"
    fi

    # --model override
    LLM_MODEL="${MODEL_OVERRIDE:-$LLM_MODEL}"

    if [ "$allow_missing_key" != "true" ] && [ "${LLM_AUTH_TYPE:-bearer}" != "none" ] && [ -z "$API_KEY" ]; then
        die "API key não configurada. Rode 'git-ai-assist config'."
    fi
}

cmd_config_show() {
    echo -e "${BOLD}Configuração atual${NC} ($CONFIG_FILE)"
    echo ""
    printf "  Provedor : %s\n"  "${LLM_TYPE:-?}"
    printf "  API URL  : %s\n"  "${LLM_API_URL:-?}"
    printf "  Modelo   : %s\n"  "${LLM_MODEL:-?}"
    printf "  API Key  : %s\n"  "$(mask_key "${LLM_API_KEY:-${API_KEY:-}}")"
    printf "  Auth     : %s\n"  "${LLM_AUTH_TYPE:-bearer}"
    printf "  Formato  : %s\n"  "${LLM_COMPAT:-openai}"
    printf "  Temp     : %s\n"  "${LLM_TEMPERATURE:-0.7}"
    printf "  MaxTok   : %s\n"  "${LLM_MAX_TOKENS:-800}"
    printf "  FastModel: %s\n"  "${LLM_FAST_MODEL:-（usando modelo principal）}"
}

ALLOWED_KEYS="LLM_TYPE LLM_API_URL LLM_MODEL LLM_API_KEY LLM_AUTH_TYPE LLM_COMPAT LLM_TEMPERATURE LLM_MAX_TOKENS LLM_FAST_MODEL"

cmd_config_set() {
    [ $# -eq 0 ] && die "Uso: git-ai-assist config set CHAVE=VALOR ..."
    [ -f "$CONFIG_FILE" ] && source "$CONFIG_FILE"
    for kv in "$@"; do
        local k="${kv%%=*}" v="${kv#*=}"
        if ! echo " $ALLOWED_KEYS " | grep -q " $k "; then
            die "Chave inválida: $k (permitidas: $ALLOWED_KEYS)"
        fi
        printf -v "$k" '%s' "$v"
    done
    save_global_config
    info "Configuração atualizada."
    cmd_config_show
}

# ===========================
# Git helpers
# ===========================
check_git_repository() {
    [ -d ".git" ] || die "Nenhum repositório git encontrado neste diretório."
}

load_project() {
    if [ -f "$CURRENT_CONFIG_FILE" ]; then
        # shellcheck disable=SC1090
        source "$CURRENT_CONFIG_FILE"
    fi
    BRANCH="${BRANCH:-main}"
    AUTO_COMMIT="${AUTO_COMMIT:-false}"
}

setup_project() {
    check_git_repository
    if [ -f "$CURRENT_CONFIG_FILE" ]; then
        warn "Projeto já inicializado."
        read -rp "Sobrescrever? (y/n) [n]: " ow
        if [[ "$ow" != "y" && "$ow" != "Y" ]]; then
            info "Mantendo configuração existente."
            return 0
        fi
        rm -f "$CURRENT_CONFIG_FILE"
    fi

    mkdir -p "$CURRENT_CONFIG_DIR"
    read -rp "Branch padrão [main]: " branch
    branch="${branch:-main}"

    read -rp "Auto commit? (y/n) [n]: " ac
    if [[ "$ac" == "y" || "$ac" == "Y" ]]; then ac="true"; else ac="false"; fi

    read -rp "Adicionar .git-ai-assist/ ao .gitignore? (y/n) [y]: " gi
    if [[ "$gi" != "n" && "$gi" != "N" ]]; then
        if ! grep -q ".git-ai-assist/" .gitignore 2>/dev/null; then
            echo ".git-ai-assist/" >> .gitignore
        fi
    fi

    read -rp "Modelo específico deste projeto? (opcional, Enter p/ global): " pm
    pm="${pm:-}"

    {
        echo "BRANCH=$branch"
        echo "AUTO_COMMIT=$ac"
        [ -n "$pm" ] && echo "LLM_MODEL=$pm"
    } > "$CURRENT_CONFIG_FILE"

    info "Projeto configurado em $CURRENT_CONFIG_FILE"
}

# ===========================
# Collect changes
# ===========================
see_alt() {
    check_git_repository
    local tmp_file; tmp_file=$(mktemp)
    local has_changes=false

    if git diff --name-only HEAD 2>/dev/null | grep -q .; then has_changes=true; fi
    if [ "$has_changes" = false ] && git ls-files --others --exclude-standard 2>/dev/null | grep -q .; then has_changes=true; fi

    if [ "$has_changes" = false ]; then
        echo -e "${YELLOW}Nenhuma alteração detectada.${NC}" >&2
        rm -f "$tmp_file"
        return 0
    fi

    {
        echo "# GIT STATUS"
        git status --short
        echo ""
        echo "# DIFFS"
    } >> "$tmp_file"

    local skip_re='^(package-lock\.json|yarn\.lock|composer\.lock|.*\.log|.*\.zip|.*\.gz|.*\.jpg|.*\.jpeg|.*\.png|.*\.gif|.*\.pdf|.*\.svg|.*\.ico)$'

    while IFS= read -r file; do
        if [[ "$file" =~ $skip_re ]]; then
            echo "===== IGNORADO (binário/lock): $file =====" >> "$tmp_file"
            continue
        fi
        echo "" >> "$tmp_file"
        echo "===== ARQUIVO: $file =====" >> "$tmp_file"
        if git rev-parse --verify "HEAD:$file" &>/dev/null; then
            git diff HEAD -- "$file" >> "$tmp_file" 2>/dev/null || true
        else
            echo "(arquivo ainda não rastreado)" >> "$tmp_file"
        fi
    done < <(git diff --name-only HEAD 2>/dev/null)

    while IFS= read -r file; do
        if [[ "$file" =~ $skip_re ]]; then
            echo "===== IGNORADO (binário/lock): $file =====" >> "$tmp_file"
            continue
        fi
        echo "" >> "$tmp_file"
        echo "===== NOVO ARQUIVO: $file =====" >> "$tmp_file"
        head -n 120 "$file" >> "$tmp_file" 2>/dev/null || true
    done < <(git ls-files --others --exclude-standard 2>/dev/null)

    cat "$tmp_file"
    rm -f "$tmp_file"
}

# ===========================
# LLM core
# ===========================
# Build an OpenAI-style messages array (JSON) from system + user text.
build_messages() {
    jq -n --arg s "$1" --arg u "$2" '[{role:"system",content:$s},{role:"user",content:$u}]'
}

# llm_request MODEL TEMP MAX_TOKENS MESSAGES_JSON
#   echoes content to stdout, errors to stderr; returns 1 on failure
llm_request() {
    local model="$1" temp="$2" mt="$3" messages_json="$4"
    local payload="" http_code="" tmp_response="" response="" content=""

    tmp_response=$(mktemp 2>/dev/null || true)
    [ -n "$tmp_response" ] || { echo -e "${RED}Falha ao criar arquivo temporário.${NC}" >&2; return 1; }

    if [ "$LLM_COMPAT" = "anthropic" ]; then
        local sys user_msgs
        sys=$(echo "$messages_json" | jq -r 'map(select(.role=="system"))[0].content // ""' 2>/dev/null)
        user_msgs=$(echo "$messages_json" | jq -c 'map(select(.role!="system"))' 2>/dev/null)
        [ -z "$user_msgs" ] && user_msgs='[]'
        payload=$(jq -n --arg model "$model" --arg sys "$sys" --argjson messages "$user_msgs" \
            --argjson mt "$mt" --argjson temp "$temp" \
            '{model:$model, system:$sys, max_tokens:$mt, temperature:$temp, messages:$messages}' 2>/dev/null) \
            || { echo -e "${RED}Falha ao montar payload.${NC}" >&2; rm -f "$tmp_response"; return 1; }

        http_code=$(curl -sS --max-time 120 -w "%{http_code}" -o "$tmp_response" "$LLM_API_URL" \
            -H "content-type: application/json" \
            -H "x-api-key: $API_KEY" \
            -H "anthropic-version: 2023-06-01" \
            -d "$payload") || { echo -e "${RED}Falha de conexão com a API (anthropic).${NC}" >&2; rm -f "$tmp_response"; return 1; }
    else
        payload=$(jq -n --arg model "$model" --argjson messages "$messages_json" \
            --argjson temp "$temp" --argjson mt "$mt" \
            '{model:$model, messages:$messages, temperature:$temp, max_tokens:$mt}' 2>/dev/null) \
            || { echo -e "${RED}Falha ao montar payload.${NC}" >&2; rm -f "$tmp_response"; return 1; }

        if [ "${LLM_AUTH_TYPE:-bearer}" = "none" ]; then
            http_code=$(curl -sS --max-time 120 -w "%{http_code}" -o "$tmp_response" "$LLM_API_URL" \
                -H "content-type: application/json" -d "$payload") \
                || { echo -e "${RED}Falha de conexão com a API.${NC}" >&2; rm -f "$tmp_response"; return 1; }
        elif [ "${LLM_AUTH_TYPE:-bearer}" = "apikey" ]; then
            http_code=$(curl -sS --max-time 120 -w "%{http_code}" -o "$tmp_response" "$LLM_API_URL" \
                -H "content-type: application/json" -H "api-key: $API_KEY" -d "$payload") \
                || { echo -e "${RED}Falha de conexão com a API.${NC}" >&2; rm -f "$tmp_response"; return 1; }
        else
            http_code=$(curl -sS --max-time 120 -w "%{http_code}" -o "$tmp_response" "$LLM_API_URL" \
                -H "content-type: application/json" -H "Authorization: Bearer $API_KEY" -d "$payload") \
                || { echo -e "${RED}Falha de conexão com a API.${NC}" >&2; rm -f "$tmp_response"; return 1; }
        fi
    fi

    response=$(cat "$tmp_response")

    if [[ "$http_code" =~ ^[0-9]+$ ]] && [ "$http_code" -ge 400 ]; then
        echo -e "${RED}HTTP $http_code da API${NC}" >&2
        echo -e "${RED}Resposta: $(echo "$response" | head -c 600)${NC}" >&2
        rm -f "$tmp_response"
        return 1
    fi

    if [ "$LLM_COMPAT" = "anthropic" ]; then
        content=$(echo "$response" | jq -r 'if .content then (if (.content|type)=="array" then .content[0].text else .content end) else .error.message // empty end' 2>/dev/null)
    else
        content=$(echo "$response" | jq -r '.choices[0].message.content // empty' 2>/dev/null)
        [ -z "$content" ] && content=$(echo "$response" | jq -r '.error.message // empty' 2>/dev/null)
    fi

    if [ -z "$content" ]; then
        echo -e "${RED}Resposta vazia da API.${NC}" >&2
        echo -e "${RED}Resposta bruta: $(echo "$response" | head -c 600)${NC}" >&2
        rm -f "$tmp_response"
        return 1
    fi

    rm -f "$tmp_response"
    printf '%s' "$content"
}

# Convenience wrapper: call_llm PROMPT [MODEL] [MAX_TOKENS] [SYSTEM]
call_llm() {
    local prompt="$1"
    local model="${2:-$LLM_MODEL}"
    local mt="${3:-$LLM_MAX_TOKENS}"
    local sys="${4:-You are a helpful assistant.}"
    local messages
    messages=$(build_messages "$sys" "$prompt") || return 1
    llm_request "$model" "$LLM_TEMPERATURE" "$mt" "$messages"
}

# ===========================
# Git commit
# ===========================
git_commit() {
    local message="$1"
    git add -A
    git commit -m "$message"
    echo -e "${GREEN}Alterações commitadas:${NC}"
    echo -e "${MAGENTA}$message${NC}"
    log_history "COMMIT: $message"
}

copy_clipboard() {
    local text="$1"
    if command -v xclip &>/dev/null; then
        echo "$text" | xclip -selection clipboard && info "Copiado para o clipboard (xclip)."
    elif command -v pbcopy &>/dev/null; then
        echo "$text" | pbcopy && info "Copiado para o clipboard (pbcopy)."
    elif command -v wl-copy &>/dev/null; then
        echo "$text" | wl-copy && info "Copiado para o clipboard (wl-copy)."
    else
        warn "Nenhum clipboard disponível (xclip/pbcopy/wl-copy)."
    fi
}

# ===========================
# Commands: commit / report
# ===========================
generate_commit_message() {
    local changes="$1" custom_note="${2:-}"
    if [ -z "$changes" ] || [[ "$changes" =~ ^[[:space:]]*$ ]]; then
        echo -e "${YELLOW}Sem alterações para commitar.${NC}"
        return 0
    fi

    local prompt
    prompt=$(jq -n --arg c "$changes" --arg n "$custom_note" '
        "Analyze the following changes and generate a commit message.\n\nCHANGES:\n" + $c +
        (if $n == "" then "" else "\n\nUSER NOTE: " + $n end)
    ')

    echo -e "${CYAN}Gerando mensagem de commit (${LLM_TYPE}/${LLM_MODEL})...${NC}" >&2
    local response messages
    messages=$(jq -n --arg s "$SYS_COMMIT" --argjson u "$prompt" '[{role:"system",content:$s},{role:"user",content:$u}]')
    response=$(llm_request "$LLM_MODEL" "$LLM_TEMPERATURE" "$LLM_MAX_TOKENS" "$messages") || return 1

    response=$(echo "$response" | sed -e 's/^```.*$//' -e '/^```$/d' | sed -e '1{/^$/d}' -e '${/^$/d}')
    echo -e "${BLUE}Mensagem sugerida:${NC}"
    echo -e "${MAGENTA}$response${NC}"
    echo ""

    if [ "$AUTO_COMMIT" = "true" ]; then
        git_commit "$response"
    else
        read -rp "Commitar com essa mensagem? (y/n) [y]: " confirm
        if [[ "$confirm" != "n" && "$confirm" != "N" ]]; then
            git_commit "$response"
        else
            info "Commit ignorado."
        fi
    fi
}

generate_report() {
    local changes="$1" custom_note="${2:-}"
    if [ -z "$changes" ] || [[ "$changes" =~ ^[[:space:]]*$ ]]; then
        echo -e "${YELLOW}Sem alterações para gerar relatório.${NC}"
        return 0
    fi
    local today; today=$(date '+%d/%m/%Y')

    local prompt
    prompt=$(jq -n --arg c "$changes" --arg n "$custom_note" --arg d "$today" '
        "Based on the code changes below, generate a professional daily report.\n\nCHANGES:\n" + $c +
        (if $n == "" then "" else "\n\nADDITIONAL NOTE: " + $n end) + "\n\nToday: " + $d
    ')

    echo -e "${CYAN}Gerando relatório diário (${LLM_TYPE}/${LLM_MODEL})...${NC}" >&2
    local response messages
    messages=$(jq -n --arg s "$SYS_REPORT" --argjson u "$prompt" '[{role:"system",content:$s},{role:"user",content:$u}]')
    response=$(llm_request "$LLM_MODEL" "$LLM_TEMPERATURE" "$LLM_MAX_TOKENS" "$messages") || return 1

    echo ""
    echo -e "${BLUE}═══════════════════════════════════════════════════${NC}"
    echo -e "${GREEN}$response${NC}"
    echo -e "${BLUE}═══════════════════════════════════════════════════${NC}"
    echo ""

    if command -v xclip &>/dev/null || command -v pbcopy &>/dev/null || command -v wl-copy &>/dev/null; then
        read -rp "Copiar para o clipboard? (y/n) [y]: " cc
        if [[ "$cc" != "n" && "$cc" != "N" ]]; then copy_clipboard "$response"; fi
    fi

    read -rp "Salvar em arquivo? (y/n) [n]: " sf
    if [[ "$sf" == "y" || "$sf" == "Y" ]]; then
        local report_file="daily-report-${today//\//_}.md"
        echo "$response" > "$report_file"
        info "Relatório salvo em $report_file"
        log_history "REPORT: $report_file"
    fi
}

# ===========================
# Commands: gen-pr / review / explain / changelog
# ===========================
git_ref_exists() {
    git rev-parse --verify --quiet "$1^{commit}" >/dev/null 2>&1
}

# Resolve a PR base branch/ref. Falls back to main/master/remote branches,
# then HEAD~1, and finally to the empty tree for a single-commit repository.
resolve_pr_base() {
    local requested="${1:-}" candidate current="" empty_tree=""
    current=$(git branch --show-current 2>/dev/null || true)

    if [ -n "$requested" ]; then
        if git_ref_exists "$requested"; then
            echo "$requested"
            return 0
        fi
        warn "Base '$requested' não encontrada; procurando uma base padrão..." >&2
    fi

    for candidate in "${BRANCH:-}" main master origin/main origin/master; do
        [ -n "$candidate" ] || continue
        [ "$candidate" = "$current" ] && continue
        if git_ref_exists "$candidate"; then
            echo "$candidate"
            return 0
        fi
    done

    if git_ref_exists HEAD; then
        if git_ref_exists "HEAD~1"; then
            echo "HEAD~1"
            return 0
        fi
        empty_tree=$(git hash-object -t tree /dev/null 2>/dev/null || true)
        if [ -n "$empty_tree" ]; then
            echo "$empty_tree"
            return 0
        fi
    fi

    return 1
}

cmd_gen_pr() {
    load_project
    local base="" base_label="" empty_tree=""
    base=$(resolve_pr_base "${1:-}") || {
        warn "Não foi possível determinar a base do PR."
        return 0
    }

    empty_tree=$(git hash-object -t tree /dev/null 2>/dev/null || true)
    base_label="$base"
    [ "$base" = "$empty_tree" ] && base_label="raiz do repositório"

    local diff="" logmm=""
    if [ "$base" = "$empty_tree" ]; then
        diff=$(git diff "$empty_tree" HEAD 2>/dev/null | head -c 14000 || true)
        logmm=$(git log HEAD --pretty=format:"- %s (%h)" 2>/dev/null || true)
    else
        diff=$(git diff "$base"...HEAD 2>/dev/null | head -c 14000 || true)
        logmm=$(git log "$base"..HEAD --pretty=format:"- %s (%h)" 2>/dev/null || true)
    fi

    if [ -z "$diff$logmm" ]; then
        warn "Nenhuma diferença em relação a '$base_label'."
        return 0
    fi

    local prompt
    prompt=$(jq -n --arg b "$base_label" --arg d "$diff" --arg l "$logmm" --arg n "${2:-}" '
        "Generate a Pull Request description. Base branch: " + $b + "\n\nCOMMITS:\n" + $l +
        "\n\nDIFF:\n" + $d + (if $n == "" then "" else "\n\nNOTE: " + $n end)
    ')

    echo -e "${CYAN}Gerando descrição de PR (${LLM_TYPE}/${LLM_MODEL})...${NC}" >&2
    local response messages
    messages=$(jq -n --arg s "$SYS_PR" --argjson u "$prompt" '[{role:"system",content:$s},{role:"user",content:$u}]')
    response=$(llm_request "$LLM_MODEL" "$LLM_TEMPERATURE" 1100 "$messages") || return 1

    echo ""
    echo -e "${GREEN}$response${NC}"
    echo ""

    read -rp "Copiar para o clipboard? (y/n) [n]: " cc
    if [[ "$cc" == "y" || "$cc" == "Y" ]]; then copy_clipboard "$response"; fi

    read -rp "Salvar em PR.md? (y/n) [n]: " sf
    if [[ "$sf" == "y" || "$sf" == "Y" ]]; then
        echo "$response" > PR.md
        info "Salvo em PR.md"
        log_history "PR: $base_label"
    fi
}

cmd_review() {
    load_project
    local changes
    changes=$(see_alt) || return 1
    if [ -z "$changes" ]; then
        warn "Sem alterações para revisar."
        return 0
    fi
    local prompt
    prompt=$(jq -n --arg c "$changes" --arg n "${1:-}" '
        "Review the following changes:\n\n" + $c + (if $n == "" then "" else "\n\nCONTEXT: " + $n end)
    ')
    local model="${LLM_FAST_MODEL:-$LLM_MODEL}"
    echo -e "${CYAN}Revisando alterações (${LLM_TYPE}/${model})...${NC}" >&2
    local response messages
    messages=$(jq -n --arg s "$SYS_REVIEW" --argjson u "$prompt" '[{role:"system",content:$s},{role:"user",content:$u}]')
    response=$(llm_request "$model" 0.3 900 "$messages") || return 1
    echo ""
    echo -e "${BLUE}═══════ Code Review ═══════${NC}"
    echo -e "${GREEN}$response${NC}"
    echo -e "${BLUE}═══════════════════════════${NC}"
    log_history "REVIEW"
}

cmd_explain() {
    local ref="${1:-HEAD}"
    git rev-parse --verify "$ref" &>/dev/null || die "Ref inválido: $ref"
    local info_text diff
    info_text=$(git show -s --format="Commit: %H%nAuthor: %an <%ae>%nDate: %ad%nSubject: %s%n%nBody:%n%b" "$ref")
    diff=$(git show "$ref" --format="" 2>/dev/null | head -c 12000)

    local prompt
    prompt=$(jq -n --arg i "$info_text" --arg d "$diff" --arg n "${2:-}" '
        "Explain this commit.\n\nMETADATA:\n" + $i + "\n\nDIFF:\n" + $d + (if $n == "" then "" else "\n\nCONTEXT: " + $n end)
    ')
    echo -e "${CYAN}Explicando commit (${LLM_TYPE}/${LLM_MODEL})...${NC}" >&2
    local response messages
    messages=$(jq -n --arg s "$SYS_EXPLAIN" --argjson u "$prompt" '[{role:"system",content:$s},{role:"user",content:$u}]')
    response=$(llm_request "$LLM_MODEL" "$LLM_TEMPERATURE" 800 "$messages") || return 1
    echo ""
    echo -e "${GREEN}$response${NC}"
    log_history "EXPLAIN: $ref"
}

cmd_changelog() {
    local from="${1:-}" to="${2:-HEAD}"
    if [ -z "$from" ]; then
        from=$(git describe --tags --abbrev=0 2>/dev/null || true)
    fi
    if [ -z "$from" ]; then
        from=$(git rev-list --max-parents=0 HEAD 2>/dev/null | head -n 1 || true)
    fi

    git_ref_exists "$from" || die "Ref inválido: ${from:-<vazio>}"
    git_ref_exists "$to" || die "Ref inválido: $to"

    local from_commit="" to_commit=""
    from_commit=$(git rev-parse "$from^{commit}" 2>/dev/null || true)
    to_commit=$(git rev-parse "$to^{commit}" 2>/dev/null || true)
    if [ -n "$from_commit" ] && [ "$from_commit" = "$to_commit" ]; then
        warn "Nenhum commit entre $from e $to."
        return 0
    fi

    local commits=""
    if git rev-parse --verify --quiet "$from^" >/dev/null 2>&1; then
        commits=$(git log "$from".."$to" --pretty=format:'%s' 2>/dev/null || true)
    else
        # Commit raiz: não há "$from^", então inclui o próprio commit.
        commits=$(git log "$to" --pretty=format:'%s' 2>/dev/null || true)
    fi
    if [ -z "$commits" ]; then
        warn "Nenhum commit entre $from e $to."
        return 0
    fi
    local prompt
    prompt=$(jq -n --arg c "$commits" --arg f "$from" --arg t "$to" '
        "Generate a Markdown CHANGELOG for commits from " + $f + " to " + $t + ".\n\nCOMMITS:\n" + $c
    ')
    echo -e "${CYAN}Gerando changelog (${LLM_TYPE}/${LLM_MODEL})...${NC}" >&2
    local response messages
    messages=$(jq -n --arg s "$SYS_CHANGELOG" --argjson u "$prompt" '[{role:"system",content:$s},{role:"user",content:$u}]')
    response=$(llm_request "$LLM_MODEL" "$LLM_TEMPERATURE" 1200 "$messages") || return 1
    echo ""
    echo -e "${GREEN}$response${NC}"
    echo ""
    read -rp "Salvar em CHANGELOG.md? (y/n) [n]: " sf
    if [[ "$sf" == "y" || "$sf" == "Y" ]]; then
        { echo "# Changelog"; echo ""; echo "$response"; } > CHANGELOG.md
        info "Salvo em CHANGELOG.md"
        log_history "CHANGELOG: $from..$to"
    fi
}

# ===========================
# Commands: ask / chat
# ===========================
run_commands() {
    local cmds="$1"
    echo -e "${YELLOW}Comandos detectados:${NC}"
    echo "$cmds" | sed 's/^/  $ /'
    local run
    if [ "$AUTO_RUN" = true ]; then
        run="y"
    else
        read -rp "$(echo -e "${CYAN}Executar agora? (y/n) [n]: ${NC}")" run
    fi
    if [[ "$run" == "y" || "$run" == "Y" ]]; then
        echo -e "${BLUE}── executando ──${NC}"
        bash -c "$cmds" || warn "Alguns comandos retornaram erro."
        echo -e "${GREEN}── fim ──${NC}"
    else
        info "Comandos não executados (copie e rode manualmente se quiser)."
    fi
}

# Small offline knowledge base for very common Git questions.
# Returning a match here avoids an LLM call entirely (zero tokens).
local_ask_answer() {
    local raw="$1"
    local q
    q=$(printf '%s' "$raw" | tr '[:upper:]' '[:lower:]')
    q=${q//á/a}; q=${q//à/a}; q=${q//â/a}; q=${q//ã/a}
    q=${q//é/e}; q=${q//ê/e}; q=${q//í/i}
    q=${q//ó/o}; q=${q//ô/o}; q=${q//õ/o}; q=${q//ú/u}; q=${q//ç/c}

    local lang="en"
    if [[ "$q" == *"como"* || "$q" == *"ultimo"* || "$q" == *"desfazer"* || "$q" == *"alterac"* || "$q" == *"mudanc"* || "$q" == *"historico"* || "$q" == *"nao"* ]]; then
        lang="pt"
    fi

    # Undo/reset the last commit(s)
    if [[ ( "$q" == *"reset"* || "$q" == *"desfazer"* || "$q" == *"undo"* ) && ( "$q" == *"commit"* || "$q" == *"ultimo"* ) ]]; then
        local n=1 flag="--soft" quant_pt="o último commit" quant_en="the last commit"
        if [[ "$q" =~ ([0-9]+)[[:space:]]+commits? ]]; then
            n="${BASH_REMATCH[1]}"
        elif [[ "$q" == *"dois commit"* || "$q" == *"2 commit"* ]]; then
            n=2
        elif [[ "$q" == *"tres commit"* || "$q" == *"3 commit"* ]]; then
            n=3
        fi
        if [[ "$q" == *"hard"* || "$q" == *"descart"* || "$q" == *"discard"* || "$q" == *"perder"* || "$q" == *"lose"* || "$q" == *"apagar as mudancas"* || "$q" == *"apagar mudancas"* ]]; then
            flag="--hard"
        fi
        if [ "$n" != "1" ]; then
            quant_pt="os últimos $n commits"
            quant_en="the last $n commits"
        fi

        if [ "$lang" = "pt" ]; then
            if [ "$flag" = "--hard" ]; then
                printf 'Para desfazer %s descartando as alterações:\n\n```bash\ngit reset --hard HEAD~%s\ngit status\n```\n\nCuidado: isso é irreversível.\n' "$quant_pt" "$n"
            else
                printf 'Para desfazer %s mantendo as alterações (staged):\n\n```bash\ngit reset --soft HEAD~%s\ngit status\n```\n\nSe quiser descartar as alterações junto, use `git reset --hard HEAD~%s` — irreversível.\n' "$quant_pt" "$n" "$n"
            fi
        else
            if [ "$flag" = "--hard" ]; then
                printf 'To undo %s and discard its changes:\n\n```bash\ngit reset --hard HEAD~%s\ngit status\n```\n\nCareful: this is irreversible.\n' "$quant_en" "$n"
            else
                printf 'To undo %s while keeping the changes staged:\n\n```bash\ngit reset --soft HEAD~%s\ngit status\n```\n\nTo discard the changes too, use `git reset --hard HEAD~%s` — irreversible.\n' "$quant_en" "$n" "$n"
            fi
        fi
        return 0
    fi

    # View commit history
    if [[ "$q" == *"git log"* || ( "$q" == *"historico"* && ( "$q" == *"ver"* || "$q" == *"mostrar"* || "$q" == *"commit"* ) ) || ( "$q" == *"history"* && "$q" == *"commit"* ) ]]; then
        if [ "$lang" = "pt" ]; then
            printf '%s\n' 'Para ver o histórico de commits:' '' '```bash' 'git log --oneline -10' '```'
        else
            printf '%s\n' 'To view the commit history:' '' '```bash' 'git log --oneline -10' '```'
        fi
        return 0
    fi

    # Discard uncommitted changes
    if [[ ( "$q" == *"descart"* || "$q" == *"discard"* || "$q" == *"restore"* ) && ( "$q" == *"alterac"* || "$q" == *"mudanc"* || "$q" == *"changes"* ) && "$q" != *"ultimo commit"* && "$q" != *"last commit"* ]]; then
        if [ "$lang" = "pt" ]; then
            printf '%s\n' 'Para descartar as alterações não commitadas:' '' '```bash' 'git status' 'git restore .' '```' '' 'Cuidado: isso descarta as alterações locais.'
        else
            printf '%s\n' 'To discard uncommitted changes:' '' '```bash' 'git status' 'git restore .' '```' '' 'Careful: this discards local changes.'
        fi
        return 0
    fi

    return 1
}

cmd_ask() {
    # Aceita -y/--yes também depois do comando: git-ai-assist ask -y "..."
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -y|--yes) AUTO_RUN=true; shift ;;
            --) shift; break ;;
            *) break ;;
        esac
    done

    local question="${*:-}"
    [ -z "$question" ] && die "Informe a pergunta: git-ai-assist ask \"como resetar o último commit\""
    local model="${LLM_FAST_MODEL:-$LLM_MODEL}"
    local content=""

    # Common questions are answered locally/offline, with no token usage.
    if content=$(local_ask_answer "$question"); then
        echo -e "${CYAN}Resposta local (sem IA, zero tokens)...${NC}" >&2
    else
        local messages
        messages=$(build_messages "$SYS_ASK" "$question") || return 1

        echo -e "${CYAN}Gita pensando (${LLM_TYPE}/${model})...${NC}" >&2
        content=$(llm_request "$model" 0.3 600 "$messages") || return 1
    fi

    echo ""
    echo -e "${GREEN}$content${NC}"
    echo ""

    local cmds
    cmds=$(echo "$content" | extract_code)
    if [ -n "$cmds" ]; then
        run_commands "$cmds"
    fi
    log_history "ASK: ${question:0:60}"
}

cmd_chat() {
    local model="${LLM_FAST_MODEL:-$LLM_MODEL}"
    local histfile="" trimmed="" history_json="" user_json="" messages="" content="" line=""
    histfile=$(mktemp 2>/dev/null || true)
    [ -n "$histfile" ] || { warn "Falha ao criar arquivo temporário do chat."; return 1; }

    echo -e "${BOLD}Gita chat${NC} — digite ${CYAN}exit${NC} ou Ctrl-D para sair."
    while true; do
        read -rp "$(echo -e "${CYAN}você> ${NC}")" line || break
        [ -z "$line" ] && continue
        case "$line" in
            exit|quit|q|:q) break ;;
        esac

        history_json=$(jq -s '.' "$histfile" 2>/dev/null || echo '[]')
        user_json=$(jq -n --arg u "$line" '[{role:"user",content:$u}]')
        messages=$(jq -n \
            --argjson sys "[{\"role\":\"system\",\"content\":$(jq -n --arg s "$SYS_CHAT" '$s' | jq -c .)}]" \
            --argjson hist "$history_json" \
            --argjson usr "$user_json" \
            '$sys + $hist + $usr') || { warn "Falha ao montar mensagem."; continue; }

        echo -e "${CYAN}Gita> ${NC}" >&2
        content=$(llm_request "$model" 0.5 800 "$messages") || { warn "Erro na resposta."; continue; }
        echo -e "${GREEN}$content${NC}"
        echo ""

        echo "$line" | jq -R '{role:"user",content:.}' >> "$histfile"
        echo "$content" | jq -R '{role:"assistant",content:.}' >> "$histfile"
        # keep last 24 messages
        trimmed=$(jq -s '.[-24:]' "$histfile")
        echo "$trimmed" | jq -c '.[]' > "${histfile}.tmp" && mv "${histfile}.tmp" "$histfile"
    done
    rm -f "$histfile" "${histfile}.tmp"
    info "Chat encerrado."
}

# ===========================
# Commands: providers / doctor
# ===========================
cmd_providers() {
    echo -e "${BOLD}Provedores suportados${NC}"
    echo ""
    printf "  %-12s %-10s %s\n" "PROVIDER" "AUTH" "MODELO PADRÃO"
    echo "  -----------------------------------------"
    for p in "${PROVIDERS[@]}"; do
        local url model auth compat
        IFS='|' read -r url model auth compat <<< "$(provider_defaults "$p")"
        printf "  %-12s %-10s %s\n" "$p" "$auth" "$model"
    done
    echo ""
    echo -e "Use ${CYAN}git-ai-assist config${NC} para escolher e configurar."
}

cmd_doctor() {
    echo -e "${BOLD}Git AI Assist — Diagnóstico${NC}"
    echo ""
    local ok_all=true

    for d in git curl jq; do
        if command -v "$d" &>/dev/null; then info "$d instalado"; else warn "$d AUSENTE"; ok_all=false; fi
    done

    check_git_repository 2>/dev/null && info "Repositório git ok" || warn "Não é repositório git"

    if [ -f "$CONFIG_FILE" ]; then info "Config encontrado: $CONFIG_FILE"; else warn "Sem config global"; ok_all=false; fi

    echo ""
    echo -e "${BOLD}Provedor:${NC} ${LLM_TYPE:-?} | ${LLM_COMPAT:-openai} | auth=${LLM_AUTH_TYPE:-bearer}"
    echo -e "${BOLD}Modelo:${NC}   ${LLM_MODEL:-?}"
    [ -n "${LLM_FAST_MODEL:-}" ] && echo -e "${BOLD}Fast:${NC}     ${LLM_FAST_MODEL}"

    echo ""
    step "Testando conectividade com a API..."
    local start end elapsed model
    model="${LLM_FAST_MODEL:-$LLM_MODEL}"
    start=$(date +%s%3N)
    local test_out
    test_out=$(call_llm "Responda com a única palavra: pong" "$model" 16 "You are a test. Reply with exactly one word.") && {
        end=$(date +%s%3N)
        elapsed=$((end - start))
        ok "API respondeu em ${elapsed}ms: \"$test_out\""
    } || {
        warn "Falha ao conectar na API (verifique chave, modelo e URL)."
        ok_all=false
    }

    echo ""
    if [ "$ok_all" = true ]; then
        success "Tudo ok! 🎉"
    else
        warn "Há itens para revisar acima."
    fi
}

success() {
    echo -e "\n${GREEN}═══════════════════════════════════════${NC}"
    echo -e "${GREEN}  $1${NC}"
    echo -e "${GREEN}═══════════════════════════════════════${NC}\n"
}

# ===========================
# Help
# ===========================
show_help() {
    cat <<EOF
${BOLD}Git AI Assist${NC} v$VERSION — assistente Git com IA

${BOLD}Uso:${NC} git-ai-assist <comando> [args] [opções]

${BOLD}Comandos:${NC}
  init                 Inicializa o projeto atual
  config               Reconfigura provedor (ou: config show | config set CHAVE=VALOR)
  providers            Lista provedores suportados
  doctor               Diagnóstico de dependências, provedor e conectividade

  gen-commit [nota]   Gera mensagem de commit semântica (alias: commit)
  gen-report [nota]   Gera relatório diário (PT-BR)
  gen-pr [base] [nota] Gera descrição de Pull Request (alias: pr)
  review [nota]       Revisão de código das alterações
  explain [ref] [nota] Explica um commit em linguagem simples
  changelog [de] [ate] Gera CHANGELOG em Markdown

  ask "<pergunta>"    Pergunta ao assistente (resposta curta + executa com permissão)
  chat                Modo conversa interativo
  see-alt             Mostra alterações/diffs (alias: changes)
  history             Histórico de comandos

${BOLD}Opções globais:${NC}
  -y, --yes           Em 'ask', executa os comandos sem perguntar
  --model MODELO      Sobrescreve o modelo nesta chamada
  -h, --help          Esta ajuda
  -v, --version       Versão

${BOLD}Provedores:${NC} Groq, OpenAI, xAI Grok, DeepSeek, OpenRouter, Ollama, Anthropic, custom
${BOLD}Instalação:${NC} curl -fsSL https://raw.githubusercontent.com/leandroleonard/git-ai-assist/v2.0.1/install.sh | bash
EOF
}

# ===========================
# Main
# ===========================
main() {
    local AUTO_RUN=false MODEL_OVERRIDE=""

    while [[ $# -gt 0 ]]; do
        case "$1" in
            -y|--yes) AUTO_RUN=true; shift ;;
            --model)
                [ $# -ge 2 ] || die "Opção --model precisa de um valor."
                MODEL_OVERRIDE="$2"; shift 2 ;;
            --model=*) MODEL_OVERRIDE="${1#*=}"; shift ;;
            -h|--help) show_help; exit 0 ;;
            -v|--version) echo "$VERSION"; exit 0 ;;
            --) shift; break ;;
            -*) die "Opção desconhecida: $1 (use --help)" ;;
            *) break ;;
        esac
    done

    for d in jq curl git; do
        command -v "$d" &>/dev/null || die "$d não está instalado."
    done

    [ $# -eq 0 ] && { show_help; exit 0; }

    local cmd="$1"; shift

    # Commands handled before the normal provider-configuration requirement.
    case "$cmd" in
        providers) cmd_providers; exit 0 ;;
        config)
            case "${1:-}" in
                show)
                    setup_config true
                    cmd_config_show
                    exit 0 ;;
                set)
                    shift
                    setup_config true
                    cmd_config_set "$@"
                    exit 0 ;;
                *)
                    setup_config_interactive
                    info "Configuração atualizada."
                    exit 0 ;;
            esac ;;
        doctor)
            setup_config true
            cmd_doctor
            exit 0 ;;
        init)
            setup_config true
            log_history "init"
            setup_project
            exit 0 ;;
        history)
            if [ -f "$HISTORY_FILE" ]; then cat "$HISTORY_FILE"; else info "Sem histórico."; fi
            exit 0 ;;
        see-alt|changes)
            check_git_repository
            see_alt
            exit 0 ;;
    esac

    setup_config

    case "$cmd" in
        gen-commit|commit)
            check_git_repository; load_project
            local changes; changes=$(see_alt) || exit 1
            generate_commit_message "$changes" "${1:-}" ;;
        gen-report|report)
            check_git_repository; load_project
            local changes; changes=$(see_alt) || exit 1
            generate_report "$changes" "${1:-}" ;;
        gen-pr|pr)
            check_git_repository; cmd_gen_pr "${1:-}" "${2:-}" ;;
        review)
            check_git_repository; cmd_review "${1:-}" ;;
        explain)
            check_git_repository; cmd_explain "${1:-HEAD}" "${2:-}" ;;
        changelog)
            check_git_repository; cmd_changelog "${1:-}" "${2:-}" ;;
        ask)
            check_git_repository; cmd_ask "${@:-}" ;;
        chat)
            check_git_repository; cmd_chat ;;
        *)
            die "Comando '$cmd' não encontrado. Use --help." ;;
    esac
}

main "$@"
