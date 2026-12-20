#!/bin/bash
# Mad Libs <-> ProPresenter helper.
#
# Double-click this on the singing computer before the service and leave the
# window open. The operator page asks it which ProPresenter slide is live, and
# it asks ProPresenter over the local network. No internet needed.
#
# Why it exists: the website is https and ProPresenter's API is plain http on the
# local network, and browsers won't let an https page call that directly.
# This only answers on this computer (127.0.0.1) and only talks to local-network
# addresses. Close the window (or press Ctrl+C) to stop it.

if ! command -v python3 >/dev/null 2>&1; then
  echo "This needs python3. macOS will offer to install the Command Line Tools: accept, then run this again."
  python3 --version
  read -r -p "Press Return to close." _
  exit 1
fi

exec python3 - <<'PY'
import http.server, ipaddress, json, re, socketserver, sys, time, urllib.parse, urllib.request

PORT = 5577

def allowed(host):
    """Only local-network targets: private/loopback IPs, localhost or name.local."""
    if host == "localhost" or host.endswith(".local"):
        return True
    try:
        ip = ipaddress.ip_address(host)
        return ip.is_private or ip.is_loopback
    except ValueError:
        return False

last_line = ""
def status(line):
    global last_line
    if line != last_line:
        print(time.strftime("%H:%M:%S"), line, flush=True)
        last_line = line

class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def headers_out(self):
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Private-Network", "true")
        self.send_header("Access-Control-Allow-Headers", "*")
        self.send_header("Cache-Control", "no-store")

    def reply(self, obj):
        body = json.dumps(obj).encode()
        self.send_response(200)
        self.headers_out()
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_OPTIONS(self):
        self.send_response(204)
        self.headers_out()
        self.end_headers()

    def do_GET(self):
        url = urllib.parse.urlparse(self.path)
        if url.path != "/status":
            return self.reply({"ok": False, "error": "Unknown request"})
        prop = (urllib.parse.parse_qs(url.query).get("prop") or [""])[0].strip()
        m = re.match(r"^([A-Za-z0-9.-]{1,253}):(\d{2,5})$", prop)
        if not m:
            return self.reply({"ok": False, "error": "Type ProPresenter's address on the operator page, like 192.168.1.20:50001"})
        host, port = m.group(1), int(m.group(2))
        if not allowed(host):
            return self.reply({"ok": False, "error": "Only addresses on the local network are allowed"})
        try:
            with urllib.request.urlopen(f"http://{host}:{port}/v1/presentation/slide_index", timeout=1.5) as r:
                data = json.load(r) or {}
            pi = data.get("presentation_index") or {}
            pid = pi.get("presentation_id") or {}
            out = {"ok": True, "name": pid.get("name") or "", "index": pi.get("index"), "uuid": pid.get("uuid") or ""}
            status(f"ProPresenter: {out['name'] or '(nothing live)'}  slide {'' if out['index'] is None else out['index'] + 1}")
            self.reply(out)
        except Exception as e:
            status(f"Can't reach ProPresenter at {prop}: {e}")
            self.reply({"ok": False, "error": f"Can't reach ProPresenter at {prop}. Check Settings > Network > Enable Network, and the address and port."})

class Server(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    allow_reuse_address = True

try:
    server = Server(("127.0.0.1", PORT), Handler)
except OSError:
    print(f"Something is already using port {PORT}. Is the helper already open in another window?")
    sys.exit(1)

print("Mad Libs ProPresenter helper is running. Leave this window open during the service.")
print("On the operator page, tick Follow ProPresenter and type ProPresenter's address.")
print("Close this window or press Ctrl+C to stop.\n")
try:
    server.serve_forever()
except KeyboardInterrupt:
    print("\nStopped.")
PY
