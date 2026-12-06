#!/usr/bin/env python3
"""
Lightweight reverse proxy for CP-Tunnel's local dashboard (127.0.0.1:19080 -> 127.0.0.1:19081):
- Removes upstream branding links from HTML.
- Serves /iran-status by querying the Iran upload node via a restricted SSH key (cached 3s).
- Injects an Iran Upload/Download traffic widget into the dashboard UI.
"""

from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
import re
import subprocess
import time
import urllib.request

UPSTREAM = "http://127.0.0.1:19080"
CONFIG_PATH = "/etc/cp-tunnel/iran_monitor.json"
LISTEN_HOST = "127.0.0.1"
LISTEN_PORT = 19088

_iran_cache = {"ts": 0.0, "data": None}

INJECT_HTML = """
<div id="iran-box" class="flow" style="margin-top:14px;background:#163042">
  <div>آپلود سرور ایران<strong dir="ltr" id="ir-up">—</strong></div>
  <div>دانلود سرور ایران<strong dir="ltr" id="ir-down">—</strong></div>
</div>
<small id="ir-meta" style="display:block;margin-top:6px">در حال دریافت آمار سرور ایران…</small>
"""

INJECT_JS = """
<script>
(function(){
  function fmtB(n){let i=0;while(n>=1024&&i<4){i++;n/=1024}return n.toFixed(i?1:0)+' '+['B','KiB','MiB','GiB','TiB'][i]}
  async function tickIran(){
    try{
      const r=await fetch('/iran-status',{cache:'no-store'});
      if(!r.ok)throw Error();
      const d=await r.json();
      if(d.error)throw Error(d.error);
      document.getElementById('ir-up').textContent=fmtB(d.upload_body_bytes||0);
      document.getElementById('ir-down').textContent=fmtB(d.download_body_bytes||0);
      document.getElementById('ir-meta').textContent='● سرور ایران متصل | جریان فعال: '+(d.active_streams||0)+' | کل پذیرش: '+(d.accepted_streams||0);
    }catch(e){
      document.getElementById('ir-meta').textContent='آمار سرور ایران در دسترس نیست';
    }finally{
      setTimeout(tickIran,4000);
    }
  }
  tickIran();
})();
</script>
"""


def get_iran_status():
    now = time.time()
    if _iran_cache["data"] is not None and (now - _iran_cache["ts"]) < 3.0:
        return _iran_cache["data"]

    if not os.path.exists(CONFIG_PATH):
        return {"error": "iran_monitor.json not configured"}

    try:
        cfg = json.load(open(CONFIG_PATH))
        host = cfg["host"]
        user = cfg.get("user", "antigravity")
        port = str(cfg.get("port", 22))
        key = cfg.get("key", "/etc/cp-tunnel/iran_stats_ed25519")
        out = subprocess.check_output(
            [
                "ssh",
                "-i", key,
                "-p", port,
                "-o", "BatchMode=yes",
                "-o", "StrictHostKeyChecking=accept-new",
                "-o", "ConnectTimeout=4",
                f"{user}@{host}",
            ],
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=6,
        )
        data = json.loads(out.strip())
        _iran_cache["ts"] = now
        _iran_cache["data"] = data
        return data
    except Exception as exc:
        return {"error": str(exc)}


class DashProxyHandler(BaseHTTPRequestHandler):
    def log_message(self, format, *args):
        return

    def do_GET(self):
        if self.path.split("?")[0] == "/iran-status":
            data = get_iran_status()
            body = json.dumps(data).encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return

        req = urllib.request.Request(UPSTREAM + self.path, method="GET")
        try:
            with urllib.request.urlopen(req, timeout=5) as resp:
                raw = resp.read()
                ctype = resp.headers.get("Content-Type", "application/octet-stream")
                status = resp.status
        except Exception as exc:
            msg = f"Upstream error: {exc}".encode("utf-8")
            self.send_response(502)
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.send_header("Content-Length", str(len(msg)))
            self.end_headers()
            self.wfile.write(msg)
            return

        if "text/html" in ctype:
            html = raw.decode("utf-8", errors="replace")
            # Remove upstream Telegram/author link
            html = re.sub(r'<a[^>]*t\.me/CyberPatcher[^>]*>.*?</a>', '', html, flags=re.IGNORECASE | re.DOTALL)
            html = html.replace("@CyberPatcher", "").replace("CyberPatcher", "")
            # Inject Iran stats widget after the Foreign .flow div
            html = html.replace(
                '<small>شمارنده‌ها از زمان شروع همین گره محاسبه می‌شوند.</small>',
                '<small>شمارنده‌ها از زمان شروع همین گره محاسبه می‌شوند.</small>' + INJECT_HTML,
                1,
            )
            html = html.replace("</html>", INJECT_JS + "</html>", 1)
            raw = html.encode("utf-8")

        self.send_response(status)
        self.send_header("Content-Type", ctype)
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)


if __name__ == "__main__":
    server = ThreadingHTTPServer((LISTEN_HOST, LISTEN_PORT), DashProxyHandler)
    server.serve_forever()
