#!/usr/bin/env python3
"""Local protocol fixture. It is NOT a 1C service and contains only teaching data."""
from __future__ import annotations

import argparse
import csv
from datetime import datetime, timezone
from decimal import Decimal, InvalidOperation, ROUND_HALF_UP
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import io
import json
from pathlib import Path
import re
import sqlite3
import struct
import threading
import time
import traceback
from urllib.parse import parse_qs, urlsplit
import uuid
import zlib


def uid():
    return str(uuid.uuid4())


def now():
    return datetime.now(timezone.utc).isoformat()


def decimal_text(value):
    return format(Decimal(value), "f")


class Rejected(Exception):
    def __init__(self, message, code="CONFLICT", status=409):
        self.message, self.code, self.status = message, code, status


def ean(index):
    stem = f"460{index:09d}"
    checksum = (10 - sum(int(c) * (1 if i % 2 == 0 else 3) for i, c in enumerate(stem)) % 10) % 10
    return stem + str(checksum)


class Fixture:
    def __init__(self, path: Path, size: int):
        path.parent.mkdir(parents=True, exist_ok=True)
        self.db = sqlite3.connect(path, check_same_thread=False)
        self.db.row_factory = sqlite3.Row
        self.lock = threading.RLock()
        self.db.executescript("""
            PRAGMA journal_mode=WAL;
            CREATE TABLE IF NOT EXISTS items(id TEXT PRIMARY KEY,seq INTEGER UNIQUE,name TEXT,unit TEXT,precision INTEGER,stock TEXT,price TEXT,version INTEGER,category INTEGER,barcode TEXT UNIQUE);
            CREATE TABLE IF NOT EXISTS session(id INTEGER PRIMARY KEY,cycle TEXT,day TEXT,closed INTEGER,active TEXT,last_report TEXT);
            CREATE TABLE IF NOT EXISTS entries(cycle TEXT,item_id TEXT,seq INTEGER,status INTEGER,reason TEXT,PRIMARY KEY(cycle,item_id));
            CREATE INDEX IF NOT EXISTS entry_order ON entries(cycle,status,seq);
            CREATE TABLE IF NOT EXISTS barcodes(code TEXT PRIMARY KEY,item_id TEXT);
            CREATE TABLE IF NOT EXISTS contexts(id TEXT PRIMARY KEY,body TEXT);
            CREATE TABLE IF NOT EXISTS validations(id TEXT PRIMARY KEY,context_id TEXT,item_id TEXT,code TEXT);
            CREATE TABLE IF NOT EXISTS counts(operation TEXT PRIMARY KEY,cycle TEXT,day TEXT,item_id TEXT,expected TEXT,actual TEXT,price TEXT,barcode TEXT,created TEXT);
            CREATE UNIQUE INDEX IF NOT EXISTS count_once ON counts(cycle,item_id);
            CREATE TABLE IF NOT EXISTS operations(id TEXT PRIMARY KEY,kind TEXT,body TEXT,result TEXT);
        """)
        with self.db:
            if not self.one("SELECT COUNT(*) FROM items")[0]:
                rows = []
                for i in range(size):
                    category = min(3, i // (size // 4))
                    rows.append((f"fixture-{i+1}", i+1, ["Антифриз", "Масло", "Смазка", "Фильтр"][category] + f" тестовый {i+1:05d}",
                                 ["л", "л", "кг", "шт."][category], 0 if category == 3 else 3,
                                 str(0 if i % 11 == 0 else 1 + i % 21), str(Decimal(100 + i % 100 * 15) + Decimal(".50")), 1, category, ean(i+1)))
                self.db.executemany("INSERT INTO items VALUES(?,?,?,?,?,?,?,?,?,?)", rows)
                self.db.execute("INSERT INTO barcodes SELECT barcode,id FROM items")
                self.create_cycle()

    def one(self, sql, params=()):
        return self.db.execute(sql, params).fetchone()

    def session(self):
        return self.one("SELECT * FROM session WHERE id=1")

    def create_cycle(self):
        cycle, day = uid(), uid()
        self.db.execute("INSERT INTO entries SELECT ?,id,seq,0,'' FROM items", (cycle,))
        old = self.one("SELECT last_report FROM session WHERE id=1")
        self.db.execute("INSERT OR REPLACE INTO session VALUES(1,?,?,0,'',?)", (cycle, day, old[0] if old else ""))

    def state(self):
        session = self.session()
        result = dict(protocol=1, environment="test", warehouse="Тестовый HTTP-склад", employee="Тестовый сотрудник",
                      cycleId=session["cycle"], dayId=session["day"], dayClosed=bool(session["closed"]), lastReportDayId=session["last_report"], restartSupported=True, manualCountSupported=True)
        result["total"] = self.one("SELECT COUNT(*) FROM items")[0]
        result["done"] = self.one("SELECT COUNT(*) FROM entries WHERE cycle=? AND status=1", (session["cycle"],))[0]
        result["deferredCount"] = self.one("SELECT COUNT(*) FROM entries WHERE cycle=? AND status=2", (session["cycle"],))[0]
        result["dayCount"] = self.one("SELECT COUNT(*) FROM counts WHERE day=?", (session["day"],))[0]
        result["current"] = None
        if session["closed"]:
            return result
        item = None
        if session["active"]:
            item = self.one("SELECT i.* FROM items i JOIN entries e ON e.item_id=i.id WHERE e.cycle=? AND e.item_id=? AND e.status<>1", (session["cycle"], session["active"]))
        if item is None:
            item = self.one("SELECT i.* FROM entries e JOIN items i ON i.id=e.item_id WHERE e.cycle=? AND e.status=0 ORDER BY e.seq LIMIT 1", (session["cycle"],))
        if item is not None:
            self.db.execute("UPDATE session SET active=? WHERE id=1", (item["id"],))
            context = dict(id=uid(), cycle=session["cycle"], day=session["day"], itemId=item["id"],
                           expected=item["stock"], version=item["version"], created=time.time())
            self.db.execute("INSERT INTO contexts VALUES(?,?)", (context["id"], json.dumps(context)))
            result["current"] = dict(id=item["id"], name=item["name"], article=f"HTTP-{item['seq']:05d}", unit=item["unit"],
                                     precision=item["precision"], expected=item["stock"], retailPrice=item["price"], version=item["version"],
                                     photoKey=f"category-{item['category']}", photoRevision="1", seq=item["seq"],
                                     contextId=context["id"], observedAt=now(), demoBarcode=item["barcode"])
        return result

    def context(self, context_id, refresh=False):
        row = self.one("SELECT body FROM contexts WHERE id=?", (context_id,))
        if row is None:
            raise Rejected("Контекст не найден. Откройте товар заново")
        context = json.loads(row[0]); session = self.session()
        item = self.one("SELECT * FROM items WHERE id=?", (context["itemId"],))
        entry = self.one("SELECT status FROM entries WHERE cycle=? AND item_id=?", (session["cycle"], item["id"]))
        if session["closed"] or context["cycle"] != session["cycle"] or context["day"] != session["day"]:
            raise Rejected("Дневная часть изменилась")
        if refresh:
            if session["active"] != item["id"]:
                raise Rejected("Позиция изменилась. Откройте товар заново")
            context.update(expected=item["stock"], version=item["version"], created=time.time())
            self.db.execute("UPDATE contexts SET body=? WHERE id=?", (json.dumps(context), context_id))
        if item["version"] != context["version"] or time.time() - context["created"] > 1800:
            raise Rejected("Учетный контекст изменился. Нужен повторный пересчет")
        if entry is None or entry[0] == 1:
            raise Rejected("Позиция уже пересчитана")
        return context, item

    def scan(self, body):
        if body.get("withoutBarcode") is True:
            context, item = self.context(body["contextId"], refresh=True)
            validation = uid()
            self.db.execute("DELETE FROM validations WHERE context_id=?", (context["id"],))
            self.db.execute("INSERT INTO validations VALUES(?,?,?,?)", (validation, context["id"], item["id"], ""))
            return dict(status="match", validationId=validation, barcode="", verificationMethod="manual", expected=context["expected"], observedAt=now())
        context, item = self.context(body["contextId"]); code = body["barcode"].strip()
        if not code or len(code) > 128 or any(ord(c) < 32 for c in code):
            raise Rejected("Некорректный штрихкод", "BARCODE", 400)
        owner = self.one("SELECT item_id FROM barcodes WHERE code=?", (code,))
        if owner is None:
            if not body.get("bindUnknown"):
                return dict(status="unknown", barcode=code)
            self.db.execute("INSERT INTO barcodes VALUES(?,?)", (code, item["id"])); owner = (item["id"],)
        if owner[0] != item["id"]:
            return dict(status="mismatch", otherName=self.one("SELECT name FROM items WHERE id=?", (owner[0],))[0])
        validation = uid()
        self.db.execute("INSERT INTO validations VALUES(?,?,?,?)", (validation, context["id"], item["id"], code))
        return dict(status="match", validationId=validation, barcode=code)

    def operation(self, kind, body):
        operation = body.get("operationId", "")
        if not operation:
            raise Rejected("Нет идентификатора операции", "REQUEST", 400)
        canonical = json.dumps(body, sort_keys=True, ensure_ascii=False)
        previous = self.one("SELECT kind,body,result FROM operations WHERE id=?", (operation,))
        if previous:
            if previous["kind"] != kind or previous["body"] != canonical:
                raise Rejected("Идентификатор относится к другим данным", "IDEMPOTENCY", 409)
            result = json.loads(previous["result"]); result["duplicate"] = True
        else:
            result = self.perform(kind, body)
            self.db.execute("INSERT INTO operations VALUES(?,?,?,?)", (operation, kind, canonical, json.dumps(result)))
        result["state"] = self.state()
        return result

    def perform(self, kind, body):
        session = self.session()
        if kind == "save":
            context, item = self.context(body["contextId"])
            validation = self.one("SELECT * FROM validations WHERE id=? AND context_id=? AND item_id=?", (body["validationId"], context["id"], item["id"]))
            if validation is None:
                raise Rejected("Сначала подтвердите текущий товар: штрихкодом или без него", "SCAN_REQUIRED", 400)
            raw = body["quantity"]
            if not isinstance(raw, str) or not re.fullmatch(r"[0-9]{1,12}(?:\.[0-9]{1,6})?", raw):
                raise Rejected("Некорректное количество", "QUANTITY", 400)
            actual = Decimal(raw)
            if max(0, -actual.normalize().as_tuple().exponent) > item["precision"]:
                raise Rejected("Недопустимая дробная часть", "QUANTITY", 400)
            self.db.execute("INSERT INTO counts VALUES(?,?,?,?,?,?,?,?,?)",
                            (body["operationId"], session["cycle"], session["day"], item["id"], context["expected"], str(actual), item["price"], validation["code"], now()))
            self.db.execute("UPDATE entries SET status=1,reason='' WHERE cycle=? AND item_id=?", (session["cycle"], item["id"]))
            self.db.execute("UPDATE session SET active='' WHERE id=1")
            return dict(saved=True, itemId=item["id"])
        if kind == "defer":
            context, item = self.context(body["contextId"])
            self.db.execute("UPDATE entries SET status=2,reason=? WHERE cycle=? AND item_id=?", (body.get("reason", "Проверка"), session["cycle"], item["id"]))
            self.db.execute("UPDATE session SET active='' WHERE id=1")
            return dict(deferred=True)
        if kind == "close-day":
            if body["dayId"] != session["day"]:
                raise Rejected("Дневная часть изменилась")
            if not session["closed"]:
                for count in self.db.execute("SELECT c.*,i.stock FROM counts c JOIN items i ON i.id=c.item_id WHERE c.day=?", (session["day"],)).fetchall():
                    updated = Decimal(count["stock"]) + Decimal(count["actual"]) - Decimal(count["expected"])
                    if updated < 0:
                        raise Rejected("Получается отрицательный остаток")
                    self.db.execute("UPDATE items SET stock=?,version=version+1 WHERE id=?", (str(updated), count["item_id"]))
                self.db.execute("UPDATE session SET closed=1,last_report=day WHERE id=1")
            return dict(closedDayId=session["day"], mode="test", documents=[])
        if kind == "continue-day":
            if body.get("dayId") != session["day"]:
                raise Rejected("Дневная часть изменилась")
            if session["closed"]:
                self.db.execute("UPDATE session SET day=?,closed=0 WHERE id=1", (uid(),))
            return dict(continued=True)
        if kind == "new-cycle":
            if body.get("cycleId") != session["cycle"]:
                raise Rejected("Круг ревизии изменился")
            restart = body.get("restart") is True
            if restart and body.get("dayId") != session["day"]:
                raise Rejected("Дневная часть изменилась")
            remaining = self.one("SELECT COUNT(*) FROM entries WHERE cycle=? AND status<>1", (session["cycle"],))[0]
            if not restart and (remaining or not session["closed"]):
                raise Rejected("Остались непроверенные позиции или незавершенный день")
            self.create_cycle()
            return dict(newCycle=True, restarted=restart)
        raise Rejected("Неизвестная операция", "REQUEST", 400)

    def get(self, path, query):
        if path == "/v1/info":
            return dict(protocol=1, environment="test", description="Локальный учебный сервер, не 1С")
        if path == "/v1/state":
            return self.state()
        if path == "/v1/catalog":
            after = int(query.get("after", [0])[0]); limit = min(50, max(1, int(query.get("limit", [50])[0])))
            return dict(items=[dict(id=r["id"], name=r["name"], seq=r["seq"], photoKey=f"category-{r['category']}", photoRevision="1")
                               for r in self.db.execute("SELECT * FROM items WHERE seq>? ORDER BY seq LIMIT ?", (after, limit))])
        if path == "/v1/deferred":
            after = int(query.get("after", [0])[0])
            rows = self.db.execute("SELECT i.id,i.name,e.seq,e.reason FROM entries e JOIN items i ON i.id=e.item_id WHERE e.cycle=? AND e.status=2 AND e.seq>? ORDER BY e.seq LIMIT 51", (self.session()["cycle"], after)).fetchall()
            return dict(items=[dict(r) for r in rows[:50]], nextAfter=rows[49]["seq"] if len(rows) > 50 else 0)
        raise Rejected("Адрес не найден", "NOT_FOUND", 404)

    def report(self, day):
        out = io.StringIO(); out.write("\uFEFFТЕСТОВЫЙ СЕРВИС. Данные 1С не изменялись\r\n")
        writer = csv.writer(out, delimiter=";"); writer.writerow(["Дата", "Товар", "Ед.", "По учету", "Факт", "Разница", "Цена", "Недостача", "Излишки", "Примечание"])
        loss_total = surplus_total = Decimal(0)
        for row in self.db.execute("SELECT c.*,i.name,i.unit FROM counts c JOIN items i ON i.id=c.item_id WHERE c.day=? ORDER BY c.created", (day,)):
            difference = Decimal(row["actual"]) - Decimal(row["expected"])
            if difference == 0:
                continue
            price = Decimal(row["price"])
            loss = (max(-difference, Decimal(0)) * price).quantize(Decimal(".01"), rounding=ROUND_HALF_UP)
            surplus = (max(difference, Decimal(0)) * price).quantize(Decimal(".01"), rounding=ROUND_HALF_UP)
            writer.writerow([row["created"], row["name"], row["unit"], row["expected"], row["actual"], str(difference), str(price), str(loss), str(surplus), "Без штрихкода: товар подтверждён вручную" if not row["barcode"] else ""])
            loss_total += loss; surplus_total += surplus
        writer.writerow(["Недостача", str(loss_total)]); writer.writerow(["Излишки", str(surplus_total)])
        writer.writerow(["Сальдо", str(surplus_total-loss_total)])
        return out.getvalue().encode("utf-8")


def photo():
    width = height = 240
    raw = b"".join(b"\0" + b"".join(bytes((42, 134, 112) if 70 < x < 170 and 40 < y < 210 else (235, 245, 240)) for x in range(width)) for y in range(height))
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xffffffff)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b"")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bind", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--size", type=int, choices=(10000, 20000), default=10000)
    parser.add_argument("--database", type=Path, default=Path(__file__).resolve().parents[1] / "local/mock-server.db")
    parser.add_argument("--drop-first-save-response", action="store_true", help="Проверить потерю ответа уже после сохранения")
    args = parser.parse_args()
    fixture = Fixture(args.database, args.size); image = photo(); drop = [args.drop_first_save_response]

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, fmt, *values):
            if values and str(values[1] if len(values) > 1 else "").startswith(("4", "5")):
                super().log_message(fmt, *values)
        def send(self, status, value, content_type="application/json; charset=utf-8"):
            data = value if isinstance(value, bytes) else json.dumps(value, ensure_ascii=False).encode("utf-8")
            self.send_response(status); self.send_header("Content-Type", content_type); self.send_header("Content-Length", str(len(data)))
            self.end_headers(); self.wfile.write(data)
        def do_GET(self):
            self.handle_request(False)
        def do_POST(self):
            self.handle_request(True)
        def handle_request(self, post):
            url = urlsplit(self.path)
            try:
                with fixture.lock, fixture.db:
                    if not post:
                        if re.fullmatch(r"/v1/photos/category-[0-3]", url.path):
                            value, mime = image, "image/png"
                        elif url.path.startswith("/v1/reports/") and url.path.endswith(".csv"):
                            value, mime = fixture.report(url.path.rsplit("/", 1)[1][:-4]), "text/csv; charset=utf-8"
                        else:
                            value, mime = fixture.get(url.path, parse_qs(url.query)), "application/json; charset=utf-8"
                    else:
                        size = int(self.headers.get("Content-Length", 0))
                        if size <= 0 or size > 16384:
                            raise Rejected("Неверный размер запроса", "REQUEST", 400)
                        body = json.loads(self.rfile.read(size).decode("utf-8")); mime = "application/json; charset=utf-8"
                        if url.path == "/v1/open":
                            entry = fixture.one("SELECT status FROM entries WHERE cycle=? AND item_id=?", (fixture.session()["cycle"], body["itemId"]))
                            if entry is None or entry[0] == 1 or fixture.session()["closed"]:
                                raise Rejected("Позиция недоступна")
                            fixture.db.execute("UPDATE session SET active=? WHERE id=1", (body["itemId"],)); value = fixture.state()
                        elif url.path == "/v1/scan":
                            value = fixture.scan(body)
                        elif url.path.startswith("/v1/operations/"):
                            value = fixture.operation(url.path.rsplit("/", 1)[1], body)
                        else:
                            raise Rejected("Адрес не найден", "NOT_FOUND", 404)
                if drop[0] and url.path == "/v1/operations/save":
                    drop[0] = False; self.close_connection = True; return
                self.send(200, value, mime)
            except Rejected as error:
                self.send(error.status, dict(code=error.code, message=error.message))
            except (ValueError, KeyError, TypeError, InvalidOperation) as error:
                self.send(400, dict(code="REQUEST", message="Неверные данные запроса: " + str(error)))
            except Exception:
                traceback.print_exc()
                self.send(500, dict(code="INTERNAL", message="Ошибка учебного сервера"))

    server = ThreadingHTTPServer((args.bind, args.port), Handler)
    print(f"Учебный сервер (НЕ 1С): http://{args.bind}:{args.port}; каталог {args.size}", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("Учебный сервер остановлен.", flush=True)
    finally:
        server.server_close(); fixture.db.close()


if __name__ == "__main__":
    main()
