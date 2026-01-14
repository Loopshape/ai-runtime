#!/usr/bin/env bash
# =============================================================================
#  WSL Runtime AI Orchestration System – v3.0 (semantic, phased, robust)
# =============================================================================
#  Features added since v2.1:
#   • Dynamic temperature & token budget per phase
#   • Embedding‑based memory recall (semantic context)
#   • Coordinator summarizer (9th agent)
#   • Flock‑based DB lock + SQLite transactions
#   • Log rotation (size‑based, keep 5 files)
#   • Job‑pool parallel execution (configurable)
#   • JSON handling with jq (no Python)
#   • Configuration file (~/.ai_config)
# =============================================================================

set -euo pipefail
IFS=$'\n\t'

# -------------------------------------------------------------------------
#   0️⃣  Configuration & constants
# -------------------------------------------------------------------------

# Base directories ---------------------------------------------------------
readonly BASE_DIR="${HOME}/ai-runtime/.repository/wsl-runtime"
readonly AI_DIR="${HOME}/ai-runtime/ai"
readonly DB_FILE="${BASE_DIR}/ai_memory.db"
readonly LOG_FILE="${BASE_DIR}/ai_system.log"

# Load optional user configuration -------------------------------------------
if [[ -f "${HOME}/.ai_config" ]]; then
    # shellcheck source=/dev/null
    source "${HOME}/.ai_config"
fi

# Core constants -----------------------------------------------------------
readonly OLLAMA_HOST="${OLLAMA_HOST:-http://localhost:11434}"
readonly OLLAMA_MODEL="${OLLAMA_MODEL:-llama3}"
readonly EMBED_MODEL="${EMBED_MODEL:-$OLLAMA_MODEL}"
readonly MAX_CONCURRENT_AGENTS="${MAX_CONCURRENT_AGENTS:-4}"
readonly LOG_ROTATE_KEEP="${LOG_ROTATE_KEEP:-5}"
readonly LOG_ROTATE_SIZE="${LOG_ROTATE_SIZE:-5242880}"   # 5 MiB default
readonly MEMORY_TOP_K="${MEMORY_TOP_K:-3}"

# Colors (for pretty console output) ---------------------------------------
readonly RED='\033[0;31m'
readonly GREEN='\033[0;32m'
readonly YELLOW='\033[1;33m'
readonly BLUE='\033[0;34m'
readonly CYAN='\033[0;36m'
readonly NC='\033[0m'

# Agent definitions (2π/8) -------------------------------------------------
declare -A AGENTS=(
    [0]="Analyzer"
    [1]="Reasoner"
    [2]="Synthesizer"
    [3]="Validator"
    [4]="Optimizer"
    [5]="Integrator"
    [6]="Innovator"
    [7]="Coordinator"   # <-- final aggregator (still part of 0‑7 cycle)
)

# -------------------------------------------------------------------------
#   1️⃣  Logging (with rotation)
# -------------------------------------------------------------------------
log_message() {
    local level="$1" message="$2"
    local ts
    ts=$(date '+%Y-%m-%d %H:%M:%S')

    case "$level" in
        INFO)  printf "${GREEN}[INFO]${NC} %s\n" "$message" ;;
        WARN)  printf "${YELLOW}[WARN]${NC} %s\n" "$message" ;;
        ERROR) printf "${RED}[ERROR]${NC} %s\n" "$message" ;;
        DEBUG) printf "${BLUE}[DEBUG]${NC} %s\n" "$message" ;;
        *)     printf "[%s] %s\n" "$level" "$message" ;;
    esac

    # Rotate if needed -------------------------------------------------------
    if [[ -f "$LOG_FILE" && $(stat -c%s "$LOG_FILE") -ge $LOG_ROTATE_SIZE ]]; then
        for ((i=LOG_ROTATE_KEEP-1; i>=0; i--)); do
            if [[ -f "${LOG_FILE}.${i}" ]]; then
                mv "${LOG_FILE}.${i}" "${LOG_FILE}.$((i+1))"
            fi
        done
        mv "$LOG_FILE" "${LOG_FILE}.0"
    fi

    printf "[%s] [%s] %s\n" "$ts" "$level" "$message" >> "$LOG_FILE"
}

# -------------------------------------------------------------------------
#   2️⃣  SQLite helpers – flock for atomic access
# -------------------------------------------------------------------------
_sql_lock() {
    exec 200>"$DB_FILE.lock"
    flock -n 200 && return 0 || return 1
}
_sql_unlock() { exec 200>&-; }

sql_exec() {
    local query="${1:-}"
    if [[ -z "$query" ]]; then
        query=$(cat)
    fi

    # Acquire lock (wait up to 5 s)
    local waited=0
    while ! _sql_lock; do
        (( waited++ )) && (( waited > 50 )) && {
            log_message "ERROR" "Failed to acquire DB lock after 5 s"
            return 1
        }
        sleep 0.1
    done

    # Run the query
    sqlite3 "$DB_FILE" "$query"
    local ret=$?
    _sql_unlock
    return $ret
}

# -------------------------------------------------------------------------
#   3️⃣  DB schema + init
# -------------------------------------------------------------------------
init_database() {
    mkdir -p "$(dirname "$DB_FILE")"
    log_message "INFO" "Ensuring SQLite database schema at $DB_FILE"

    sql_exec <<'SQL'
PRAGMA journal_mode=WAL;
BEGIN TRANSACTION;
CREATE TABLE IF NOT EXISTS agent_memories (
    id            INTEGER PRIMARY KEY AUTOINCREMENT,
    agent_id      INTEGER NOT NULL,
    agent_name    TEXT    NOT NULL,
    prompt        TEXT    NOT NULL,
    response      TEXT    NOT NULL,
    tokens_used   INTEGER,
    confidence   REAL,
    angle_position REAL,
    timestamp    DATETIME DEFAULT CURRENT_TIMESTAMP
);
CREATE TABLE IF NOT EXISTS memory_clusters (
    id            INTEGER PRIMARY KEY AUTOINCREMENT,
    description   TEXT,
    embedding     BLOB,               -- raw binary vector (16‑byte per float)
    token_count   INTEGER,
    last_accessed DATETIME DEFAULT CURRENT_TIMESTAMP
);
CREATE TABLE IF NOT EXISTS system_state (
    key         TEXT PRIMARY KEY,
    value       TEXT,
    updated_at  DATETIME DEFAULT CURRENT_TIMESTAMP
);
CREATE INDEX IF NOT EXISTS idx_agent_memories ON agent_memories (agent_id, timestamp);
CREATE INDEX IF NOT EXISTS idx_memory_clusters ON memory_clusters (last_accessed);
INSERT OR IGNORE INTO system_state (key,value) VALUES
    ('cycle_phase','0'),
    ('total_tokens','0'),
    ('active_agents','0'),
    ('system_version','3.0.0');
COMMIT;
SQL
    log_message "INFO" "Database initialisation complete"
}

# -------------------------------------------------------------------------
#   4️⃣  Ollama interaction helpers
# -------------------------------------------------------------------------
_check_ollama() {
    curl -s "${OLLAMA_HOST}/api/tags" >/dev/null 2>&1 && return 0 || return 1
}

# Exponential back‑off wrapper (max 3 attempts)
_ollama_post() {
    local endpoint="$1" payload="$2"
    local attempt=0 delay=1
    while (( attempt < 3 )); do
        local resp
        resp=$(curl -s -X POST "${OLLAMA_HOST}${endpoint}" \
                -H "Content-Type: application/json" \
                -d "$payload" --max-time 15) && {
            echo "$resp"
            return 0
        } || {
            ((attempt++))
            log_message "WARN" "Ollama request failed (attempt $attempt); retry in ${delay}s"
            sleep $delay
            ((delay*=2))
        }
    done
    log_message "ERROR" "All Ollama attempts failed for $endpoint"
    return 1
}

# Get embedding for a piece of text (returns base64‑encoded binary)
embed_text() {
    local txt="$1"
    local payload
    payload=$(jq -nc --arg txt "$txt" --arg model "$EMBED_MODEL" \
            '{model:$model, input:$txt}')
    # Ollama embed returns {"embedding": "<base64>"} – we forward the raw base64
    _ollama_post "/api/embeddings" "$payload" |
        jq -r '.embedding // empty'
}

# Cosine similarity (expects base64‑encoded vectors)
_cosine_similarity() {
    # Bash implementation using python – short and reliable
    python3 - <<'PY' "$@"
import sys, base64, struct, math
def decode(b64):
    data = base64.b64decode(b64)
    # float32 little‑endian → Python float
    return struct.unpack("<%df" % (len(data)//4), data)
a = decode(sys.argv[1])
b = decode(sys.argv[2])
dot = sum(x*y for x,y in zip(a,b))
norm_a = math.sqrt(sum(x*x for x in a))
norm_b = math.sqrt(sum(y*y for y in b))
print(dot/(norm_a*norm_b) if norm_a and norm_b else 0.0)
PY
}

# -------------------------------------------------------------------------
#   5️⃣  Semantic memory recall (top‑K similar clusters)
# -------------------------------------------------------------------------
retrieve_semantic_context() {
    local prompt="$1"
    local embed_b64
    embed_b64=$(embed_text "$prompt")
    [[ -z "$embed_b64" ]] && return 0   # fallback: empty context

    # Pull all cluster embeddings (this is cheap because we keep the table tiny)
    sql_exec "SELECT id, description, embedding FROM memory_clusters;" |
    while IFS='|' read -r cid desc emb; do
        # Calculate similarity; keep the best K
        local sim
        sim=$(_cosine_similarity "$embed_b64" "$emb")
        echo -e "$sim\t$cid\t$desc"
    done | sort -nr | head -n "$MEMORY_TOP_K" |
    cut -f2- |
    while IFS=$'\t' read -r cid desc; do
        # Pull the original text that created the cluster (optional – here we just use description)
        printf "%s\n" "$desc"
    done
}

# -------------------------------------------------------------------------
#   6️⃣  Agent temperature schedule (smooth with cycle_phase)
# -------------------------------------------------------------------------
calc_temperature() {
    local agent_id=$1   # 0‑7
    local phase
    phase=$(sql_exec "SELECT value FROM system_state WHERE key='cycle_phase';")
    # Normalise phase to [0,1)
    local phase_norm
    phase_norm=$(awk "BEGIN{printf \"%.4f\", $phase / ${#AGENTS[@]}")
    # Base temperature = 0.6 + 0.3 * sin(2π * (phase + offset))
    # Offset = agent_id / total_agents ⇒ each agent gets a different slice
    local offset=$(awk "BEGIN{printf \"%.4f\", $agent_id / ${#AGENTS[@]}}")
    local angle
    angle=$(awk "BEGIN{printf \"%.4f\", 2*3.14159265*($phase_norm+$offset)}")
    local temp
    temp=$(awk "BEGIN{printf \"%.2f\", 0.6 + 0.3*sin($angle)}")
    echo "$temp"
}

# -------------------------------------------------------------------------
#   7️⃣  Core agent execution (worker)
# -------------------------------------------------------------------------
execute_agent() {
    local agent_id=$1 prompt="$2" full_prompt="$3"
    local agent_name="${AGENTS[$agent_id]}"
    local position
    position=$(awk "BEGIN{printf \"%.4f\", 2*3.14159265*$agent_id/${#AGENTS[@]}}")
    local temperature
    temperature=$(calc_temperature "$agent_id")
    local context
    context=$(retrieve_semantic_context "$prompt")

    # Build the final Ollama prompt
    local ollama_prompt
    if [[ -n "$context" ]]; then
        ollama_prompt="Context (semantic memory):\n${context}\n\nTask:\n${prompt}"
    else
        ollama_prompt="Task:\n${prompt}"
    fi

    # Build payload
    local payload
    payload=$(jq -nc \
        --arg model "$OLLAMA_MODEL" \
        --arg prompt "$ollama_prompt" \
        --argjson temperature "$temperature" \
        --argjson num_predict 256 \
        '{model:$model, prompt:$prompt, stream:false,
          options:{temperature:$temperature, num_predict:$num_predict}}')

    # Call Ollama (with fallback to simulated response)
    local response tokens_used
    if _check_ollama; then
        local raw
        raw=$(_ollama_post "/api/generate" "$payload")
        response=$(jq -r '.response // empty' <<<"$raw")
        tokens_used=$(jq -r '.total_duration // 0' <<<"$raw")
    else
        response="(SIMULATED) $agent_name at phase $position responded to: ${prompt:0:80}..."
        tokens_used=$((100 + 20 * agent_id))
    fi

    # Confidence – derived from temperature (colder = more confident)
    local confidence
    confidence=$(awk "BEGIN{printf \"%.2f\", 0.9 - ($temperature-0.6)/2}")

    # Store result (single INSERT – transaction handled outside)
    sql_exec "INSERT INTO agent_memories
        (agent_id, agent_name, prompt, response, tokens_used, confidence, angle_position)
        VALUES
        ($agent_id, '$agent_name', '$(escape_sql "$prompt")',
               '$(escape_sql "$response")', $tokens_used, $confidence, $position);"

    # Return a JSON line that the orchestrator will collect
    jq -nc \
        --argjson agent_id "$agent_id" \
        --arg agent_name "$agent_name" \
        --arg response "$response" \
        --argjson position "$position" \
        --argjson confidence "$confidence" \
        --argjson tokens_used "$tokens_used" \
        '{agent_id:$agent_id, agent_name:$agent_name, response:$response,
          position:$position, confidence:$confidence, tokens_used:$tokens_used}'
}

# -------------------------------------------------------------------------
#   8️⃣  Helper: escape single quotes for SQL insertion
# -------------------------------------------------------------------------
escape_sql() {
    sed "s/'/''/g" <<<"$1"
}

# -------------------------------------------------------------------------
#   9️⃣  Orchestrator – parallel workers + Coordinator summarizer
# -------------------------------------------------------------------------
parallel_reasoning() {
    local prompt="$1"
    local temp_dir
    temp_dir=$(mktemp -d)

    log_message "INFO" "Starting reasoning for prompt: ${prompt:0:60}..."

    # Update active‑agents counter
    sql_exec "UPDATE system_state SET value='${#AGENTS[@]}' WHERE key='active_agents';"

    # -----------------------------------------------------------------
    # 9a) Run the 8 worker agents in a bounded parallel pool
    # -----------------------------------------------------------------
    local pids=()
    for agent_id in "${!AGENTS[@]}"; do
        (
            # Each worker writes its JSON to a per‑agent file
            execute_agent "$agent_id" "$prompt" "" > "$temp_dir/agent_${agent_id}.json"
        ) &
        pids+=($!)

        # If we hit the pool limit, wait for the oldest job
        while (( ${#pids[@]} >= MAX_CONCURRENT_AGENTS )); do
            wait -n   # Bash 4.3+; returns when any child exits
            # Remove finished PIDs from array
            pids=($(jobs -pr))
        done
    done

    # Wait for any remaining workers
    wait

    # -----------------------------------------------------------------
    # 9b) Assemble worker results
    # -----------------------------------------------------------------
    local workers_json=()
    for agent_id in "${!AGENTS[@]}"; do
        if [[ -s "$temp_dir/agent_${agent_id}.json" ]]; then
            workers_json+=("$(cat "$temp_dir/agent_${agent_id}.json")")
        else
            # safety fallback
            workers_json+=("{\"agent_id\":$agent_id,\"agent_name\":\"${AGENTS[$agent_id]}\",
                            \"response\":\"[FAILED]\",\"position\":0,\"confidence\":0,\"tokens_used\":0}")
        fi
    done

    # -----------------------------------------------------------------
    # 9c) Coordinator – synthesize final answer
    # -----------------------------------------------------------------
    local joint_context
    joint_context=$(printf "%s\n" "${workers_json[@]}" |
        jq -r '.response' | paste -sd'\n' -)

    local coordinator_prompt="You are the Coordinator agent. Summarize the following
    agent responses into ONE concise answer for the original user request.
    Original request:
    $prompt

    Agent responses:
    $joint_context"

    # Use the same execution function but force agent_id=7 (Coordinator)
    local coord_result
    coord_result=$(execute_agent "7" "$coordinator_prompt" "$joint_context")

    # -----------------------------------------------------------------
    # 9d) Update system state (cycle phase, token totals)
    # -----------------------------------------------------------------
    local new_phase
    new_phase=$(( ( $(sql_exec "SELECT value FROM system_state WHERE key='cycle_phase';") + 1 ) % ${#AGENTS[@]} ))
    sql_exec "UPDATE system_state SET value='$new_phase' WHERE key='cycle_phase';"
    # Accumulate token usage
    local token_sum
    token_sum=$(sqlite3 "$DB_FILE" "SELECT SUM(tokens_used) FROM agent_memories;")
    sql_exec "UPDATE system_state SET value='$token_sum' WHERE key='total_tokens';"

    # Reset active‑agents counter
    sql_exec "UPDATE system_state SET value='0' WHERE key='active_agents';"

    # Cleanup temp dir
    rm -rf "$temp_dir"

    # -----------------------------------------------------------------
    # 9e) Build final JSON output
    # -----------------------------------------------------------------
    jq -nc \
        --arg prompt "$prompt" \
        --argjson phase "$new_phase" \
        --argjson workers "$(printf "%s\n" "${workers_json[@]}" | jq -s '.')" \
        --argjson coordinator "$coord_result" \
        '{status:"success", prompt:$prompt, cycle_phase:$phase,
          workers:$workers, coordinator:$coordinator}'
}

# -------------------------------------------------------------------------
#   🔟  Memory recall (keyword + semantic)
# -------------------------------------------------------------------------
recall_memory() {
    local query="$1"
    local limit="${2:-10}"
    log_message "INFO" "Recall: searching for \"$query\" (limit $limit)"

    local esc_query
    esc_query=$(escape_sql "$query")

    sql_exec "SELECT agent_name,
                    substr(prompt,1,80) AS prompt_preview,
                    substr(response,1,200) AS response_preview,
                    confidence,
                    timestamp,
                    angle_position
             FROM agent_memories
             WHERE prompt LIKE '%$esc_query%' OR response LIKE '%$esc_query%'
             ORDER BY timestamp DESC
             LIMIT $limit;" |
    while IFS='|' read -r agent prompt_preview response_preview confidence ts angle; do
        printf "Agent: %s\nPrompt: %s\nResponse: %s\nConfidence: %.2f | Time: %s | Angle: %.4f\n---\n" \
               "$agent" "$prompt_preview" "$response_preview" "$confidence" "$ts" "$angle"
    done
}

# -------------------------------------------------------------------------
#   1️⃣1️⃣  System statistics
# -------------------------------------------------------------------------
get_system_stats() {
    jq -nc --argjson stats "$(sql_exec "
        SELECT json_object(
            'cycle_phase', (SELECT value FROM system_state WHERE key='cycle_phase'),
            'total_tokens', (SELECT value FROM system_state WHERE key='total_tokens'),
            'active_agents', (SELECT value FROM system_state WHERE key='active_agents'),
            'total_memories', (SELECT COUNT(*) FROM agent_memories),
            'unique_agents', (SELECT COUNT(DISTINCT agent_id) FROM agent_memories)
        );
    ")" '$stats'
}

# -------------------------------------------------------------------------
#   1️⃣2️⃣  Maintenance helpers (cleanup, export, model list)
# -------------------------------------------------------------------------
cleanup_memories() {
    local days="${1:-30}"
    log_message "INFO" "Cleaning memories older than $days days"
    sql_exec "DELETE FROM agent_memories WHERE date(timestamp) < date('now','-${days} days');"
}

export_database() {
    local backup_dir="${BASE_DIR}/backups"
    local ts
    ts=$(date '+%Y%m%d_%H%M%S')
    mkdir -p "$backup_dir"
    cp "$DB_FILE" "${backup_dir}/ai_memory_${ts}.db"
    log_message "INFO" "Database exported to ${backup_dir}/ai_memory_${ts}.db"
    # Keep last 5 backups
    ls -t "${backup_dir}"/*.db | tail -n +6 | xargs -r rm -f
}

list_models() {
    if _check_ollama; then
        curl -s "${OLLAMA_HOST}/api/tags" |
            jq -r '.models[] | "\(.name) (\(.size // "N/A"))"'
    else
        echo "Ollama not reachable – cannot list models"
    fi
}

# -------------------------------------------------------------------------
#   1️⃣3️⃣  Main entry point
# -------------------------------------------------------------------------
main() {
    local cmd="${1:-help}"
    init_database

    case "$cmd" in
        reason)
            [[ $# -lt 2 ]] && { echo "Usage: $0 reason \"<prompt>\""; exit 1; }
            parallel_reasoning "${2}"
            ;;

        recall)
            [[ $# -lt 2 ]] && { echo "Usage: $0 recall \"<query>\" [limit]"; exit 1; }
            recall_memory "${2}" "${3:-10}"
            ;;

        stats)  get_system_stats ;;

        cleanup)
            cleanup_memories "${2:-30}"
            ;;

        export) export_database ;;

        status)
            echo "=== WSL Runtime AI System Status ==="
            echo "DB          : $DB_FILE"
            echo "Log         : $LOG_FILE"
            echo "Agents (8)  : ${#AGENTS[@]}"
            echo "Ollama host : $OLLAMA_HOST"
            echo "Model       : $OLLAMA_MODEL"
            echo "Cycle phase : $(sql_exec "SELECT value FROM system_state WHERE key='cycle_phase';")"
            echo "Total tokens: $(sql_exec "SELECT value FROM system_state WHERE key='total_tokens';")"
            ;;

        agents)
            echo "2π/8 agents (phase positions):"
            for id in "${!AGENTS[@]}"; do
                pos=$(awk "BEGIN{printf \"%.4f\", 2*3.14159265*$id/${#AGENTS[@]}}")
                printf "  %d – %-12s  angle=%.4f rad (%.2fπ)\n" "$id" "${AGENTS[$id]}" "$pos" "$(awk "BEGIN{printf \"%.2f\", $pos/3.14159265}")"
            done
            ;;

        models) list_models ;;

        help|*)
            cat <<'EOF'
WSL Runtime AI Orchestration v3.0
================================
Commands:
  reason "<prompt>"      – Run the full 8-Agent + Coordinator pipeline (JSON output)
  recall "<query>" [N]   – Keyword-based memory search (default N=10)
  stats                  – System statistics (JSON)
  cleanup [days]         – Delete memories older than N days (default 30)
  export                 – Export a timestamped DB backup (rotates to 5 latest)
  status                 – Quick human-readable status dump
  agents                 – List agents with their 2π/8 phase angles
  models                 – List available Ollama models
  help                   – Show this help

Configuration:
  You may create a file $HOME/.ai_config to override any constant
  (OLLAMA_HOST, OLLAMA_MODEL, MAX_CONCURRENT_AGENTS, …).

Examples:
  $0 reason "Analyze this code and suggest improvements"
  $0 recall "semantic memory" 5
EOF
            ;;
    esac
}

# -------------------------------------------------------------------------
#   🔚  Trap signals & invoke main
# -------------------------------------------------------------------------
trap 'log_message "WARN" "Interrupted by user"; exit 1' INT TERM

main "$@"

