"""Web side of pages: the access request form, the welcome mail and the static page.

pages-web request <port> <request folder> <taken names> <most open requests> <language>
pages-web welcome <request folder> <taken names> <settings.json>
pages-web site <template> <settings.json> <out folder>

Texts come from one JSON file per language in PAGES_LOCALES (default: locales next to
this file). Missing texts fall back to the default language, then to English.
"""

import base64
import html
import json
import os
import re
import smtplib
import struct
import sys
import time
from email.message import EmailMessage
from email.utils import formataddr, make_msgid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs

LOCALE_DIR = os.environ.get("PAGES_LOCALES") or os.path.join(os.path.dirname(os.path.abspath(__file__)), "locales")
LOCALES = {}
for _file in sorted(os.listdir(LOCALE_DIR)):
    if _file.endswith(".json"):
        with open(os.path.join(LOCALE_DIR, _file), encoding="utf-8") as _f:
            LOCALES[_file[: -len(".json")]] = json.load(_f)
DEFAULT = "en"

PLACEHOLDER = re.compile(r"\{(\w+)\}")
TEXT = re.compile(r"\{\{([\w.]+)\}\}")

NAME = re.compile(r"[a-z][a-z0-9]{1,19}")
COMMENT = re.compile(r"[A-Za-z0-9@._+-]{1,64}")
EMAIL = re.compile(r"[A-Za-z0-9._%+-]{1,64}@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+")
MAX_BODY = 8192
MAX_MESSAGE = 500


def language(lang):
    return lang if lang in LOCALES else DEFAULT


def fill(text, values):
    return PLACEHOLDER.sub(lambda m: str(values[m[1]]) if m[1] in values else m[0], text)


def t(locale, key, **values):
    for code in (locale, DEFAULT, "en"):
        text = LOCALES.get(code, {}).get(key)
        if text is not None:
            return fill(text, values)
    raise KeyError(key)


def taken(path):
    try:
        with open(path) as f:
            return {line.strip() for line in f if line.strip()}
    except FileNotFoundError:
        return set()


def ed25519_key(text):
    parts = text.strip().split()
    if len(parts) not in (2, 3) or parts[0] != "ssh-ed25519":
        return None
    try:
        blob = base64.b64decode(parts[1], validate=True)
    except ValueError:
        return None
    if len(blob) != 4 + 11 + 4 + 32:
        return None
    (type_len,) = struct.unpack(">I", blob[:4])
    (key_len,) = struct.unpack(">I", blob[15:19])
    if type_len != 11 or blob[4:15] != b"ssh-ed25519" or key_len != 32:
        return None
    key = "ssh-ed25519 " + base64.b64encode(blob).decode()
    if len(parts) == 3 and COMMENT.fullmatch(parts[2]):
        key += " " + parts[2]
    return key


def printable(text):
    return "".join(c for c in text if c in "\n" or (c.isprintable() and not 0x80 <= ord(c) <= 0x9F))


ANSWER = """<!doctype html>
<html lang="{lang}">
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{title}</title>
<style>
  body {{ font: 16px/1.5 system-ui, sans-serif; max-width: 36rem; margin: 3rem auto; padding: 0 1rem; color: #1d1d1f; background: #fff; }}
  @media (prefers-color-scheme: dark) {{ body {{ color: #e8e8ea; background: #161618; }} a {{ color: #8ab4ff; }} }}
</style>
<h1>{title}</h1>
<p>{text}</p>
<p><a href="/{lang}/">{back}</a></p>
"""


def request(port, folder, taken_file, max_open):
    class Handler(BaseHTTPRequestHandler):
        server_version = "pages-request"
        sys_version = ""

        def answer(self, lang, status, title, text, **values):
            body = ANSWER.format(
                lang=lang,
                title=html.escape(t(lang, title)),
                text=html.escape(t(lang, text, **values)),
                back=html.escape(t(lang, "request.back")),
            ).encode()
            self.send_response(status)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(body)

        def do_POST(self):
            lang = DEFAULT
            if self.path != "/request":
                return self.answer(lang, 404, "request.notfound.title", "request.notfound")
            try:
                length = int(self.headers.get("Content-Length", ""))
            except ValueError:
                return self.answer(lang, 411, "request.error.title", "request.nolength")
            if not 0 < length <= MAX_BODY:
                return self.answer(lang, 413, "request.toolarge.title", "request.toolarge")
            try:
                form = parse_qs(self.rfile.read(length).decode(), max_num_fields=10)
            except (UnicodeDecodeError, ValueError):
                return self.answer(lang, 400, "request.error.title", "request.unreadable")

            def field(name):
                values = form.get(name, [""])
                return values[0] if len(values) == 1 else ""

            lang = language(field("lang"))
            name = field("name").strip()
            key = ed25519_key(field("key"))
            email = field("email").strip()
            message = printable(field("message").strip())[:MAX_MESSAGE]

            if not NAME.fullmatch(name):
                return self.answer(lang, 400, "request.name.title", "request.name")
            if key is None:
                return self.answer(lang, 400, "request.key.title", "request.key")
            if len(email) > 254 or not EMAIL.fullmatch(email):
                return self.answer(lang, 400, "request.email.title", "request.email")
            if name in taken(taken_file) or os.path.exists(os.path.join(folder, name + ".approved")):
                return self.answer(lang, 409, "request.taken.title", "request.taken", name=name)

            pending = [f for f in os.listdir(folder) if f.endswith(".json")]
            if len(pending) >= max_open:
                return self.answer(lang, 503, "request.busy.title", "request.busy")

            entry = {
                "name": name,
                "key": key,
                "email": email,
                "message": message,
                "anubis": field("anubis") == "1",
                "lang": lang,
                "time": int(time.time()),
            }
            path = os.path.join(folder, name + ".json")
            try:
                fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o660)
            except FileExistsError:
                return self.answer(lang, 409, "request.pending.title", "request.pending", name=name)
            with os.fdopen(fd, "w") as f:
                json.dump(entry, f)
            return self.answer(lang, 200, "request.sent.title", "request.sent", name=name)

        def do_GET(self):
            self.answer(DEFAULT, 405, "request.error.title", "request.useform")

        def log_message(self, format, *args):
            sys.stderr.write("%s\n" % (format % args))

    ThreadingHTTPServer(("127.0.0.1", port), Handler).serve_forever()


def mail(settings, entry):
    name = entry["name"]
    lang = language(entry.get("lang", ""))
    msg = EmailMessage()
    msg["Subject"] = t(lang, "mail.subject", domain=settings["domain"])
    msg["From"] = formataddr((settings.get("fromName") or "porch-pages", settings["from"]))
    msg["To"] = entry["email"]
    msg["Reply-To"] = settings["replyTo"]
    msg["Message-ID"] = make_msgid(domain=settings["from"].split("@")[1])
    msg.set_content(t(
        lang,
        "mail.body",
        name=name,
        lang=lang,
        domain=settings["domain"],
        port=settings["port"],
        fingerprint=settings["fingerprint"],
        version=settings["version"],
        quota=settings["quota"].get(name, settings["defaultQuota"]),
        anubis=t(lang, "mail.anubis") if entry.get("anubis") else "",
    ))
    return msg


def due(folder, taken_file):
    names = taken(taken_file)
    found = []
    for file in sorted(os.listdir(folder)):
        if not file.endswith(".approved"):
            continue
        name = file[: -len(".approved")]
        if name not in names:
            continue
        path = os.path.join(folder, file)
        with open(path) as f:
            entry = json.load(f)
        if entry.get("name") != name or not entry.get("email"):
            print(f"{file}: no usable address, deleted without mail", file=sys.stderr)
            os.remove(path)
            continue
        found.append((path, entry))
    return found


def welcome(folder, taken_file, settings):
    pending = due(folder, taken_file)
    if not pending:
        return 0
    failed = False
    with smtplib.SMTP(settings["smtpHost"], settings["smtpPort"], timeout=30) as smtp:
        smtp.starttls()
        smtp.login(settings["smtpUser"], os.environ["SMTP_PASSWORD"])
        for path, entry in pending:
            try:
                smtp.send_message(mail(settings, entry))
            except smtplib.SMTPException as e:
                print(f"{entry['name']}: not sent, kept for the next run: {e}", file=sys.stderr)
                failed = True
                continue
            os.remove(path)
            print(f"{entry['name']}: mailed and deleted")
    return 1 if failed else 0


def site(template, settings, out):
    values = {k: html.escape(str(v)) for k, v in settings.items() if k != "language"}
    for lang in LOCALES:
        links = " ".join(
            f'<a href="/{code}/" lang="{code}">{html.escape(LOCALES[code].get("language", code))}</a>'
            for code in LOCALES
            if code != lang
        )
        page_values = dict(values, lang=lang, languages=f'<nav class="languages">{links}</nav>' if links else "")
        page = TEXT.sub(lambda m: t(lang, m[1], **page_values), template)
        page = fill(page, page_values)
        pages = [os.path.join(out, lang)]
        if lang == DEFAULT:
            pages.append(out)
        for folder in pages:
            os.makedirs(folder, exist_ok=True)
            with open(os.path.join(folder, "index.html"), "w", encoding="utf-8") as f:
                f.write(page)
    return 0


def load(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def main(args):
    global DEFAULT
    if args[:1] == ["request"] and len(args) == 6:
        DEFAULT = language(args[5])
        request(int(args[1]), args[2], args[3], int(args[4]))
        return 0
    if args[:1] == ["welcome"] and len(args) == 4:
        settings = load(args[3])
        DEFAULT = language(settings.get("language", "en"))
        return welcome(args[1], args[2], settings)
    if args[:1] == ["site"] and len(args) == 4:
        settings = load(args[2])
        DEFAULT = language(settings.get("language", "en"))
        with open(args[1], encoding="utf-8") as f:
            return site(f.read(), settings, args[3])
    print(__doc__.strip(), file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
