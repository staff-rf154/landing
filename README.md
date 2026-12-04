# Лендинг и визуальная CMS

Сайт и админка обслуживаются одним процессом FastAPI (Uvicorn) в контейнере
`landing`. Контент хранится в JSON, шаблоны рендерятся на сервере, статика
(стили, скрипты, изображения) отдаётся тем же приложением. Отдельный nginx внутри
проекта не используется: контейнер сам отдаёт сайт по HTTP и, при необходимости,
по HTTPS.

Наполнение не зашито в код: это обычный JSON в `content/content.json`. Поэтому
пустой, демо и любой свой лендинг используют один и тот же контейнер, админку и
API — меняется только файл контента.

---

## Быстрый запуск пустого лендинга

Требования: Docker Engine, Docker Compose v2, `curl`, а также `python3` или
`openssl` для генерации секретов.

```bash
git clone <репозиторий> landing
cd landing
chmod +x start.sh
./start.sh empty
```

Что делает команда:

1. проверяет Docker и Docker Compose v2;
2. при первом запуске создаёт `cms.env` с логином `admin`, случайным паролем и
   `SECRET_KEY` (пароль показывается один раз и сохраняется в файле);
3. создаёт Docker-сеть `tabel_tabel`, если её нет;
4. сохраняет текущий `content/content.json` в `content/backups/` (если файл есть);
5. копирует пустую заготовку `content/templates/empty.json` в
   `content/content.json`;
6. собирает образ, поднимает контейнер `landing` и ждёт ответа `/health`.

После старта скрипт печатает адреса:

- сайт: `http://<сервер>:8080/`;
- админка: `http://<сервер>:8080/admin/login`;
- логин: `admin`, пароль — из `cms.env` (`ADMIN_PASSWORD`);
- HTTPS: `https://<сервер>:8443/` — только если включён в настройках.

Дальше открывайте `/admin` и наполняйте сайт: тексты, блоки, меню, цвета и
контакты редактируются без правки кода. Изменения сохраняются в
`content/content.json` и подхватываются сайтом сразу, без перезапуска.

Остановить и посмотреть состояние:

```bash
./start.sh stop
./start.sh status
./start.sh logs
```

---

## Запуск демо-лендинга

Демо — это готовый шаблон контента `content/templates/demo.json`. Запуск
отличается только выбором наполнения:

```bash
./start.sh demo
```

Перед заменой содержимого скрипт сохраняет текущий `content/content.json` в
`content/backups/content-manual-YYYYmmdd-HHMMSS.json`. Загруженные изображения
(`content/uploads/`) и сертификаты (`content/certs/`) при смене шаблона не
удаляются.

Вернуться к пустому лендингу или запустить уже существующий контент:

```bash
./start.sh empty      # заменить контент пустой заготовкой
./start.sh start      # запустить текущий content/content.json без замены
```

При запущенном контейнере достаточно заменить `content/content.json` — приложение
кэширует контент по `mtime` и увидит новый файл без перезапуска.

---

## Режимы `start.sh`

Без аргументов скрипт показывает интерактивное меню.

| Команда              | Действие                                              |
|----------------------|-------------------------------------------------------|
| `./start.sh`         | интерактивное меню                                    |
| `./start.sh empty`   | поднять пустой лендинг                                |
| `./start.sh demo`    | поднять лендинг на демо-шаблоне                       |
| `./start.sh start`   | запустить текущий `content/content.json` без замены   |
| `./start.sh stop`    | остановить контейнер                                  |
| `./start.sh restart` | пересобрать и перезапустить контейнер                 |
| `./start.sh status`  | статус контейнера, порты и адреса                     |
| `./start.sh logs`    | логи в реальном времени                               |
| `./start.sh --help`  | справка                                               |

---

## Ручной запуск без скрипта

```bash
cp cms.env.example cms.env     # задайте свои ADMIN_PASSWORD и SECRET_KEY
docker network create tabel_tabel 2>/dev/null || true
docker compose up -d --build
docker compose ps
curl -fsS http://127.0.0.1:8080/health
curl -fsSk https://127.0.0.1:8443/health   # если HTTPS включён
```

`SECRET_KEY` можно сгенерировать так:

```bash
python3 -c 'import secrets; print(secrets.token_urlsafe(48))'
```

Перед первым ручным запуском файл контента должен существовать. Его можно
скопировать из шаблона:

```bash
mkdir -p content
cp content/templates/empty.json content/content.json
```

---

## Архитектура

```
Интернет
   │
   ▼
Edge nginx (TLS, домены, ACME)   (необязателен)
   │  proxy_pass http://landing:8000
   ▼
landing (FastAPI + Jinja2, Uvicorn) — один контейнер
   ├── HTTP  :8000        → работает всегда
   ├── HTTPS :8443        → если включён в настройках CMS
   ├── /                 → отрендеренный сайт из content/content.json
   ├── /admin, /preview  → админка и предпросмотр
   ├── /admin/api/*      → JSON API (сессионная авторизация)
   ├── /assets/*         → статика сайта (скриншоты, favicon, OG)
   └── /uploads/*        → загруженные через админку изображения
```

Контейнер публикует порт `8080` по HTTP (меняется `LANDING_PORT`) и `8443` по
HTTPS (`LANDING_HTTPS_PORT`). Внутри Docker у него есть алиасы `landing-cms` и
`landing-web-1`, поэтому старые конфиги edge-nginx продолжают работать. Прямой
доступ по HTTP, собственный HTTPS и HTTPS через edge-nginx поддерживаются
одновременно.

HTTP-сервер работает всегда. HTTPS поднимается вторым процессом Uvicorn на порту
`8443`, если в настройках включён `https_enabled` и выбран существующий
сертификат. Менеджер HTTPS периодически перечитывает настройки и файлы
сертификата, поэтому после сохранения в админке или замены файлов сертификат
перезагружается без рестарта контейнера.

---

## Состав репозитория

```
.
├── start.sh                    # быстрый старт: пустой / демо / текущий контент
├── .env.example                # пример внешних портов (LANDING_PORT и др.)
├── cms.env.example             # пример секретов; рабочий cms.env создаёт start.sh
├── app.js                      # JS сайта: меню, лайтбокс, анимации
├── styles.css                  # стили сайта
├── index.html                  # архив прежней статической версии (не используется)
├── nginx.conf                  # архив конфига прежнего nginx-контейнера (не используется)
├── robots.txt / sitemap.xml    # шаблоны, хост подставляется из canonical
├── e93abb...txt                # ключ IndexNow (публичный)
├── assets/                     # favicon, OG-изображение, картинки, скриншоты
├── cms/
│   ├── app.py                  # приложение: рендер, API, авторизация, сертификаты
│   ├── run.py                  # запуск HTTP и HTTPS, автоподхват настроек
│   ├── Dockerfile              # собирает единый образ landing
│   ├── requirements.txt
│   ├── templates/
│   │   ├── site.html           # каркас сайта
│   │   ├── login.html          # страница входа
│   │   ├── admin.html          # каркас админки
│   │   ├── _macros.html        # общие макросы (фон, поля и т.п.)
│   │   └── blocks/*.html       # партиалы блоков: hero, product, ...
│   └── static/
│       ├── admin.css           # стили админки
│       └── admin.js            # логика админки (без сборки и зависимостей)
├── content/
│   ├── content.json            # ЕДИНСТВЕННЫЙ источник контента сайта
│   ├── templates/
│   │   ├── empty.json          # заготовка пустого лендинга
│   │   └── demo.json           # демо-шаблон
│   ├── uploads/                # загрузки из админки (не в git)
│   ├── certs/                  # сертификаты HTTPS (не в git)
│   └── backups/                # автобэкапы контента (не в git)
├── cms.env                     # секреты (не в git, см. .gitignore)
├── .dockerignore               # исключения при сборке единого образа
└── docker-compose.yml          # один сервис landing
```

---

## Переменные окружения

| Переменная           | Обязательна | По умолчанию | Назначение                                                             |
|----------------------|-------------|--------------|------------------------------------------------------------------------|
| `ADMIN_PASSWORD`     | да          | —            | Пароль администратора (логин всегда `admin`)                           |
| `SECRET_KEY`         | да          | —            | Ключ подписи сессионной cookie `sr_cms`                                 |
| `DATA_DIR`           | нет         | `/data`      | Каталог с `content.json`, `templates/`, `uploads/`, `certs/`, `backups/` |
| `SITE_DIR`           | нет         | `/app`       | Каталог со статикой сайта (`styles.css`, `assets`, sitemap и т.д.)      |
| `LANDING_PORT`       | нет         | `8080`       | Внешний порт хоста для HTTP (переменная compose)                       |
| `LANDING_HTTPS_PORT` | нет         | `8443`       | Внешний порт хоста для HTTPS (переменная compose)                      |
| `HTTP_PORT`          | нет         | `8000`       | Внутренний порт HTTP-сервера                                           |
| `HTTPS_PORT`         | нет         | `8443`       | Внутренний порт HTTPS-сервера                                          |
| `HTTPS_POLL_INTERVAL`| нет         | `2`          | Интервал (сек) перечитывания настроек и сертификата HTTPS               |

Без `ADMIN_PASSWORD` и `SECRET_KEY` приложение не стартует. Порты хоста задаются
в `.env` рядом с `docker-compose.yml` или в окружении:

```env
LANDING_PORT=8080
LANDING_HTTPS_PORT=8443
```

Чтобы порт был доступен только локально, укажите привязку к адресу, например
`LANDING_PORT=127.0.0.1:8080`. Чтобы открыть сайт на другом порту, поменяйте
`LANDING_PORT` и выполните `./start.sh restart` (или `docker compose up -d`).

---

## Модель контента

`content/content.json` состоит из двух частей:

```json
{
  "settings": { "...": "..." },
  "blocks": [
    { "id": "hero", "type": "hero", "enabled": true, "bg_color": "", "bg_image": "", "...": "..." }
  ]
}
```

### Настройки (`settings`)

| Ключ               | Назначение                                                              |
|--------------------|-------------------------------------------------------------------------|
| `site_title`       | `<title>` и OG-заголовок                                                |
| `site_description` | meta description и OG-описание                                          |
| `canonical`        | базовый URL сайта (canonical, OG, JSON-LD, sitemap, robots)             |
| `brand`            | название бренда                                                         |
| `brand_mark`       | 1–2 символа для значка в шапке и подвале                                |
| `accent`           | основной цвет (`--accent`)                                              |
| `accent2`          | дополнительный цвет (`--accent-2`)                                      |
| `bg`               | тёмный фон (`--bg`)                                                     |
| `og_image`         | OG-изображение (путь или URL)                                           |
| `nav`              | меню: список `{label, href}`                                           |
| `footer_name`      | название в подвале                                                      |
| `footer_note`      | описание в подвале                                                      |
| `footer_links`     | ссылки подвала: `{label, href}`                                         |
| `footer_contacts`  | контакты подвала: `{label, href}`                                       |
| `footer_copyright` | строка копирайта                                                        |
| `https_enabled`    | включить HTTPS-сервер на порту `8443`                                   |
| `https_cert`       | имя сертификата из `content/certs/<имя>/`                               |
| `custom_css`       | произвольный CSS, вставляется в `<style>` на сайте                      |

Если `canonical` не задан, базой служит текущий адрес запроса.

### Общие поля блока

| Поле       | Тип    | Назначение                                              |
|------------|--------|---------------------------------------------------------|
| `id`       | строка | Уникальный идентификатор (нормализуется при сохранении) |
| `type`     | строка | Тип блока, определяет шаблон и форму                    |
| `enabled`  | bool   | Выключенный блок не рендерится                          |
| `bg_color` | цвет   | Цвет фона секции                                        |
| `bg_image` | URL    | Фоновое изображение (с затемнением)                     |

### Типы блоков

| Тип          | Назначение                | Ключевые поля                                                          |
|--------------|---------------------------|------------------------------------------------------------------------|
| `hero`       | Первый экран              | `eyebrow`, `title`, `accent`, `lead`, `buttons[]`, `facts[]`           |
| `product`    | Секция продукта           | `anchor`, `eyebrow`, `title`, `lead`, `chips[]`, `actions[]`, `hint`, `features[]`, `gallery{...}`, `deploy[]`, `alt` |
| `monitoring` | Карточки мониторинга      | `anchor`, `eyebrow`, `title`, `lead`, `cards[]`, `pillars[]`, `alt`    |
| `text`       | Текстовый блок            | `anchor`, `eyebrow`, `title`, `lead`, `body` (HTML), `alt`             |
| `gallery`    | Галерея изображений       | `anchor`, `title`, `note`, `columns`, `images[]`, `alt`                |
| `cta`        | Призыв к действию         | `anchor`, `title`, `text`, `contacts[]`, `buttons[]`                   |
| `html`       | Произвольный HTML         | `anchor`, `html`                                                       |

Поля с пометкой «можно HTML» выводятся без экранирования — используйте только
доверенный контент. Лимиты и валидация описаны в разделе «Файлы, лимиты,
бэкапы».

---

## Админка

- Вход: `/admin/login`, логин `admin`, пароль из `cms.env`.
- Сессия: подписанная cookie `sr_cms`, срок 7 дней, `HttpOnly`, `SameSite=Lax`.
  При HTTPS cookie автоматически получает флаг `Secure`, при прямом HTTP остаётся
  рабочей — поэтому вход работает и через edge-nginx, и по прямому порту.
- Вкладка «Блоки»: список слева, редактор справа. Блоки можно перетаскивать,
  двигать ↑ / ↓, отключать и удалять. Внизу — выбор типа и кнопка «Добавить блок».
- Формы блоков и настроек строятся автоматически из схемы (`BLOCK_SCHEMA`,
  `SETTINGS_SCHEMA` в `cms/app.py`): текст, textarea, цвет, изображение, флаг,
  список, группа, select.
- Кнопка «Превью» открывает панель предпросмотра `/preview`:
  - на широких экранах — третьей колонкой;
  - на узких — поверх экрана, с кнопкой «Закрыть»;
  - кнопки устройств переключают ширину iframe.
- Вкладка «Настройки» — все ключи из таблицы `settings`. Раздел «HTTPS»:
  включение, выбор активного сертификата, список установленных сертификатов,
  загрузка пары «сертификат + приватный ключ» (PEM) и генерация самоподписанного
  сертификата с произвольными доменами и IP. Изменения применяются сразу после
  «Сохранить», рестарт контейнера не нужен.
- Сертификаты лежат в `content/certs/<имя>/fullchain.pem` и `privkey.pem`.
  Приватный ключ записывается с правами `600`, каталог — `700`.
- «Сохранить» отправляет контент на сервер; `Ctrl+S` / `Cmd+S` работают так же.
- При несохранённых изменениях страница предупреждает при закрытии.
- После сохранения сайт обновляется сразу: контент кэшируется по `mtime` файла.

---

## HTTP API

Все изменяющие запросы требуют активной сессии администратора и корректного
`Origin` (совпадает с `Host` запроса).

| Метод  | Путь                        | Назначение                                        |
|--------|-----------------------------|---------------------------------------------------|
| GET    | `/`                         | Сайт                                              |
| GET    | `/index.html`               | 301-редирект на `/` (совместимость)               |
| GET    | `/preview`                  | Сайт для iframe-предпросмотра (`no-store`)        |
| GET    | `/health`                   | Проверка чтения контента                          |
| GET    | `/admin/login`              | Форма входа                                       |
| POST   | `/admin/login`              | Вход (`username`, `password`), 303 на `/admin`    |
| POST   | `/admin/logout`             | Выход                                             |
| GET    | `/admin`                    | Интерфейс админки                                 |
| GET    | `/admin/api/content`        | Текущий JSON контента                             |
| PUT    | `/admin/api/content`        | Сохранить контент (JSON, до 3 МБ)                 |
| POST   | `/admin/api/upload`         | Загрузка изображения (тело запроса, до 12 МБ)     |
| GET    | `/admin/api/certs`          | Список сертификатов и активный сертификат         |
| POST   | `/admin/api/certs/generate` | Создать самоподписанный сертификат (`name`, `domains`) |
| POST   | `/admin/api/certs/upload`   | Загрузить пару (`name`, `certificate`, `key`, multipart) |
| DELETE | `/admin/api/certs/<name>`   | Удалить сертификат (кроме активного)              |
| GET    | `/styles.css`, `/app.js`, `/robots.txt`, `/sitemap.xml` | Статика и SEO-файлы |
| GET    | `/uploads/<file>`           | Загруженные изображения                           |
| GET    | `/assets/<path>`            | Статика сайта                                     |

Ошибки: `401` — нет сессии, `403` — чужой Origin, `400` — некорректные данные,
`413` — превышен размер, `429` — слишком много попыток входа (10 за 5 минут на
IP).

---

## Файлы, лимиты, бэкапы

- Загрузки: PNG, JPEG, GIF, WebP; тип определяется по magic bytes, не по имени;
  имя файла — UUID; максимум 12 МБ. SVG не принимается.
- Контент: максимум 3 МБ, не более 100 блоков, только известные типы блоков.
- `id` блоков нормализуется (только `a-zA-Z0-9_-`, до 40 символов), дубли
  автоматически получают суффикс.
- При каждом сохранении предыдущая версия `content.json` копируется в
  `content/backups/content-YYYYmmdd-HHMMSS.json`; хранятся последние 20 файлов.
- Запись атомарная: сначала `.tmp`, затем `os.replace`.
- Сертификаты: максимум 1 МБ на файл сертификата и ключа; пара проверяется
  `openssl` на парсинг и совпадение публичной части ключа.

Восстановление из бэкапа:

```bash
ls -t content/backups | head            # найти нужный бэкап
cp content/backups/content-XXXX.json content/content.json
curl -fsS http://127.0.0.1:8080/health  # контейнер подхватит файл по mtime
```

---

## Безопасность

- Пароль и ключ сессии — только в `cms.env` (в репозиторий не попадают).
- Сравнение логина и пароля — `secrets.compare_digest`.
- Rate limit на вход: 10 неудачных попыток за 5 минут с одного IP.
- Проверка Origin для POST/PUT/PATCH/DELETE.
- Cookie сессии: `HttpOnly`, `SameSite=Lax`, `Secure` при HTTPS. За edge-nginx
  HTTPS определяется по `X-Forwarded-Proto`, при прямом HTTP cookie остаётся
  рабочей.
- Приватные ключи сертификатов лежат только в `content/certs/` (исключён из git),
  записываются с правами `600`, каталог — `700`.
- Самоподписанный сертификат вызывает предупреждение браузера — для публичного
  домена загрузите сертификат удостоверяющего центра или используйте edge-nginx.
- Заголовки: `X-Content-Type-Options`, `Referrer-Policy`,
  `X-Frame-Options: SAMEORIGIN`, `Content-Language: ru`.
- Статика и SEO-файлы кэшируются, HTML сайта — `no-cache`, админка — `no-store`.
- Ответы сжимаются gzip (HTML, CSS, JS, JSON, SVG) при размере от 1 КБ.
- HTML-поля блоков (`html`, `body`, `hint`, `text`) не экранируются — не давайте
  доступ к админке недоверенным людям.

---

## SEO

- `canonical` берётся из настроек и используется в `<link rel="canonical">`,
  Open Graph, Twitter Card, JSON-LD.
- JSON-LD собирается динамически: Organization и WebSite берут бренд из настроек,
  а SoftwareApplication — из включённых блоков типа `product`. Поэтому разметка
  автоматически соответствует текущему контенту.
- `sitemap.xml` и `robots.txt` отдаются динамически: домены проекта и строка
  `Host` заменяются на хост из `canonical`, служебные namespace-URL не меняются.
- OG-изображение: из настроек или `/assets/og-cover.png` по умолчанию.
- IndexNow-ключ отдаётся по адресу `/<ключ>.txt`.
- favicon: `/assets/favicon.svg`, `/assets/favicon.png`, `/favicon.ico`.

---

## Публикация на сервере и HTTPS

Контейнер `landing` самодостаточен: отдаёт сайт, админку, статику и API. Его можно
открыть напрямую по `http://<сервер>:8080`, по собственному HTTPS
`https://<сервер>:8443` (после включения в настройках) или поставить за edge nginx
с TLS. Для совместимости у контейнера есть DNS-алиасы `landing-cms` и
`landing-web-1`. Так как контейнер может быть пересоздан, адрес резолвится через
DNS Docker при каждом запросе:

```nginx
resolver 127.0.0.11 valid=10s ipv6=off;

server {
    listen 443 ssl;
    server_name example.com;

    ssl_certificate     /etc/nginx/ssl/apex/fullchain.pem;
    ssl_certificate_key /etc/nginx/ssl/apex/privkey.pem;

    set $landing_upstream http://landing:8000;
    location / {
        proxy_pass $landing_upstream$request_uri;
        proxy_set_header Host $host;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
    }
}
```

Если edge-nginx не используется, сайт доступен по `http://<сервер>:8080/`, а
после включения HTTPS — и по `https://<сервер>:8443/`. Порты меняются через
`LANDING_PORT` и `LANDING_HTTPS_PORT`, привязки к IP в compose нет. Чтобы открыть
порты только на локальном интерфейсе, задайте, например,
`LANDING_PORT=127.0.0.1:8080` и `LANDING_HTTPS_PORT=127.0.0.1:8443`.

Порядок включения HTTPS:

1. Откройте `/admin` → «Настройки» → раздел «HTTPS».
2. Загрузите пару `fullchain.pem` + `privkey.pem` либо создайте самоподписанный
   сертификат, указав домены и IP.
3. Включите «HTTPS включён», выберите сертификат и нажмите «Сохранить».
4. Проверьте: `curl -k https://127.0.0.1:8443/health`.

Сертификат перезагружается автоматически при сохранении настроек и при замене
файлов в `content/certs/<имя>/`. Перезапуск контейнера не требуется.

---

## Локальная разработка

Без Docker:

```bash
python3 -m venv .venv && . .venv/bin/activate
pip install -r cms/requirements.txt
export ADMIN_PASSWORD=dev SECRET_KEY=dev-secret
export DATA_DIR=$PWD/content SITE_DIR=$PWD
uvicorn cms.app:app --reload --port 8000
```

Откройте `http://127.0.0.1:8000/` — вход в админку работает и по HTTP: флаг
`Secure` добавляется к cookie автоматически только при HTTPS. Для локального
запуска с HTTPS и автоподхватом настроек используйте `python cms/run.py` (при
`DATA_DIR=$PWD/content`, `SITE_DIR=$PWD`, `HTTP_PORT=8000`, `HTTPS_PORT=8443`).

---

## Как добавить новый тип блока

1. Добавьте описание в `BLOCK_SCHEMA` и значения по умолчанию в `DEFAULTS`
   (`cms/app.py`).
2. Создайте партиал `cms/templates/blocks/<type>.html` (доступны `b` — блок,
   `s` — настройки, `request`).
3. Пересоберите и перезапустите единый контейнер:
   `docker compose up -d --build` (шаблоны и Python-код входят в образ).
4. В админке новый тип появится в списке «Добавить блок».

---

## Диагностика

```bash
./start.sh status
./start.sh logs
docker compose ps
docker compose logs -f landing
curl -fsS http://127.0.0.1:8080/health
curl -fsSk https://127.0.0.1:8443/health
curl -fsS https://example.com/admin/login -o /dev/null -w '%{http_code}\n'
echo | openssl s_client -connect 127.0.0.1:8443 -servername localhost 2>/dev/null | openssl x509 -noout -subject -enddate
```

- `./start.sh` падает на проверке Docker — запустите Docker и проверьте права
  пользователя (`docker info`).
- Сайт открылся без картинок — проверьте, что пути к изображениям есть в
  `content/content.json` и файлы лежат в `assets/` или `content/uploads/`.
- HTTPS не поднимается — проверьте, что в настройках включён `https_enabled`,
  выбран существующий `https_cert`, а в логах нет сообщения «Сертификат … не
  найден».
- Порт `8443` занят — задайте другой `LANDING_HTTPS_PORT` и `HTTPS_PORT`.
- `500` на сайте — проверьте валидность `content/content.json`
  (`python3 -m json.tool content/content.json`).
- `403` при сохранении — Origin не совпал с Host (доступ через другой домен или
  прокси без `proxy_set_header Host $host`).
- Вход не сохраняется — проверьте `SECRET_KEY`, системное время и заголовок
  `X-Forwarded-Proto` на прокси.
- Пустой сайт — все блоки могут быть выключены (`enabled: false`).

---

## Ограничения

- Один администратор (`admin`), без ролей и мультипользовательского режима.
- Нет версионирования контента, кроме последних 20 автобэкапов.
- Нет WYSIWYG: тексты редактируются как plain text / HTML.
- Автопродление TLS не настроено. Встроенный HTTPS использует сертификат из
  `content/certs/`; самоподписанный подходит для тестов и внутренних адресов,
  для публичного домена нужен сертификат УЦ.
- Нет автоматического редиректа HTTP → HTTPS: оба протокола работают
  одновременно, перенаправление настраивается на edge-nginx.
