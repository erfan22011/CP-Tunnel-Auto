#!/usr/bin/env python3
"""
Unified Web Dashboard & Management Proxy for CP-Tunnel (127.0.0.1:19080 -> 127.0.0.1:19088):
- Removes upstream branding links from HTML.
- Exposes /iran-status (via restricted SSH key) and /api/* endpoints for full cp-mgr control:
  service start/stop/restart, 3x-ui CP-Tunnel stats, port/route add/remove/change,
  cptunnel user management, and service logs.
- Injects clean Persian management panels into the web UI.
"""

from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
import re
import secrets
import sqlite3
import subprocess
import time
import urllib.request

UPSTREAM = "http://127.0.0.1:19080"
CONFIG_PATH = "/etc/cp-tunnel/iran_monitor.json"
NODE_JSON = "/etc/cp-tunnel/node.json"
CPTUNNEL_BIN = "/usr/local/bin/cptunnel"
LISTEN_HOST = "127.0.0.1"
LISTEN_PORT = 19088

_iran_cache = {"ts": 0.0, "data": None}

INJECT_HTML = """
<div id="iran-box" class="flow" style="margin-top:14px;background:#163042">
  <div>آپلود سرور ایران<strong dir="ltr" id="ir-up">—</strong></div>
  <div>دانلود سرور ایران<strong dir="ltr" id="ir-down">—</strong></div>
</div>
<small id="ir-meta" style="display:block;margin-top:6px">در حال دریافت آمار سرور ایران…</small>

<div id="xui-box" class="cards" style="margin-top:12px">
  <article>آپلود واقعی پنل (3x-ui)<b dir="ltr" id="xui-up">—</b></article>
  <article>دانلود واقعی پنل (3x-ui)<b dir="ltr" id="xui-dn">—</b></article>
</div>

<section id="mgr-sec">
  <h2>مدیریت تانل و سرویس‌ها</h2>
  <div class="row" style="justify-content:flex-start;margin-bottom:12px">
    <button type="button" onclick="svcAction('restart')">ری‌استارت تانل</button>
    <button type="button" onclick="svcAction('start')" style="background:#236b3b">استارت</button>
    <button type="button" onclick="svcAction('stop')" style="background:#9b2c2c">توقف</button>
    <button type="button" onclick="loadLogs()" style="background:#3a4f5c">نمایش لاگ</button>
  </div>
  <pre id="mgr-out" dir="ltr" style="display:none;background:#101c1a;color:#c8f7dc;padding:12px;border-radius:10px;overflow:auto;max-height:240px;font-size:12px"></pre>
</section>

<section id="port-sec">
  <h2>مدیریت پورت‌ها و مسیرها</h2>
  <div id="port-list" dir="ltr" style="font:13px monospace;margin-bottom:12px;background:#f7faf8;padding:10px;border-radius:8px">در حال بارگذاری…</div>
  <div style="display:grid;grid-template-columns:repeat(auto-fit,minmax(220px,1fr));gap:12px">
    <div>
      <label>افزودن مسیر/پورت پنل<input id="add-path" dir="ltr" placeholder="/connect/custom (خالی = رندوم)"></label>
      <label>پورت محلی پنل<input id="add-lport" dir="ltr" value="19101"></label>
      <button type="button" onclick="addRoute()">افزودن مسیر</button>
    </div>
    <div>
      <label>تغییر پورت اصلی تانل<select id="chg-field" dir="ltr"><option value="DownloadAddr">DownloadAddr</option><option value="BackhaulAddr">BackhaulAddr</option><option value="PublicAddr">PublicAddr</option><option value="ListenAddr">ListenAddr</option></select></label>
      <label>پورت جدید<input id="chg-port" dir="ltr" placeholder="مثلاً 35123"></label>
      <button type="button" onclick="changePort()">تغییر پورت</button>
    </div>
  </div>
</section>

<section id="usr-sec">
  <h2>مدیریت کاربران داخلی تانل</h2>
  <div style="display:flex;gap:8px;flex-wrap:wrap;align-items:center;margin-bottom:10px">
    <input id="new-user" dir="ltr" placeholder="نام کاربر جدید" style="max-width:240px;margin:0">
    <button type="button" onclick="addUser()">ساخت کاربر</button>
    <button type="button" onclick="loadUsers()" style="background:#3a4f5c">بروزرسانی لیست</button>
  </div>
  <div id="user-list"></div>
</section>
"""

INJECT_JS = """
<script>
(function(){
  function fmtB(n){let i=0;while(n>=1024&&i<4){i++;n/=1024}return n.toFixed(i?1:0)+' '+['B','KiB','MiB','GiB','TiB'][i]}
  async function api(url,body){
    const opt=body?{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(body)}:{cache:'no-store'};
    const r=await fetch(url,opt);
    return r.json();
  }
  function showOut(txt){
    const p=document.getElementById('mgr-out');
    p.style.display='block';
    p.textContent=txt;
  }
  async function tickExtra(){
    try{
      const d=await api('/iran-status');
      if(!d.error){
        document.getElementById('ir-up').textContent=fmtB(d.upload_body_bytes||0);
        document.getElementById('ir-down').textContent=fmtB(d.download_body_bytes||0);
        document.getElementById('ir-meta').textContent='● سرور ایران متصل | جریان فعال: '+(d.active_streams||0)+' | کل پذیرش: '+(d.accepted_streams||0);
      }else{
        document.getElementById('ir-meta').textContent='آمار سرور ایران در دسترس نیست';
      }
    }catch{document.getElementById('ir-meta').textContent='آمار سرور ایران در دسترس نیست';}
    try{
      const x=await api('/api/xui-stats');
      document.getElementById('xui-up').textContent=fmtB(x.up||0);
      document.getElementById('xui-dn').textContent=fmtB(x.down||0);
    }catch{}
    setTimeout(tickExtra,4000);
  }
  window.loadPorts=async function(){
    const d=await api('/api/ports');
    const lines=[];
    for(const [k,v] of Object.entries(d.addrs||{}))lines.push(k+': '+v);
    let html=lines.map(l=>'<div>'+l+'</div>').join('');
    const routes=d.routes||{};
    for(const [p,t] of Object.entries(routes)){
      html+='<div style="margin-top:6px">Route: <b>'+p+'</b> → '+(t||'relay')+' <button type="button" style="padding:3px 8px;background:#9b2c2c;font-size:12px" onclick="delRoute(\\''+p+'\\')">حذف</button></div>';
    }
    document.getElementById('port-list').innerHTML=html||'بدون مسیر';
  };
  window.svcAction=async function(act){
    const d=await api('/api/service',{action:act});
    showOut(d.message||JSON.stringify(d));
  };
  window.loadLogs=async function(){
    const d=await api('/api/logs');
    showOut(d.logs||'');
  };
  window.addRoute=async function(){
    const path=document.getElementById('add-path').value.trim();
    const port=document.getElementById('add-lport').value.trim();
    const d=await api('/api/route/add',{path,port});
    showOut(d.message||JSON.stringify(d));
    loadPorts();
  };
  window.delRoute=async function(path){
    if(!confirm('حذف مسیر '+path+'؟'))return;
    const d=await api('/api/route/remove',{path});
    showOut(d.message||JSON.stringify(d));
    loadPorts();
  };
  window.changePort=async function(){
    const field=document.getElementById('chg-field').value;
    const port=document.getElementById('chg-port').value.trim();
    const d=await api('/api/port/change',{field,port});
    showOut(d.message||JSON.stringify(d));
    loadPorts();
  };
  window.loadUsers=async function(){
    const d=await api('/api/users');
    const el=document.getElementById('user-list');
    el.innerHTML=(d.users||[]).map(u=>'<div class="row" style="padding:6px 0;border-bottom:1px solid #eee"><b dir="ltr">'+u+'</b><div style="display:flex;gap:6px"><button type="button" style="padding:4px 10px" onclick="userLink(\\''+u+'\\')">لینک</button><button type="button" style="padding:4px 10px;background:#3a4f5c" onclick="userJson(\\''+u+'\\')">JSON</button><button type="button" style="padding:4px 10px;background:#9b2c2c" onclick="delUser(\\''+u+'\\')">حذف</button></div></div>').join('')||'کاربری وجود ندارد';
  };
  window.addUser=async function(){
    const name=document.getElementById('new-user').value.trim();
    if(!name)return;
    const d=await api('/api/users/add',{name});
    showOut(d.link||d.message||JSON.stringify(d));
    document.getElementById('new-user').value='';
    loadUsers();
  };
  window.delUser=async function(name){
    if(!confirm('حذف کاربر '+name+'؟'))return;
    const d=await api('/api/users/remove',{name});
    showOut(d.message||JSON.stringify(d));
    loadUsers();
  };
  window.userLink=async function(name){
    const d=await api('/api/users/link',{name});
    showOut(d.link||d.error||'');
  };
  window.userJson=async function(name){
    const d=await api('/api/users/json',{name});
    showOut(d.json||d.error||'');
  };
  tickExtra();
  loadPorts();
  loadUsers();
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
        out = subprocess.check_output(
            [
                "ssh",
                "-i", cfg.get("key", "/etc/cp-tunnel/iran_stats_ed25519"),
                "-p", str(cfg.get("port", 22)),
                "-o", "BatchMode=yes",
                "-o", "StrictHostKeyChecking=accept-new",
                "-o", "ConnectTimeout=4",
                f"{cfg.get('user', 'antigravity')}@{cfg['host']}",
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


def get_xui_stats():
    if not os.path.exists("/etc/x-ui/x-ui.db"):
        return {"up": 0, "down": 0}
    try:
        cfg = json.load(open(NODE_JSON)) if os.path.exists(NODE_JSON) else {}
        routes = cfg.get("InboundRoutes") or {}
        ports = []
        for target in routes.values():
            if target and ":" in target:
                try:
                    ports.append(int(target.rsplit(":", 1)[1]))
                except ValueError:
                    pass
        conn = sqlite3.connect("/etc/x-ui/x-ui.db")
        if ports:
            q = f"SELECT SUM(up), SUM(down) FROM inbounds WHERE port IN ({','.join('?'*len(ports))})"
            row = conn.execute(q, ports).fetchone()
        else:
            row = conn.execute("SELECT SUM(up), SUM(down) FROM inbounds WHERE remark='CP-Tunnel'").fetchone()
        conn.close()
        return {"up": (row[0] or 0) if row else 0, "down": (row[1] or 0) if row else 0}
    except Exception:
        return {"up": 0, "down": 0}


def valid_name(val):
    return bool(re.fullmatch(r"[A-Za-z0-9._-]{1,32}", val or ""))


def valid_path(val):
    return bool(re.fullmatch(r"/[A-Za-z0-9._/-]{1,64}", val or ""))


def valid_port(val):
    return str(val).isdigit() and 1 <= int(val) <= 65535


class DashProxyHandler(BaseHTTPRequestHandler):
    def log_message(self, format, *args):
        return

    def send_json(self, obj, code=200):
        body = json.dumps(obj, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def read_json(self):
        n = int(self.headers.get("Content-Length", 0))
        if n <= 0 or n > 65536:
            return {}
        return json.loads(self.rfile.read(n).decode("utf-8"))

    def do_GET(self):
        route = self.path.split("?")[0]
        if route == "/iran-status":
            return self.send_json(get_iran_status())
        if route == "/api/xui-stats":
            return self.send_json(get_xui_stats())
        if route == "/api/ports":
            cfg = json.load(open(NODE_JSON)) if os.path.exists(NODE_JSON) else {}
            addrs = {k: cfg[k] for k in ("PublicAddr", "UploadAddr", "DownloadAddr", "BackhaulAddr", "ListenAddr") if cfg.get(k)}
            return self.send_json({"addrs": addrs, "routes": cfg.get("InboundRoutes") or {}})
        if route == "/api/logs":
            out = subprocess.check_output(["journalctl", "-u", "cp-tunnel", "-n", "40", "--no-pager"], text=True, stderr=subprocess.STDOUT)
            return self.send_json({"logs": out})
        if route == "/api/users":
            try:
                out = subprocess.check_output([CPTUNNEL_BIN, "user", "list"], text=True, stderr=subprocess.DEVNULL)
                users = [u.strip() for u in out.splitlines() if u.strip()]
            except Exception:
                users = []
            return self.send_json({"users": users})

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
            html = re.sub(r'<a[^>]*t\.me/CyberPatcher[^>]*>.*?</a>', '', html, flags=re.IGNORECASE | re.DOTALL)
            html = html.replace("@CyberPatcher", "").replace("CyberPatcher", "")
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

    def do_POST(self):
        route = self.path.split("?")[0]
        try:
            data = self.read_json()
        except Exception:
            return self.send_json({"error": "Invalid JSON"}, 400)

        if route == "/api/service":
            act = data.get("action")
            if act not in ("restart", "start", "stop"):
                return self.send_json({"error": "Invalid action"}, 400)
            subprocess.check_call(["systemctl", act, "cp-tunnel-core"])
            subprocess.check_call(["systemctl", act, "cp-tunnel"])
            return self.send_json({"message": f"Service {act} completed."})

        if route == "/api/route/add":
            path = data.get("path") or f"/connect/{secrets.token_hex(8)}"
            port = str(data.get("port") or "19101")
            if not valid_path(path) or not valid_port(port):
                return self.send_json({"error": "Invalid path or port"}, 400)
            subprocess.check_call([CPTUNNEL_BIN, "panel", "add", path, f"127.0.0.1:{port}"])
            subprocess.check_call(["systemctl", "restart", "cp-tunnel"])
            return self.send_json({"message": f"Added {path} -> 127.0.0.1:{port} & restarted cp-tunnel."})

        if route == "/api/route/remove":
            path = data.get("path", "")
            if not valid_path(path):
                return self.send_json({"error": "Invalid path"}, 400)
            cfg = json.load(open(NODE_JSON))
            routes = cfg.get("InboundRoutes") or {}
            if path not in routes:
                return self.send_json({"error": "Route not found"}, 404)
            del routes[path]
            cfg["InboundRoutes"] = routes
            json.dump(cfg, open(NODE_JSON, "w"), indent=2)
            subprocess.check_call(["systemctl", "restart", "cp-tunnel"])
            return self.send_json({"message": f"Removed {path} & restarted cp-tunnel."})

        if route == "/api/port/change":
            field = data.get("field", "")
            port = str(data.get("port", ""))
            if field not in ("PublicAddr", "UploadAddr", "DownloadAddr", "BackhaulAddr", "ListenAddr") or not valid_port(port):
                return self.send_json({"error": "Invalid field or port"}, 400)
            cfg = json.load(open(NODE_JSON))
            val = cfg.get(field)
            if not val or ":" not in str(val):
                return self.send_json({"error": f"{field} not present in node.json"}, 400)
            host = str(val).rsplit(":", 1)[0]
            cfg[field] = f"{host}:{port}"
            json.dump(cfg, open(NODE_JSON, "w"), indent=2)
            subprocess.check_call(["systemctl", "restart", "cp-tunnel"])
            return self.send_json({"message": f"Updated {field} -> {cfg[field]} & restarted cp-tunnel."})

        if route == "/api/users/add":
            name = data.get("name", "")
            if not valid_name(name):
                return self.send_json({"error": "Invalid username"}, 400)
            subprocess.check_call([CPTUNNEL_BIN, "user", "add", name])
            subprocess.check_call(["systemctl", "restart", "cp-tunnel-core"])
            link = subprocess.check_output([CPTUNNEL_BIN, "user", "link", name], text=True).strip()
            return self.send_json({"link": link})

        if route == "/api/users/remove":
            name = data.get("name", "")
            if not valid_name(name):
                return self.send_json({"error": "Invalid username"}, 400)
            subprocess.check_call([CPTUNNEL_BIN, "user", "remove", name])
            subprocess.check_call(["systemctl", "restart", "cp-tunnel-core"])
            return self.send_json({"message": f"Removed user {name}"})

        if route == "/api/users/link":
            name = data.get("name", "")
            if not valid_name(name):
                return self.send_json({"error": "Invalid username"}, 400)
            link = subprocess.check_output([CPTUNNEL_BIN, "user", "link", name], text=True).strip()
            return self.send_json({"link": link})

        if route == "/api/users/json":
            name = data.get("name", "")
            if not valid_name(name):
                return self.send_json({"error": "Invalid username"}, 400)
            out = subprocess.check_output([CPTUNNEL_BIN, "user", "json", name], text=True).strip()
            return self.send_json({"json": out})

        return self.send_json({"error": "Not found"}, 404)


if __name__ == "__main__":
    server = ThreadingHTTPServer((LISTEN_HOST, LISTEN_PORT), DashProxyHandler)
    server.serve_forever()
