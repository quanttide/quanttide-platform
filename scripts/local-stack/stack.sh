#!/usr/bin/env bash
# 本地完整栈（beta 阶段演练）：qtcloud-auth / qtcloud-course / qtcloud-learn /
# qtclass provider / qtclass lite + 本地前缀网关 + 种子数据。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"

STACK_DIR="$HOME/.quanttide/local-stack"
BIN_DIR="$STACK_DIR/bin"
LOG_DIR="$STACK_DIR/logs"
PID_DIR="$STACK_DIR/pids"
AUTH_DB="$STACK_DIR/auth.db"
JWT_KEY_FILE="$STACK_DIR/jwt_private_key.b64"
COURSE_DATA_DIR="$STACK_DIR/course-data"
LEARN_DATA_DIR="$STACK_DIR/learn"
SEED_FILE="$STACK_DIR/seed.json"

PY="${PYTHON:-python3}"
ADMIN_PASSWORD="${ADMIN_PASSWORD:-admin-local-123456}"

AUTH_SRC="/home/iguo/repos/quanttide/domains/quanttide-auth/apps/qtcloud-auth/src/provider"
COURSE_SRC="/home/iguo/repos/quanttide/domains/quanttide-course/apps/qtcloud-course/src/provider"
LEARN_SRC="/home/iguo/repos/quanttide/domains/quanttide-learn/apps/qtcloud-learn/src/provider"
QTCLASS_SRC="/home/iguo/repos/quanttide/defaults/quanttide-tech/apps/qtclass/src/provider"
LITE_SRC="/home/iguo/repos/quanttide/defaults/quanttide-tech/apps/qtclass/src/lite"

GATEWAY_PORT=8080
AUTH_PORT=8101
COURSE_PORT=8102
LEARN_PORT=8103
QTCLASS_PORT=8104
LITE_PORT=5173

mkdir -p "$BIN_DIR" "$LOG_DIR" "$PID_DIR" "$COURSE_DATA_DIR" "$LEARN_DATA_DIR"

log() { printf '[stack] %s\n' "$*"; }

pid_alive() {
  local pidfile="$PID_DIR/$1.pid"
  [ -f "$pidfile" ] || return 1
  local pid
  pid="$(cat "$pidfile" 2>/dev/null || true)"
  [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null
}

stop_service() {
  local name="$1"
  local pidfile="$PID_DIR/$name.pid"
  if [ ! -f "$pidfile" ]; then
    log "$name: 无 pid 文件"
    return 0
  fi
  local pid
  pid="$(cat "$pidfile" 2>/dev/null || true)"
  if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
    if [ "$name" = "lite" ]; then
      kill -TERM -- "-$pid" 2>/dev/null || kill -TERM "$pid" 2>/dev/null || true
    else
      kill -TERM "$pid" 2>/dev/null || true
    fi
    for _ in $(seq 1 20); do
      if ! kill -0 "$pid" 2>/dev/null; then break; fi
      sleep 0.2
    done
    if [ "$name" = "lite" ]; then
      kill -KILL -- "-$pid" 2>/dev/null || true
    else
      kill -KILL "$pid" 2>/dev/null || true
    fi
    log "$name: 已停止 (pid $pid)"
  else
    log "$name: 未在运行"
  fi
  rm -f "$pidfile"
}

ensure_key() {
  if [ ! -s "$JWT_KEY_FILE" ]; then
    log "生成本地 JWT RSA 私钥 -> $JWT_KEY_FILE"
    openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 2>/dev/null \
      | base64 -w0 > "$JWT_KEY_FILE"
    chmod 600 "$JWT_KEY_FILE"
  fi
}

build_all() {
  local svc
  for svc in auth:"$AUTH_SRC" course:"$COURSE_SRC" learn:"$LEARN_SRC" qtclass:"$QTCLASS_SRC"; do
    local name="${svc%%:*}"
    local src="${svc#*:}"
    log "构建 $name ($src)"
    (cd "$src" && go build -o "$BIN_DIR/$name" ./cmd/server)
  done
}

start_provider() {
  local name="$1" port="$2" workdir="$3"
  shift 3
  if pid_alive "$name"; then
    log "$name: 已在运行 (pid $(cat "$PID_DIR/$name.pid"))"
    return 0
  fi
  local bin="$BIN_DIR/$name"
  local logfile="$LOG_DIR/$name.log"
  log "启动 $name :$port"
  (
    cd "$workdir"
    exec env "$@" "$bin"
  ) >> "$logfile" 2>&1 &
  echo $! > "$PID_DIR/$name.pid"
}

health_url() {
  "$PY" - "$1" <<'PY'
import sys, urllib.request
try:
    with urllib.request.urlopen(sys.argv[1], timeout=2) as r:
        sys.exit(0 if r.status == 200 else 1)
except Exception:
    sys.exit(1)
PY
}

wait_health() {
  local label="$1" url="$2" tries="${3:-60}"
  local i
  for i in $(seq 1 "$tries"); do
    if health_url "$url"; then
      log "healthz OK: $label $url"
      return 0
    fi
    sleep 0.5
  done
  log "healthz 超时: $label $url（看日志 $LOG_DIR）"
  return 1
}

cmd_up() {
  ensure_key
  build_all

  local jwt
  jwt="$(cat "$JWT_KEY_FILE")"

  start_provider auth "$AUTH_PORT" "$STACK_DIR" \
    LISTEN_ADDR="127.0.0.1:$AUTH_PORT" \
    DB_SQLITE_DSN="$AUTH_DB" \
    JWT_PRIVATE_KEY="$jwt" \
    OIDC_ISSUER="http://localhost:$GATEWAY_PORT/qtcloud-auth" \
    ADMIN_PASSWORD="$ADMIN_PASSWORD" \
    FEATURE_SMS=false \
    FEATURE_EMAIL=false

  start_provider course "$COURSE_PORT" "$COURSE_DATA_DIR" \
    LISTEN_ADDR="127.0.0.1:$COURSE_PORT" \
    DATA_DIR="$COURSE_DATA_DIR" \
    QTCLOUD_COURSE_STORE=local \
    QTCLOUD_API_BASE_URL="http://localhost:$GATEWAY_PORT"

  start_provider learn "$LEARN_PORT" "$STACK_DIR" \
    PORT="$LEARN_PORT" \
    DATA_DIR="$LEARN_DATA_DIR" \
    QTCLOUD_LEARN_API_BASE_URL="http://localhost:$GATEWAY_PORT"

  start_provider qtclass "$QTCLASS_PORT" "$STACK_DIR" \
    LISTEN_ADDR="127.0.0.1:$QTCLASS_PORT" \
    QTCLASS_API_BASE_URL="http://localhost:$GATEWAY_PORT" \
    QTCLASS_LEARN_API_BASE_URL="http://localhost:$GATEWAY_PORT/qtcloud-learn"

  if pid_alive gateway; then
    log "gateway: 已在运行 (pid $(cat "$PID_DIR/gateway.pid"))"
  else
    log "启动 gateway :$GATEWAY_PORT (python 标准库)"
    "$PY" "$SCRIPT_DIR/gateway.py" >> "$LOG_DIR/gateway.log" 2>&1 &
    echo $! > "$PID_DIR/gateway.pid"
  fi

  wait_health "gateway" "http://localhost:$GATEWAY_PORT/healthz" 40 || true
  wait_health "qtcloud-auth" "http://localhost:$GATEWAY_PORT/qtcloud-auth/healthz" 60
  wait_health "qtcloud-course" "http://localhost:$GATEWAY_PORT/qtcloud-course/healthz" 60
  wait_health "qtcloud-learn" "http://localhost:$GATEWAY_PORT/qtcloud-learn/healthz" 60
  wait_health "qtclass" "http://localhost:$GATEWAY_PORT/qtclass/healthz" 60

  log "本地完整栈已启动"
  log "网关:      http://localhost:$GATEWAY_PORT"
  log "auth:      http://localhost:$GATEWAY_PORT/qtcloud-auth  (直连 http://127.0.0.1:$AUTH_PORT)"
  log "course:    http://localhost:$GATEWAY_PORT/qtcloud-course (直连 http://127.0.0.1:$COURSE_PORT)"
  log "learn:     http://localhost:$GATEWAY_PORT/qtcloud-learn (直连 http://127.0.0.1:$LEARN_PORT)"
  log "qtclass:   http://localhost:$GATEWAY_PORT/qtclass      (直连 http://127.0.0.1:$QTCLASS_PORT)"
  log "lite:      http://localhost:$LITE_PORT  (用 bash scripts/local-stack/stack.sh lite 启动)"
  log "admin:     $ADMIN_PASSWORD"
  log "数据目录:  $STACK_DIR"
}

cmd_down() {
  stop_service lite
  stop_service gateway
  stop_service qtclass
  stop_service learn
  stop_service course
  stop_service auth
}

cmd_status() {
  local name
  for name in auth:8101:qtcloud-auth course:8102:qtcloud-course learn:8103:qtcloud-learn qtclass:8104:qtclass; do
    local svc="${name%%:*}"
    local rest="${name#*:}"
    local port="${rest%%:*}"
    local prefix="${rest#*:}"
    local state="stopped"
    if pid_alive "$svc"; then state="pid $(cat "$PID_DIR/$svc.pid")"; fi
    local h="fail"
    if health_url "http://localhost:$GATEWAY_PORT/$prefix/healthz"; then h="200"; fi
    printf '%-10s port=%-5s pid=%-20s via-gateway-healthz=%s\n' "$svc" "$port" "$state" "$h"
  done
  local g="fail"
  if health_url "http://localhost:$GATEWAY_PORT/healthz"; then g="200"; fi
  printf '%-10s port=%-5s pid=%-20s healthz=%s\n' "gateway" "$GATEWAY_PORT" "$(pid_alive gateway && cat "$PID_DIR/gateway.pid" || echo stopped)" "$g"
  local l="fail"
  if health_url "http://localhost:$LITE_PORT/"; then l="200"; fi
  printf '%-10s port=%-5s pid=%-20s http=%s\n' "lite" "$LITE_PORT" "$(pid_alive lite && cat "$PID_DIR/lite.pid" || echo stopped)" "$l"
}

cmd_seed() {
  ADMIN_PASSWORD="$ADMIN_PASSWORD" "$PY" "$SCRIPT_DIR/seed.py"
}

cmd_lite() {
  local action="${1:-start}"
  case "$action" in
    stop)
      stop_service lite
      return 0
      ;;
    start|run)
      ;;
    *)
      echo "用法: stack.sh lite [start|stop]" >&2
      return 1
      ;;
  esac
  if [ ! -d "$LITE_SRC/node_modules" ]; then
    log "lite 缺 node_modules，执行 npm ci --registry=https://registry.npmmirror.com"
    (cd "$LITE_SRC" && npm ci --registry=https://registry.npmmirror.com)
  fi
  if pid_alive lite; then
    log "lite: 已在运行 (pid $(cat "$PID_DIR/lite.pid"))"
    return 0
  fi
  log "启动 lite dev :$LITE_PORT"
  (
    cd "$LITE_SRC"
    exec env \
      QTCLASS_API_BASE_URL="http://localhost:$GATEWAY_PORT/qtclass" \
      QTCLOUD_AUTH_BASE_URL="http://localhost:$GATEWAY_PORT/qtcloud-auth" \
      QTCLOUD_LEARN_API_BASE_URL="http://localhost:$GATEWAY_PORT/qtcloud-learn" \
      setsid npm run dev -- --host 127.0.0.1 --port "$LITE_PORT"
  ) >> "$LOG_DIR/lite.log" 2>&1 &
  echo $! > "$PID_DIR/lite.pid"
  wait_health "lite" "http://localhost:$LITE_PORT/" 60
  log "lite dev 已启动: http://localhost:$LITE_PORT"
}

cmd_logs() {
  local svc="${1:-all}"
  local lines="${2:-60}"
  if [ "$svc" = "all" ]; then
    local f
    for f in "$LOG_DIR"/*.log; do
      [ -f "$f" ] || continue
      echo "===== $(basename "$f") ====="
      tail -n "$lines" "$f"
    done
  else
    tail -n "$lines" "$LOG_DIR/$svc.log"
  fi
}

usage() {
  cat <<EOF
用法: stack.sh <up|down|status|seed|lite|logs>
  up              构建并启动四个 provider + 本地网关，轮询 healthz
  down            停止所有由本脚本启动的进程
  status          查看各端口/pid/healthz
  seed            运行幂等种子脚本（seed.py）
  lite [start|stop] 启动/停止 lite vite dev (:5173)
  logs [svc] [n]  查看日志尾部（默认全部服务最近 60 行）
EOF
}

main() {
  local cmd="${1:-}"
  shift || true
  case "$cmd" in
    up) cmd_up ;;
    down) cmd_down ;;
    status) cmd_status ;;
    seed) cmd_seed ;;
    lite) cmd_lite "$@" ;;
    logs) cmd_logs "$@" ;;
    *) usage; exit 1 ;;
  esac
}

main "$@"
