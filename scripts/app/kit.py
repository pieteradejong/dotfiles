"""kit.py — what every page of the control room shares (D125): the page shell, the nav, the local
server with its guards, and the always-on token. A module, not a command.

Imports nothing from the other modules here, so every one of them may import it:

  kit ← status ← dashboard ← daily ← flows ← agents ← web ← control-room.py     (one way only)
  kit ← notes-app.py                                                              (its own app)

  shell()       one HTML document: head, title, the nav, a tab's own CSS, body and script
  nav(), TABS   the tabs, the same on every page
  App           the request handler: token, Host allowlist, headers; a subclass adds route()
  LocalServer   ThreadingHTTPServer on 127.0.0.1 without the reverse lookup
  load_token()  the token file of an always-on app (D81)

Local and read-only by construction (docs/policy/secure-development.md):
  - the server binds 127.0.0.1 only; no POST, no handler writes anything;
  - every request needs the token: given once in the URL that is opened, then an HttpOnly
    SameSite=Strict cookie (named by cfg["cookie"]). A missing or wrong token is 403;
  - a Host header other than 127.0.0.1:<port> or localhost:<port> is 403 (DNS rebinding);
  - CSP default-src 'none': a page loads nothing from anywhere, inline style and script only.
"""

import hmac
import html
import os
import re
import secrets
import socketserver
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

CSP = ("default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; img-src data:; "
       "form-action 'none'; frame-ancestors 'none'; base-uri 'none'")
TOKEN_MIN = 32  # secrets.token_urlsafe(24) is 32 characters


def esc(s):
    return html.escape(str(s), quote=True)


def ago(seconds):
    """How long ago, short: "just now", "5 min ago", "3 h ago", "2 d ago", "2 w ago", "3 mo ago", "2 y ago".
    One wording for every tab (D131); "" for None."""
    if seconds is None:
        return ""
    s = int(seconds)
    if s < 60:
        return "just now"
    for limit, size, unit in ((3600, 60, "min"), (86400, 3600, "h"), (14 * 86400, 86400, "d"), (60 * 86400, 7 * 86400, "w"),
                              (730 * 86400, 30 * 86400, "mo")):
        if s < limit:
            return f"{s // size} {unit} ago"
    return f"{s // (365 * 86400)} y ago"


def soft(escaped):
    """Escaped text whose long tokens (labels, paths) may wrap after . / @ _ -, never mid-word."""
    return re.sub(r"[^\s<>]{20,}", lambda m: re.sub(r"([./@_-])", r"\1<wbr>", m.group(0)), escaped)


# --- the nav and the page shell, shared by every tab (D100, D125) -------------------------------

TABS = (("home", "/", "🏠 Home"), ("agents", "/agents", "🤖 Agents"), ("launchd", "/launchd", "🕒 Launchd"),
        ("models", "/models", "🧠 Models"),
        ("maintenance", "/maintenance", "🧰 Maintenance"), ("audit", "/dashboard", "📊 Audit"),
        ("flows", "/flows", "🔀 Flows"), ("templates", "/templates", "🧩 Templates"))
NAV_CSS = """
nav.hub{position:static;display:flex;gap:4px;overflow-x:auto;-webkit-overflow-scrolling:touch;padding:4px 10px;
 background:#1c1c1a;border:0;margin:0;scrollbar-width:none}
nav.hub::-webkit-scrollbar{display:none}
nav.hub a{flex:0 0 auto;display:flex;align-items:center;min-height:44px;padding:0 12px;border-radius:8px;
 color:#ecece8;text-decoration:none;font:600 15px/1 -apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif;white-space:nowrap}
nav.hub a:hover{background:#3a3a36;text-decoration:none}
nav.hub a[aria-current=page]{background:#ecece8;color:#1c1c1a}
nav.sub{position:static}
body{padding:env(safe-area-inset-top) env(safe-area-inset-right) env(safe-area-inset-bottom) env(safe-area-inset-left)}
"""


def nav(active=""):
    links = "".join(f'<a href="{href}"{" aria-current=page" if key == active else ""}>{text}</a>'
                    for key, href, text in TABS)
    return f'<nav class="hub" aria-label="Control room">{links}</nav>'


def shell(title, active, body, css="", js="", refresh=0, app="Control room", with_nav=True):
    """One HTML document. `body` is trusted HTML the caller built (escaped where it holds data);
    `css` and `js` are the tab's own. `active` is the key of the tab to mark in the nav."""
    meta = f'<meta http-equiv="refresh" content="{int(refresh)}">' if refresh else ""
    script = f"<script>{js}</script>" if js else ""
    return ('<!doctype html>\n<html lang="en"><head><meta charset="utf-8">'
            '<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">'
            f'<meta name="referrer" content="no-referrer">{meta}\n'
            f"<title>{esc(title)} · {esc(app)}</title><style>{css}{NAV_CSS if with_nav else ''}</style></head>"
            f"<body>{nav(active) if with_nav else ''}{body}{script}</body></html>\n")


# --- the token of an always-on app (D81) -------------------------------------------------------

def load_token(path):
    """The always-on token (D81): read from `path`, or created there once at mode 600 (folder 700).
    Refused if group- or world-accessible or too short; the error says why. Returns (token, error)."""
    path = path.expanduser()
    if not path.exists():
        path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        token = secrets.token_urlsafe(24)
        try:
            fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        except FileExistsError:  # another start won the race; read theirs
            return load_token(path)
        with os.fdopen(fd, "w") as f:
            f.write(token + "\n")
        return token, None
    if path.is_symlink() or not path.is_file():
        return None, f"{path} is not a regular file"
    if path.stat().st_mode & 0o077:
        return None, f"{path} is readable by others (mode {path.stat().st_mode & 0o777:o}); chmod 600 it"
    token = path.read_text(encoding="utf-8").strip()
    if len(token) < TOKEN_MIN or not re.fullmatch(r"[A-Za-z0-9_-]+", token):
        return None, f"{path} does not hold a token; delete it and a new one is made"
    return token, None


# --- server -----------------------------------------------------------------------------------

class LocalServer(ThreadingHTTPServer):
    """ThreadingHTTPServer without the reverse lookup of its own address. HTTPServer.server_bind
    calls socket.getfqdn(host) on every start; for 127.0.0.1 that answer is never used here, and
    on a machine with a slow resolver (a CI runner) it costs seconds per start (D123)."""

    def server_bind(self):
        socketserver.TCPServer.server_bind(self)
        self.server_name, self.server_port = self.server_address[:2]


class App(BaseHTTPRequestHandler):
    """The guards and the headers, once. A subclass gives route(path, query): it answers with
    self.send(...) and returns True, or returns None for a path it does not serve (404 here).
    self.server.cfg holds "token", "hosts", and optionally "cookie", "csp", "cookie_days" (how long
    the browser keeps the cookie; without it, until the browser quits) and "forbidden" (what the
    403 page says after "forbidden": how to get in, never the token)."""
    server_version = "local"  # a subclass names its app
    sys_version = ""
    errors = (OSError, ValueError, KeyError)  # what a route may raise: answered with a bare 500

    def log_message(self, fmt, *args):
        if os.environ.get("MAINTENANCE_APP_LOG"):
            super().log_message(fmt, *args)

    def send(self, code, body, ctype="text/html; charset=utf-8", extra=()):
        data = body.encode() if isinstance(body, str) else body
        self.send_response(code)
        for k, v in (("Content-Type", ctype), ("Content-Length", str(len(data))),
                     ("Content-Security-Policy", self.server.cfg.get("csp", CSP)), ("X-Content-Type-Options", "nosniff"),
                     ("Referrer-Policy", "no-referrer"), ("Cache-Control", "no-store"), *extra):
            self.send_header(k, v)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(data)
        return True

    def authorised(self, query):
        cfg = self.server.cfg
        if self.headers.get("Host", "") not in cfg["hosts"]:
            return False
        # The cookie name is per app: cookies ignore the port, so two apps on 127.0.0.1 would share "ma".
        cookie = re.search(rf"(?:^|;\s*){cfg.get('cookie', 'ma')}=([A-Za-z0-9_\-]+)", self.headers.get("Cookie", ""))
        given = (query.get("t") or [""])[0] or (cookie.group(1) if cookie else "")
        return hmac.compare_digest(given.encode(), cfg["token"].encode())

    def route(self, path, query):  # the subclass gives it
        return None

    def do_HEAD(self):
        self.do_GET()

    def do_GET(self):
        url = urlsplit(self.path)
        query = parse_qs(url.query)
        if not self.authorised(query):
            return self.send(403, "forbidden\n" + self.server.cfg.get("forbidden", ""), "text/plain; charset=utf-8")
        cfg, path = self.server.cfg, url.path
        if "t" in query:  # take the token out of the address bar, keep it in a cookie
            cookie = f"{cfg.get('cookie', 'ma')}={cfg['token']}; HttpOnly; SameSite=Strict; Path=/"
            if cfg.get("cookie_days"):
                cookie += f"; Max-Age={int(cfg['cookie_days']) * 86400}"
            return self.send(303, "", extra=(("Location", path or "/"), ("Set-Cookie", cookie)))
        try:
            if self.route(path, query):
                return None
        except self.errors as e:
            return self.send(500, f"error: {esc(type(e).__name__)}\n", "text/plain; charset=utf-8")
        return self.send(404, "not found\n", "text/plain; charset=utf-8")
