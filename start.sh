#!/usr/bin/env bash
# Быстрый старт лендинга Staff RF.
# Скрипт создаёт cms.env, готовит Docker-сеть, выбирает наполнение и поднимает контейнер.

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT_DIR"

COMPOSE=(docker compose)
CONTENT_DIR="$ROOT_DIR/content"
TEMPLATES_DIR="$CONTENT_DIR/templates"
CONTENT_FILE="$CONTENT_DIR/content.json"
ENV_FILE="$ROOT_DIR/cms.env"
CREATED_PASSWORD=""

say() { printf '%s\n' "$*"; }
die() { printf 'Ошибка: %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<'EOF'
Быстрый старт лендинга Staff RF

Использование:
  ./start.sh              интерактивное меню
  ./start.sh empty        поднять пустой лендинг (заготовка для наполнения)
  ./start.sh demo         поднять демо-лендинг с шестью продуктами
  ./start.sh start        запустить текущий content/content.json
  ./start.sh stop         остановить контейнер
  ./start.sh restart      перезапустить контейнер
  ./start.sh status       показать статус, порты и адреса
  ./start.sh logs         смотреть логи
  ./start.sh --help       эта справка

Порты задаются в .env рядом с docker-compose.yml:
  LANDING_PORT=8080
  LANDING_HTTPS_PORT=8443
EOF
}

need_docker() {
  command -v docker >/dev/null 2>&1 || die "Docker не установлен. Установите Docker Engine и Docker Compose v2."
  docker compose version >/dev/null 2>&1 || die "Не найден Docker Compose v2 (команда 'docker compose')."
  docker info >/dev/null 2>&1 || die "Docker daemon недоступен. Проверьте, что Docker запущен и у пользователя есть права."
}

gen_secret() {
  if command -v python3 >/dev/null 2>&1; then
    python3 -c 'import secrets; print(secrets.token_urlsafe(48))'
  elif command -v openssl >/dev/null 2>&1; then
    openssl rand -base64 48 | tr -d '\n'
  else
    die "Для генерации секретов нужен python3 или openssl."
  fi
}

gen_password() {
  if command -v python3 >/dev/null 2>&1; then
    python3 - <<'PY'
import secrets
import string
alphabet = string.ascii_letters + string.digits
print(''.join(secrets.choice(alphabet) for _ in range(24)))
PY
  elif command -v openssl >/dev/null 2>&1; then
    openssl rand -base64 24 | tr -d '\n/+=' | cut -c1-24
  else
    die "Для генерации пароля нужен python3 или openssl."
  fi
}

ensure_env() {
  if [ -f "$ENV_FILE" ]; then
    return 0
  fi
  local password secret
  password="$(gen_password)"
  secret="$(gen_secret)"
  umask 077
  {
    printf 'ADMIN_PASSWORD=%s\n' "$password"
    printf 'SECRET_KEY=%s\n' "$secret"
  } > "$ENV_FILE"
  chmod 600 "$ENV_FILE"
  CREATED_PASSWORD="$password"
  say "Создан cms.env с логином admin и случайным паролем."
}

ensure_network() {
  if docker network inspect tabel_tabel >/dev/null 2>&1; then
    return 0
  fi
  docker network create tabel_tabel >/dev/null
  say "Создана Docker-сеть tabel_tabel."
}

backup_content() {
  if [ ! -f "$CONTENT_FILE" ]; then
    return 0
  fi
  mkdir -p "$CONTENT_DIR/backups"
  local name
  name="content-manual-$(date +%Y%m%d-%H%M%S).json"
  cp "$CONTENT_FILE" "$CONTENT_DIR/backups/$name"
  say "Текущий контент сохранён: content/backups/$name"
}

apply_template() {
  local template="$1"
  local label="$2"
  [ -f "$template" ] || die "Не найден шаблон: ${template#$ROOT_DIR/}"
  if command -v python3 >/dev/null 2>&1; then
    python3 -m json.tool "$template" >/dev/null 2>&1 || die "Шаблон содержит некорректный JSON: ${template#$ROOT_DIR/}"
  fi
  backup_content
  mkdir -p "$CONTENT_DIR"
  cp "$template" "$CONTENT_FILE"
  say "Выбрано наполнение: $label."
}

http_port() {
  local mapping port
  mapping="$("${COMPOSE[@]}" port landing 8000 2>/dev/null | head -n1 || true)"
  port="${mapping##*:}"
  if [ -z "$port" ] || [ "$port" = "$mapping" ]; then
    port="${LANDING_PORT:-8080}"
    port="${port##*:}"
  fi
  printf '%s' "$port"
}

https_port() {
  local mapping port
  mapping="$("${COMPOSE[@]}" port landing 8443 2>/dev/null | head -n1 || true)"
  [ -n "$mapping" ] || return 0
  port="${mapping##*:}"
  printf '%s' "$port"
}

wait_for_health() {
  local port="$1"
  local i
  for i in $(seq 1 45); do
    if "${COMPOSE[@]}" exec -T landing python -c \
      "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8000/health', timeout=5)" >/dev/null 2>&1; then
      return 0
    fi
    if curl -fsS "http://127.0.0.1:${port}/health" >/dev/null 2>&1; then
      return 0
    fi
    if ! "${COMPOSE[@]}" ps --status running --quiet landing 2>/dev/null | grep -q .; then
      say "Контейнер не перешёл в состояние running. Последние строки лога:"
      "${COMPOSE[@]}" logs --tail=40 landing || true
      return 1
    fi
    sleep 2
  done
  say "Сайт не ответил за 90 секунд. Проверьте логи: ./start.sh logs"
  return 1
}

print_access() {
  local port secure
  port="$(http_port)"
  secure="$(https_port)"
  say ""
  say "Готово. Лендинг запущен."
  say "  Сайт:    http://127.0.0.1:${port}/"
  say "  Админка: http://127.0.0.1:${port}/admin/login"
  say "  Логин:   admin"
  if [ -n "$CREATED_PASSWORD" ]; then
    say "  Пароль:  ${CREATED_PASSWORD} (сохранён в cms.env)"
  else
    say "  Пароль:  из файла cms.env (переменная ADMIN_PASSWORD)"
  fi
  if [ -n "$secure" ]; then
    say "  HTTPS:   https://127.0.0.1:${secure}/ (если включён в настройках)"
  fi
  say ""
  say "Остановить: ./start.sh stop    Логи: ./start.sh logs"
}

start_stack() {
  ensure_env
  ensure_network
  say "Собираю и запускаю контейнер landing..."
  "${COMPOSE[@]}" up -d --build
  local port
  port="$(http_port)"
  if wait_for_health "$port"; then
    print_access
  else
    die "Не удалось дождаться ответа /health."
  fi
}

stop_stack() {
  "${COMPOSE[@]}" down
  say "Контейнер landing остановлен."
}

show_status() {
  "${COMPOSE[@]}" ps || true
  local port
  port="$(http_port)"
  if [ -n "$port" ]; then
    say ""
    say "HTTP:  http://127.0.0.1:${port}/"
    say "Админ: http://127.0.0.1:${port}/admin/login"
  fi
}

show_logs() {
  "${COMPOSE[@]}" logs -f --tail=100 landing
}

mode_empty() {
  need_docker
  apply_template "$TEMPLATES_DIR/empty.json" "пустой лендинг"
  start_stack
}

mode_demo() {
  need_docker
  apply_template "$TEMPLATES_DIR/demo.json" "демо-лендинг с шестью продуктами"
  start_stack
}

mode_current() {
  need_docker
  [ -f "$CONTENT_FILE" ] || die "Нет файла content/content.json. Запустите ./start.sh empty или ./start.sh demo."
  start_stack
}

menu() {
  cat <<'EOF'
Лендинг Staff RF — быстрый старт

  1) Пустой лендинг      заготовка для наполнения через админку
  2) Демо-лендинг        6 готовых продуктов, описания и скриншоты
  3) Текущий контент     запустить content/content.json без замены
  4) Статус и адреса
  5) Логи
  6) Остановить
  0) Выход
EOF
  local choice
  read -r -p "Выберите пункт [1]: " choice
  choice="${choice:-1}"
  case "$choice" in
    1) mode_empty ;;
    2) mode_demo ;;
    3) mode_current ;;
    4) show_status ;;
    5) show_logs ;;
    6) stop_stack ;;
    0) exit 0 ;;
    *) die "Неизвестный пункт меню: $choice" ;;
  esac
}

command="${1:-}"
case "$command" in
  '' ) menu ;;
  empty|--empty ) mode_empty ;;
  demo|--demo ) mode_demo ;;
  start|--start|current|--current ) mode_current ;;
  stop|--stop|down|--down ) stop_stack ;;
  restart|--restart ) start_stack ;;
  status|--status|ps ) show_status ;;
  logs|--logs ) show_logs ;;
  -h|--help|help ) usage ;;
  * ) usage; exit 1 ;;
esac
