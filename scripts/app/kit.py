"""kit.py — what every page of the control room shares (D125): the page shell, the nav, the local
server with its guards, and the always-on token. A module, not a command.

Imports nothing from the other modules here, so every one of them may import it:

  kit ← status ← dashboard ← daily ← flows ← agents ← web ← control-room.py     (one way only)
  kit ← notes-app.py                                                              (its own app)

  TOKENS, PAIRS the colours of every tab, light and dark, and the text/background pairs that must
                keep their contrast (D132, docs/STYLES.md); theme_css() writes them as CSS variables
  chip()        a state as a symbol and a word on a tinted ground: never colour alone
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


# --- the look, shared by every tab (D132, docs/STYLES.md) ---------------------------------------
# name: (light, dark). Warm paper and ink, one accent (navy); green, red, amber and blue mean a state
# and nothing else. Change a value here and in docs/STYLES.md together: test-styles.py compares them.
TOKENS = {
    "bg": ("#FAF7F0", "#1C1917"),         # the page
    "panel": ("#FFFDF8", "#262220"),      # cards, tables: slightly lifted
    "ink": ("#2B2724", "#EDE8E0"),        # text
    "muted": ("#625A52", "#ABA399"),      # secondary text, labels
    "line": ("#D9D0C1", "#403A34"),       # hairlines: decoration only, never the one carrier of meaning
    "rule": ("#8C8273", "#857B6F"),       # a border that means something (inputs, focus, the tile you can tap)
    "accent": ("#1F3A5F", "#A9C1E6"),     # links, the current tab's mark, focus
    "on-accent": ("#FAF7F0", "#1C1917"),  # text on the accent
    "band": ("#2B2724", "#0F0D0C"),       # the nav band
    "on-band": ("#FAF7F0", "#EDE8E0"),    # text on the band
    "on-band-dim": ("#CFC9C0", "#BDB6AD"),  # a tab that is not the current one
    "ok": ("#1A6E3C", "#5CC98A"), "bad": ("#B3261E", "#FF8A80"), "warn": ("#855000", "#F0A23A"), "busy": ("#1D55AD", "#8AB4FF"),
    "ok-bg": ("#E2F0E4", "#1A3325"), "bad-bg": ("#F9E2DE", "#40201D"), "warn-bg": ("#F7EBD3", "#3A2A12"),
    "busy-bg": ("#E1E9F6", "#1C2B45"), "off-bg": ("#EDE8DE", "#302B27"),
}
# (text, background, least ratio): 4.5 for text, 3 for a border or mark that carries meaning (WCAG 2.2 AA)
PAIRS = (
    ("ink", "bg", 7), ("ink", "panel", 7), ("muted", "bg", 4.5), ("muted", "panel", 4.5), ("muted", "off-bg", 4.5),
    ("accent", "bg", 4.5), ("accent", "panel", 4.5), ("on-accent", "accent", 4.5), ("on-band", "band", 7), ("on-band-dim", "band", 7),
    ("ok", "bg", 4.5), ("ok", "panel", 4.5), ("ok", "ok-bg", 4.5), ("bad", "bg", 4.5), ("bad", "panel", 4.5), ("bad", "bad-bg", 4.5),
    ("warn", "bg", 4.5), ("warn", "panel", 4.5), ("warn", "warn-bg", 4.5), ("busy", "bg", 4.5), ("busy", "panel", 4.5),
    ("busy", "busy-bg", 4.5), ("rule", "bg", 3), ("rule", "panel", 3),
)
FONT = '-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif'


def luminance(hex_colour):
    h = hex_colour.lstrip("#")
    parts = [int(h[i:i + 2], 16) / 255 for i in (0, 2, 4)]
    r, g, b = [c / 12.92 if c <= 0.03928 else ((c + 0.055) / 1.055) ** 2.4 for c in parts]
    return 0.2126 * r + 0.7152 * g + 0.0722 * b


def contrast(a, b):
    """The WCAG contrast ratio of two #RRGGBB colours."""
    hi, lo = sorted((luminance(a), luminance(b)), reverse=True)
    return (hi + 0.05) / (lo + 0.05)


def theme_css(alias=None, dark=":root"):
    """The tokens as CSS variables, light then dark. `alias` adds other names for a token (a page that
    grew its own names); `dark` is the selector of the dark block (Flows has a light override)."""
    names = [(n, n) for n in TOKENS] + sorted((alias or {}).items())
    light = ";".join(f"--{name}:{TOKENS[tok][0]}" for name, tok in names)
    night = ";".join(f"--{name}:{TOKENS[tok][1]}" for name, tok in names)
    return f":root{{{light}}}\n@media (prefers-color-scheme:dark){{{dark}{{{night}}}}}\n"


THEME = theme_css()
# The pieces every tab may use. .lbl: the one label recipe (small, tracked capitals). .chip: a state.
# .num: a number that matters; a zero steps back (.zero) so the eye lands on what is not zero.
BASE_CSS = """
.lbl{font-size:12px;font-weight:600;letter-spacing:.09em;text-transform:uppercase;color:var(--muted)}
.chip{display:inline-flex;align-items:center;gap:5px;padding:2px 9px;border-radius:4px;font-size:13px;font-weight:600;
 white-space:nowrap;background:var(--off-bg);color:var(--muted)}
.chip.c-ok{background:var(--ok-bg);color:var(--ok)}.chip.c-bad{background:var(--bad-bg);color:var(--bad)}
.chip.c-warn{background:var(--warn-bg);color:var(--warn)}.chip.c-busy{background:var(--busy-bg);color:var(--busy)}
.num{font-variant-numeric:tabular-nums;font-weight:700}
a{color:var(--accent)}:focus-visible{outline:2px solid var(--accent);outline-offset:2px}
"""
SYMBOL = {"ok": "✓", "bad": "✗", "warn": "⚠", "busy": "…", "off": "–"}
# Laid over every tab's own stylesheet by shell(), so the tabs agree (D133): 16 px text, one title size,
# section headings in the label recipe, square corners, chips instead of round pills.
LOOK_CSS = """
body{font-size:16px;line-height:1.5}
h1,header h1{font-size:24px;line-height:1.2;letter-spacing:-.01em;margin:6px 0 2px;font-weight:700}
h2.sec,main section>h2,main>h2,main>h3,.tp h2,.use h2{font-size:12px;font-weight:600;letter-spacing:.09em;text-transform:uppercase;
 color:var(--muted);margin:26px 0 8px}
main section>h2{margin-top:0}
section,.tile,.card,.agent,.tbl,.tl,.use-tile,.use-wrap,.tp details,.tp .tbl,.dagbox,#detail,#gdetail,.attn,.scroll,.day,.runwrap,
.mult,.detail,.heat-wrap,.grid-wrap,#live{border-radius:2px}
.st,.chip,.dchip,.tp .c,.pill,.cnt,.flag,#live .run,.tl-name .streak{border-radius:4px}
.bar button,.btn,.bar input,#repo-filter{border-radius:4px}
.st{display:inline-flex;align-items:center;gap:5px}
nav.sub a{display:inline-flex;align-items:center;justify-content:center;min-height:46px;min-width:48px;padding:0 4px}
main details>summary{padding-block:10px}
footer.site{max-width:1100px;margin:0 auto;padding:14px 16px calc(24px + env(safe-area-inset-bottom));font-size:13px;color:var(--muted);
 border-top:1px solid var(--line)}
"""


def chip(level, text):
    """A state: its symbol and a word, on a tinted ground. `level` is ok, bad, warn, busy or off."""
    level = level if level in SYMBOL else "off"
    return f'<span class="chip c-{level}"><span aria-hidden="true">{SYMBOL[level]}</span>{esc(text)}</span>'


# --- the nav and the page shell, shared by every tab (D100, D125) -------------------------------

# One emoji per tab, as its category mark: in the nav and on Home's tiles, nowhere else. A state is
# never an emoji: it is a drawn symbol and a word (chip), the same on every system (D132).
TABS = (("home", "/", "🏠 Home"), ("agents", "/agents", "🤖 Agents"), ("launchd", "/launchd", "🕒 Launchd"),
        ("models", "/models", "🧠 Models"),
        ("maintenance", "/maintenance", "🧰 Maintenance"), ("audit", "/dashboard", "📊 Audit"),
        ("flows", "/flows", "🔀 Flows"), ("templates", "/templates", "🧩 Templates"))


def tab_label(href, icon=True):
    """A tab's name, with or without its emoji: "🕒 Launchd" or "Launchd"."""
    text = next((t for _, h, t in TABS if h == href), "Home")
    return text if icon else text.split(" ", 1)[-1]
NAV_CSS = f"""
nav.hub{{position:static;display:flex;gap:2px;overflow-x:auto;-webkit-overflow-scrolling:touch;padding:0 10px;
 background:{TOKENS["band"][0]};border:0;margin:0;scrollbar-width:none}}
nav.hub::-webkit-scrollbar{{display:none}}
nav.hub a span{{font-size:17px;margin-right:7px}}
nav.hub a{{flex:0 0 auto;display:flex;align-items:center;min-height:48px;padding:0 12px;border-bottom:3px solid transparent;
 border-top:3px solid transparent;color:{TOKENS["on-band-dim"][0]};text-decoration:none;
 font:600 14px/1 {FONT};letter-spacing:.06em;text-transform:uppercase;white-space:nowrap}}
nav.hub a:hover,nav.hub a:focus-visible{{color:{TOKENS["on-band"][0]};text-decoration:none}}
nav.hub a[aria-current=page]{{color:{TOKENS["on-band"][0]};border-bottom-color:{TOKENS["on-band"][0]}}}
@media (prefers-color-scheme:dark){{nav.hub{{background:{TOKENS["band"][1]}}}nav.hub a{{color:{TOKENS["on-band-dim"][1]}}}
 nav.hub a:hover,nav.hub a:focus-visible{{color:{TOKENS["on-band"][1]}}}
 nav.hub a[aria-current=page]{{color:{TOKENS["on-band"][1]};border-bottom-color:{TOKENS["on-band"][1]}}}}}
nav.sub{{position:static}}
body{{padding:env(safe-area-inset-top) env(safe-area-inset-right) env(safe-area-inset-bottom) env(safe-area-inset-left)}}
"""


def nav(active=""):
    links = "".join(f'<a href="{href}"{" aria-current=page" if key == active else ""}>'
                    f'<span aria-hidden="true">{text.split(" ", 1)[0]}</span>{text.split(" ", 1)[1]}</a>'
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
            f"<title>{esc(title)} · {esc(app)}</title><style>{css}{(LOOK_CSS + NAV_CSS) if with_nav else ''}</style></head>"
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
