"""Запуск сайта одновременно по HTTP и HTTPS.

HTTP-сервер работает всегда. HTTPS поднимается вторым процессом Uvicorn,
если в настройках CMS включён HTTPS и выбран существующий сертификат.
Настройки и файлы сертификата перечитываются на лету: после сохранения
в админке или замены файлов сертификат перезагружается без рестарта.
"""

import json
import logging
import os
import signal
import threading
from pathlib import Path

import uvicorn

from app import app

DATA_DIR = Path(os.environ.get("DATA_DIR", "/data"))
CONTENT_FILE = DATA_DIR / "content.json"
CERT_DIR = DATA_DIR / "certs"
HTTP_PORT = int(os.environ.get("HTTP_PORT", "8000"))
HTTPS_PORT = int(os.environ.get("HTTPS_PORT", "8443"))
POLL_INTERVAL = float(os.environ.get("HTTPS_POLL_INTERVAL", "2"))

log = logging.getLogger("landing")


def read_https_config() -> dict[str, object] | None:
    try:
        with CONTENT_FILE.open(encoding="utf-8") as fh:
            settings = json.load(fh).get("settings", {}) or {}
    except (OSError, json.JSONDecodeError) as exc:
        log.warning("Не удалось прочитать настройки HTTPS: %s", exc)
        return None
    if not settings.get("https_enabled"):
        return None
    name = str(settings.get("https_cert") or "").strip()
    if not name or "/" in name or name in {".", ".."}:
        return None
    base = CERT_DIR / name
    certfile = base / "fullchain.pem"
    keyfile = base / "privkey.pem"
    if not certfile.is_file() or not keyfile.is_file():
        log.warning("Сертификат %s не найден или неполный", name)
        return None
    return {
        "name": name,
        "certfile": str(certfile),
        "keyfile": str(keyfile),
        "stamp": max(certfile.stat().st_mtime_ns, keyfile.stat().st_mtime_ns),
    }


class HttpsManager(threading.Thread):
    def __init__(self) -> None:
        super().__init__(daemon=True, name="https-manager")
        self.stop_event = threading.Event()
        self._server: uvicorn.Server | None = None
        self._thread: threading.Thread | None = None
        self._current: tuple[str, int] | None = None

    def _stop(self) -> None:
        if self._server is not None:
            log.info("Останавливаю HTTPS")
            self._server.should_exit = True
            if self._thread is not None:
                self._thread.join(timeout=10)
        self._server = None
        self._thread = None
        self._current = None

    def _start(self, config: dict[str, object]) -> None:
        log.info("Запускаю HTTPS на 0.0.0.0:%s с сертификатом %s", HTTPS_PORT, config["name"])
        server = uvicorn.Server(uvicorn.Config(
            app,
            host="0.0.0.0",
            port=HTTPS_PORT,
            proxy_headers=True,
            forwarded_allow_ips="*",
            ssl_certfile=str(config["certfile"]),
            ssl_keyfile=str(config["keyfile"]),
        ))
        thread = threading.Thread(target=server.run, daemon=True, name="https")
        thread.start()
        self._server = server
        self._thread = thread
        self._current = (str(config["name"]), int(config["stamp"]))

    def run(self) -> None:
        while not self.stop_event.is_set():
            config = read_https_config()
            desired = (str(config["name"]), int(config["stamp"])) if config else None
            if self._thread is not None and not self._thread.is_alive():
                log.error("HTTPS-сервер остановился; жду изменения настроек или сертификата")
                self._server = None
                self._thread = None
                self._current = desired
            if desired != self._current:
                self._stop()
                if config is not None:
                    self._start(config)
            self.stop_event.wait(POLL_INTERVAL)
        self._stop()


def main() -> None:
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s")

    manager = HttpsManager()
    manager.start()

    stop = threading.Event()

    def handle_signal(signum, _frame):
        log.info("Получен сигнал %s, завершаю работу", signum)
        stop.set()

    signal.signal(signal.SIGTERM, handle_signal)
    signal.signal(signal.SIGINT, handle_signal)

    http_server = uvicorn.Server(uvicorn.Config(
        app,
        host="0.0.0.0",
        port=HTTP_PORT,
        proxy_headers=True,
        forwarded_allow_ips="*",
    ))
    http_thread = threading.Thread(target=http_server.run, daemon=True, name="http")
    log.info("Запускаю HTTP на 0.0.0.0:%s", HTTP_PORT)
    http_thread.start()

    while not stop.wait(1):
        if not http_thread.is_alive():
            break

    http_server.should_exit = True
    manager.stop_event.set()
    http_thread.join(timeout=10)
    manager.join(timeout=15)


if __name__ == "__main__":
    main()
