#!/usr/bin/env python3
"""
CP-Tunnel Unified Web Dashboard & Management Proxy (127.0.0.1:19080 -> 127.0.0.1:19088)
- Serves a modern, lightweight, zero-CDN Persian RTL dashboard with Day/Night theme toggle.
- Proxies /status and /profiles to cptunnel's local dashboard (127.0.0.1:19080).
- Provides /iran-status (restricted SSH) and CSRF-protected /api/* management endpoints.
"""

from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
import re
import secrets
import socket
import sqlite3
import subprocess
import tempfile
import threading
import time
import urllib.request

UPSTREAM = "http://127.0.0.1:19080"
CONFIG_PATH = "/etc/cp-tunnel/iran_monitor.json"
NODE_JSON = "/etc/cp-tunnel/node.json"
CPTUNNEL_BIN = "/usr/local/bin/cptunnel"
LISTEN_HOST = "127.0.0.1"
LISTEN_PORT = 19088

_iran_cache = {"ts": 0.0, "data": None}
_iran_lock = threading.Lock()
_node_lock = threading.Lock()

DASHBOARD_HTML = """<!doctype html>
<html dir="rtl" lang="fa" data-theme="dark">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>CP-Tunnel | پنل مدیریت</title>
<style>
:root{
  --bg:#0a1114;--panel:#111c21;--panel2:#16262e;--border:#213740;
  --text:#e8f3f1;--muted:#8aa6a0;--accent:#10b981;--accent-text:#042419;
  --hero-ex:linear-gradient(135deg,#0d2a24 0%,#102029 100%);
  --hero-ir:linear-gradient(135deg,#0f2336 0%,#111c28 100%);
  --hero-ex-bd:#1d4d42;--hero-ir-bd:#1e4466;
  --val-ex:#a7f3d0;--val-ir:#bae6fd;--pre-bg:#070c0e;--pre-fg:#a7f3d0;
  --danger:#ef4444;--warn:#f59e0b;--radius:15px;
  --shadow:0 6px 20px rgba(0,0,0,.22);
}
html[data-theme="light"]{
  --bg:#f2f6f5;--panel:#ffffff;--panel2:#f7faf9;--border:#d7e2de;
  --text:#0f2622;--muted:#526e68;--accent:#059669;--accent-text:#ffffff;
  --hero-ex:linear-gradient(135deg,#ecfdf5 0%,#f0fdfa 100%);
  --hero-ir:linear-gradient(135deg,#eff6ff 0%,#f0f9ff 100%);
  --hero-ex-bd:#a7f3d0;--hero-ir-bd:#bae6fd;
  --val-ex:#047857;--val-ir:#0369a1;--pre-bg:#0f172a;--pre-fg:#a7f3d0;
  --shadow:0 4px 16px rgba(15,38,34,.06);
}
*{box-sizing:border-box}
body{margin:0;background:var(--bg);color:var(--text);font:14px/1.7 Tahoma,system-ui,-apple-system,sans-serif;transition:background .2s,color .2s}
.wrap{max-width:1160px;margin:auto;padding:18px 16px 48px}
header{display:flex;align-items:center;justify-content:space-between;flex-wrap:wrap;gap:12px;
  padding:14px 20px;background:var(--panel);border:1px solid var(--border);border-radius:var(--radius);
  margin-bottom:16px;box-shadow:var(--shadow)}
.brand{display:flex;align-items:center;gap:10px;font-weight:700;font-size:17px}
.dot{width:10px;height:10px;border-radius:50%;background:var(--accent);box-shadow:0 0 0 0 rgba(16,185,129,.7);animation:pulse 2s infinite}
.dot.off{background:var(--danger);animation:none}
@keyframes pulse{0%{box-shadow:0 0 0 0 rgba(16,185,129,.7)}70%{box-shadow:0 0 0 8px rgba(16,185,129,0)}100%{box-shadow:0 0 0 0 rgba(16,185,129,0)}}
.badge{font-size:12px;padding:4px 10px;border-radius:999px;background:var(--panel2);border:1px solid var(--border);color:var(--muted)}
.grid{display:grid;gap:14px}
.g2{grid-template-columns:repeat(auto-fit,minmax(310px,1fr))}
.g3{grid-template-columns:repeat(auto-fit,minmax(220px,1fr))}
.card{background:var(--panel);border:1px solid var(--border);border-radius:var(--radius);padding:18px;box-shadow:var(--shadow)}
.card h2{margin:0 0 12px;font-size:15px;display:flex;align-items:center;justify-content:space-between;gap:8px}
.hero{background:var(--hero-ex);border-color:var(--hero-ex-bd)}
.hero.iran{background:var(--hero-ir);border-color:var(--hero-ir-bd)}
.stat-row{display:grid;grid-template-columns:1fr 1fr;gap:12px}
.stat-lbl{font-size:12px;color:var(--muted)}
.stat-val{font:700 24px/1.3 ui-monospace,SFMono-Regular,Consolas,monospace;color:var(--val-ex);margin-top:4px;direction:ltr;text-align:right}
.iran .stat-val{color:var(--val-ir)}
.mini{background:var(--panel);border:1px solid var(--border);border-radius:12px;padding:14px;box-shadow:var(--shadow)}
.mini b{display:block;font:700 20px ui-monospace,monospace;margin-top:4px;direction:ltr;text-align:right}
label{display:block;font-size:12px;color:var(--muted);margin-bottom:4px}
input,select,textarea{width:100%;padding:9px 11px;border-radius:9px;border:1px solid var(--border);
  background:var(--panel2);color:var(--text);font:13px ui-monospace,monospace;margin-bottom:10px;outline:none}
input:focus,select:focus,textarea:focus{border-color:var(--accent)}
.btns{display:flex;gap:8px;flex-wrap:wrap;align-items:center}
button{border:0;border-radius:9px;padding:8px 14px;font:600 13px Tahoma,sans-serif;cursor:pointer;
  background:var(--accent);color:var(--accent-text);transition:opacity .15s,transform .1s}
button:hover{opacity:.9}button:active{transform:scale(.98)}
button.sec{background:var(--panel2);color:var(--text);border:1px solid var(--border)}
button.warn{background:var(--warn);color:#1f1300}
button.danger{background:var(--danger);color:#fff}
button.sm{padding:5px 10px;font-size:12px}
.list-item{display:flex;align-items:center;justify-content:space-between;gap:8px;padding:8px 10px;
  border-radius:9px;background:var(--panel2);border:1px solid var(--border);margin-bottom:8px;flex-wrap:wrap}
.mono{font-family:ui-monospace,monospace;direction:ltr}
pre{background:var(--pre-bg);border:1px solid var(--border);color:var(--pre-fg);padding:12px;border-radius:10px;
  overflow:auto;max-height:260px;font:12px/1.5 ui-monospace,monospace;direction:ltr;margin:10px 0 0}
.toast{position:fixed;bottom:20px;left:20px;background:var(--panel);border:1px solid var(--accent);color:var(--text);
  padding:10px 16px;border-radius:10px;font-size:13px;z-index:99;display:none;box-shadow:0 8px 24px rgba(0,0,0,.25)}
.muted{font-size:12px;color:var(--muted)}
</style>
</head>
<body>
<div class="wrap">
  <header>
    <div class="brand"><span id="dot" class="dot"></span><span>CP-Tunnel</span><span id="role-badge" class="badge">گره خروجی</span></div>
    <div class="btns">
      <span id="state" class="badge">در حال اتصال…</span>
      <span id="updated" class="badge">—</span>
      <button id="theme-btn" class="sm sec" type="button" onclick="toggleTheme()">حالت روز</button>
    </div>
  </header>

  <div class="grid g2" style="margin-bottom:14px">
    <div class="card hero">
      <h2><span>سرور خارج (Exit)</span><span class="badge mono" id="ex-streams">0 فعال</span></h2>
      <div class="stat-row">
        <div><div class="stat-lbl">آپلود تانل (خام)</div><div class="stat-val" id="ex-up">—</div></div>
        <div><div class="stat-lbl">دانلود مستقیم (خام)</div><div class="stat-val" id="ex-dn">—</div></div>
      </div>
      <div class="muted" style="margin-top:10px" id="ex-meta">پذیرش کل: — | خطا: — | ردشده: —</div>
    </div>

    <div class="card hero iran">
      <h2><span>سرور ایران (Upload)</span><span class="badge mono" id="ir-streams">0 فعال</span></h2>
      <div class="stat-row">
        <div><div class="stat-lbl">آپلود ایران به خارج</div><div class="stat-val" id="ir-up">—</div></div>
        <div><div class="stat-lbl">دانلود از مسیر ایران</div><div class="stat-val" id="ir-dn">—</div></div>
      </div>
      <div class="muted" style="margin-top:10px" id="ir-meta">در حال بررسی اتصال سرور ایران…</div>
    </div>
  </div>

  <div class="grid g3" style="margin-bottom:14px">
    <div class="mini"><span class="stat-lbl">آپلود خالص پنل (3x-ui)</span><b id="xui-up">—</b></div>
    <div class="mini"><span class="stat-lbl">دانلود خالص پنل (3x-ui)</span><b id="xui-dn">—</b></div>
    <div class="mini"><span class="stat-lbl">کنترل سریع سرویس</span>
      <div class="btns" style="margin-top:8px">
        <button class="sm" onclick="svc('restart')">ری‌استارت</button>
        <button class="sm sec" onclick="svc('start')">استارت</button>
        <button class="sm danger" onclick="svc('stop')">توقف</button>
        <button class="sm sec" onclick="loadLogs()">لاگ</button>
      </div>
    </div>
  </div>

  <div class="card" id="log-card" style="display:none;margin-bottom:14px">
    <h2><span>خروجی دستورات و لاگ سرویس</span><button class="sm sec" onclick="document.getElementById('log-card').style.display='none'">بستن</button></h2>
    <pre id="out-box"></pre>
  </div>

  <div class="grid g2">
    <div class="card">
      <h2><span>مدیریت پورت‌ها و مسیرها</span></h2>
      <div id="port-list" style="margin-bottom:12px"></div>
      <div class="grid g2">
        <div>
          <label>مسیر XHTTP جدید (خالی = رندوم)</label>
          <input id="add-path" class="mono" placeholder="/connect/custom">
          <label>پورت محلی پنل (127.0.0.1)</label>
          <input id="add-lport" class="mono" value="19101">
          <button onclick="addRoute()">افزودن مسیر</button>
        </div>
        <div>
          <label>فیلد پورت اصلی</label>
          <select id="chg-field" class="mono">
            <option value="PublicListen">PublicListen</option>
            <option value="BackListen">BackListen</option>
            <option value="Download">Download</option>
            <option value="Backhaul">Backhaul</option>
            <option value="Upload">Upload</option>
          </select>
          <label>شماره پورت جدید</label>
          <input id="chg-port" class="mono" placeholder="مثلاً 35123">
          <button class="warn" onclick="changePort()">تغییر پورت</button>
        </div>
      </div>
    </div>

    <div class="card">
      <h2><span>ساخت لینک برای اینباند پنل</span></h2>
      <form id="export">
        <label>مسیر اینباند</label>
        <select id="path" class="mono" required></select>
        <label>UUID کاربر (از پنل 3x-ui)</label>
        <input id="uuid" class="mono" placeholder="xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx" required autocomplete="off"
               pattern="[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}">
        <button type="submit">تولید لینک VLESS</button>
      </form>
      <div id="result" style="display:none;margin-top:12px">
        <textarea id="uri" class="mono" rows="3" readonly></textarea>
        <button class="sec" type="button" onclick="copyText('uri')">کپی لینک</button>
      </div>
    </div>
  </div>

  <div id="users-card" class="card" style="margin-top:14px">
    <h2><span>کاربران داخلی CP-Tunnel</span><button class="sm sec" onclick="loadUsers()">بروزرسانی</button></h2>
    <div class="btns" style="margin-bottom:12px">
      <input id="new-user" class="mono" placeholder="نام کاربر جدید" style="max-width:240px;margin:0">
      <button onclick="addUser()">ساخت کاربر</button>
    </div>
    <div id="user-list"></div>
  </div>
</div>

<div id="toast" class="toast"></div>

<script>
const el = id => document.getElementById(id);
let profile = null;

function applyTheme(t){
  document.documentElement.setAttribute('data-theme', t);
  el('theme-btn').textContent = t === 'light' ? 'حالت شب' : 'حالت روز';
  try{ localStorage.setItem('cp_theme', t); }catch{}
}
function toggleTheme(){
  const cur = document.documentElement.getAttribute('data-theme') || 'dark';
  applyTheme(cur === 'dark' ? 'light' : 'dark');
}
(function initTheme(){
  let saved = null;
  try{ saved = localStorage.getItem('cp_theme'); }catch{}
  if(!saved && window.matchMedia && window.matchMedia('(prefers-color-scheme: light)').matches) saved = 'light';
  applyTheme(saved || 'dark');
})();

function fmtB(n){
  n = Number(n || 0);
  const u = ['B','KiB','MiB','GiB','TiB'];
  let i = 0;
  while(n >= 1024 && i < u.length - 1){ n /= 1024; i++; }
  return n.toFixed(i ? 2 : 0) + ' ' + u[i];
}
function toast(msg){
  const t = el('toast');
  t.textContent = msg;
  t.style.display = 'block';
  clearTimeout(window._tt);
  window._tt = setTimeout(() => t.style.display = 'none', 3200);
}
function showOut(txt){
  el('log-card').style.display = 'block';
  el('out-box').textContent = txt;
}
async function api(url, body){
  const opt = body
    ? {method:'POST', headers:{'Content-Type':'application/json','X-Requested-With':'fetch'}, body:JSON.stringify(body)}
    : {cache:'no-store'};
  const r = await fetch(url, opt);
  return r.json();
}
function copyText(id){
  const v = el(id).value || el(id).textContent;
  navigator.clipboard.writeText(v).then(() => toast('کپی شد.')).catch(() => { el(id).select(); document.execCommand('copy'); toast('کپی شد.'); });
}
function mkBtn(text, cls, fn){
  const b = document.createElement('button');
  b.type = 'button';
  b.className = cls;
  b.textContent = text;
  b.addEventListener('click', fn);
  return b;
}

async function tick(){
  try{
    const d = await api('/status');
    el('dot').className = 'dot';
    el('state').textContent = 'آنلاین';
    el('role-badge').textContent = d.role === 'upload' ? 'گره ایران (Upload)' : 'گره خارج (Exit)';
    el('users-card').style.display = d.role === 'upload' ? 'none' : 'block';
    el('ex-up').textContent = fmtB(d.upload_body_bytes);
    el('ex-dn').textContent = fmtB(d.download_body_bytes);
    el('ex-streams').textContent = (d.active_streams || 0) + ' فعال';
    el('ex-meta').textContent = `پذیرش کل: ${d.accepted_streams||0} | خطا: ${d.upstream_errors||0} | ردشده: ${d.busy_rejections||0}`;
    el('updated').textContent = new Date().toLocaleTimeString('fa-IR');
    if(!profile){
      const p = await api('/profiles');
      const sel = el('path');
      sel.innerHTML = '';
      (p.paths || []).sort().forEach(path => sel.add(new Option(path, path)));
      profile = p;
    }
  }catch{
    el('dot').className = 'dot off';
    el('state').textContent = 'قطع';
  }
  try{
    const ir = await api('/iran-status');
    if(!ir.error){
      el('ir-up').textContent = fmtB(ir.upload_body_bytes);
      el('ir-dn').textContent = fmtB(ir.download_body_bytes);
      el('ir-streams').textContent = (ir.active_streams || 0) + ' فعال';
      el('ir-meta').textContent = `متصل | پذیرش کل: ${ir.accepted_streams||0} | خطا: ${ir.upstream_errors||0}`;
    }else{
      el('ir-meta').textContent = 'آمار سرور ایران در دسترس نیست';
    }
  }catch{ el('ir-meta').textContent = 'آمار سرور ایران در دسترس نیست'; }
  try{
    const x = await api('/api/xui-stats');
    el('xui-up').textContent = fmtB(x.up);
    el('xui-dn').textContent = fmtB(x.down);
  }catch{}
}

async function loadPorts(){
  const d = await api('/api/ports');
  const box = el('port-list');
  box.textContent = '';
  for(const [k,v] of Object.entries(d.addrs || {})){
    const row = document.createElement('div');
    row.className = 'list-item';
    const s1 = document.createElement('span'); s1.className = 'mono'; s1.textContent = k;
    const s2 = document.createElement('span'); s2.className = 'mono'; s2.textContent = v;
    row.append(s1, s2);
    box.appendChild(row);
  }
  for(const [p,t] of Object.entries(d.routes || {})){
    const row = document.createElement('div');
    row.className = 'list-item';
    const s = document.createElement('span'); s.className = 'mono'; s.textContent = `${p} → ${t || 'relay'}`;
    row.append(s, mkBtn('حذف', 'sm danger', () => delRoute(p)));
    box.appendChild(row);
  }
  const sel = el('chg-field');
  const keys = Object.keys(d.addrs || {});
  if(keys.length){
    sel.innerHTML = '';
    keys.forEach(k => sel.add(new Option(k, k)));
  }
  if(!box.children.length){
    const m = document.createElement('div'); m.className = 'muted'; m.textContent = 'مسیری ثبت نشده است';
    box.appendChild(m);
  }
}

async function svc(action){
  const d = await api('/api/service', {action});
  toast(d.message || d.error || 'انجام شد');
  setTimeout(tick, 1200);
}
async function loadLogs(){
  const d = await api('/api/logs');
  showOut(d.logs || d.error || 'لاگی یافت نشد');
}
async function addRoute(){
  const path = el('add-path').value.trim();
  const port = el('add-lport').value.trim();
  const d = await api('/api/route/add', {path, port});
  toast(d.message || d.error);
  el('add-path').value = '';
  profile = null;
  loadPorts();
  tick();
}
async function delRoute(path){
  if(!confirm('مسیر ' + path + ' حذف شود؟')) return;
  const d = await api('/api/route/remove', {path});
  toast(d.message || d.error);
  profile = null;
  loadPorts();
  tick();
}
async function changePort(){
  const field = el('chg-field').value;
  const port = el('chg-port').value.trim();
  const d = await api('/api/port/change', {field, port});
  toast(d.message || d.error);
  loadPorts();
}
async function loadUsers(){
  const d = await api('/api/users');
  const box = el('user-list');
  box.textContent = '';
  (d.users || []).forEach(u => {
    const row = document.createElement('div');
    row.className = 'list-item';
    const nameEl = document.createElement('b'); nameEl.className = 'mono'; nameEl.textContent = u;
    const btns = document.createElement('div'); btns.className = 'btns';
    btns.append(
      mkBtn('لینک', 'sm', () => userLink(u)),
      mkBtn('JSON', 'sm sec', () => userJson(u)),
      mkBtn('حذف', 'sm danger', () => delUser(u))
    );
    row.append(nameEl, btns);
    box.appendChild(row);
  });
  if(!box.children.length){
    const m = document.createElement('div'); m.className = 'muted'; m.textContent = 'کاربری ثبت نشده است';
    box.appendChild(m);
  }
}
async function addUser(){
  const name = el('new-user').value.trim();
  if(!name) return;
  const d = await api('/api/users/add', {name});
  if(d.link) showOut(d.link);
  toast(d.error ? d.error : 'کاربر ساخته شد');
  el('new-user').value = '';
  loadUsers();
}
async function delUser(name){
  if(!confirm('کاربر ' + name + ' حذف شود؟')) return;
  const d = await api('/api/users/remove', {name});
  toast(d.message || d.error);
  loadUsers();
}
async function userLink(name){
  const d = await api('/api/users/link', {name});
  showOut(d.link || d.error || '');
}
async function userJson(name){
  const d = await api('/api/users/json', {name});
  showOut(d.json || d.error || '');
}

el('export').onsubmit = e => {
  e.preventDefault();
  if(!profile) return;
  const s = profile.stream || {}, t = s.tlsSettings || {}, h = s.xhttpSettings || {};
  if(!h.extra || !h.extra.downloadSettings || !h.extra.downloadSettings.xhttpSettings){
    toast('تنظیمات downloadSettings در پروفایل یافت نشد');
    return;
  }
  const extra = JSON.parse(JSON.stringify(h.extra));
  const path = el('path').value;
  extra.downloadSettings.xhttpSettings.path = path;
  const q = new URLSearchParams({
    encryption:'none', security:'tls', type:'xhttp', mode:h.mode,
    sni:t.serverName, fp:t.fingerprint, alpn:t.alpn.join(','), path, extra:JSON.stringify(extra)
  });
  el('uri').value = 'vless://' + el('uuid').value + '@' + profile.upload + '?' + q + '#CP-Tunnel';
  el('result').style.display = 'block';
  toast('لینک تولید شد');
};

tick();
setInterval(tick, 4000);
loadPorts();
loadUsers();
</script>
</body>
</html>
"""


def get_node_cfg():
    if not os.path.exists(NODE_JSON):
        return {}
    with open(NODE_JSON, "r", encoding="utf-8") as f:
        return json.load(f)


def atomic_write_json(path, data):
    d = os.path.dirname(path)
    fd, tmp_path = tempfile.mkstemp(prefix=".tmp-", dir=d)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(data, f, indent=2)
        os.replace(tmp_path, path)
    except Exception:
        if os.path.exists(tmp_path):
            os.unlink(tmp_path)
        raise


def is_port_free(port):
    port = int(port)
    for family, addr in ((socket.AF_INET, "0.0.0.0"), (socket.AF_INET6, "::")):
        try:
            s = socket.socket(family, socket.SOCK_STREAM)
        except OSError:
            continue
        try:
            if family == socket.AF_INET6:
                s.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 1)
            s.bind((addr, port))
        except OSError:
            return False
        finally:
            s.close()
    return True


def get_iran_status():
    with _iran_lock:
        now = time.time()
        if _iran_cache["data"] is not None and (now - _iran_cache["ts"]) < 3.0:
            return _iran_cache["data"]
        if not os.path.exists(CONFIG_PATH):
            return {"error": "iran_monitor.json not configured"}
        try:
            with open(CONFIG_PATH, "r", encoding="utf-8") as f:
                cfg = json.load(f)
            out = subprocess.check_output(
                [
                    "ssh",
                    "-i", cfg.get("key", "/etc/cp-tunnel/iran_stats_ed25519"),
                    "-p", str(cfg.get("port", 22)),
                    "-o", "BatchMode=yes",
                    "-o", "StrictHostKeyChecking=accept-new",
                    "-o", "UserKnownHostsFile=/etc/cp-tunnel/iran_known_hosts",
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
        cfg = get_node_cfg()
        routes = cfg.get("InboundRoutes") or {}
        ports = []
        for target in routes.values():
            if target and ":" in target:
                try:
                    ports.append(int(target.rsplit(":", 1)[1]))
                except ValueError:
                    pass
        conn = sqlite3.connect("file:/etc/x-ui/x-ui.db?mode=ro", uri=True, timeout=2)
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
    return bool(re.fullmatch(r"/[A-Za-z0-9._/-]{1,64}", val or "")) and ".." not in val


def valid_port(val):
    return str(val).isdigit() and 1 <= int(val) <= 65535


class DashProxyHandler(BaseHTTPRequestHandler):
    timeout = 15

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
        if route == "/":
            body = DASHBOARD_HTML.encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        if route == "/iran-status":
            return self.send_json(get_iran_status())
        if route == "/api/xui-stats":
            return self.send_json(get_xui_stats())
        if route == "/api/ports":
            cfg = get_node_cfg()
            addrs = {k: cfg[k] for k in ("PublicAddr", "UploadAddr", "DownloadAddr", "BackhaulAddr", "ListenAddr", "PublicListen", "BackListen") if cfg.get(k)}
            return self.send_json({"addrs": addrs, "routes": cfg.get("InboundRoutes") or {}})
        if route == "/api/logs":
            try:
                out = subprocess.check_output(["journalctl", "-u", "cp-tunnel", "-n", "40", "--no-pager"], text=True, stderr=subprocess.STDOUT)
                return self.send_json({"logs": out})
            except Exception as exc:
                return self.send_json({"error": str(exc)}, 500)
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

        self.send_response(status)
        self.send_header("Content-Type", ctype)
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def do_POST(self):
        if self.headers.get("X-Requested-With") != "fetch" or self.headers.get("Sec-Fetch-Site") == "cross-site":
            return self.send_json({"error": "CSRF check failed"}, 403)

        route = self.path.split("?")[0]
        try:
            data = self.read_json()
        except Exception:
            return self.send_json({"error": "Invalid JSON"}, 400)

        try:
            if route == "/api/service":
                act = data.get("action")
                if act not in ("restart", "start", "stop"):
                    return self.send_json({"error": "Invalid action"}, 400)
                if get_node_cfg().get("Role") == "exit":
                    subprocess.check_call(["systemctl", act, "cp-tunnel-core"])
                subprocess.check_call(["systemctl", act, "cp-tunnel"])
                return self.send_json({"message": f"Service {act} completed."})

            if route == "/api/route/add":
                path = data.get("path") or f"/connect/{secrets.token_hex(8)}"
                port = str(data.get("port") or "19101")
                if not valid_path(path) or not valid_port(port):
                    return self.send_json({"error": "Invalid path or port"}, 400)
                with _node_lock:
                    old_cfg = get_node_cfg()
                    subprocess.check_call([CPTUNNEL_BIN, "panel", "add", path, f"127.0.0.1:{port}"])
                    try:
                        subprocess.check_call(["systemctl", "restart", "cp-tunnel"])
                    except Exception as exc:
                        atomic_write_json(NODE_JSON, old_cfg)
                        subprocess.call(["systemctl", "restart", "cp-tunnel"])
                        return self.send_json({"error": f"Restart failed, rolled back: {exc}"}, 500)
                return self.send_json({"message": f"Added {path} -> 127.0.0.1:{port} & restarted cp-tunnel."})

            if route == "/api/route/remove":
                path = data.get("path", "")
                if not valid_path(path):
                    return self.send_json({"error": "Invalid path"}, 400)
                with _node_lock:
                    cfg = get_node_cfg()
                    routes = cfg.get("InboundRoutes") or {}
                    if path not in routes:
                        return self.send_json({"error": "Route not found"}, 404)
                    old_cfg = json.loads(json.dumps(cfg))
                    del routes[path]
                    cfg["InboundRoutes"] = routes
                    atomic_write_json(NODE_JSON, cfg)
                    try:
                        subprocess.check_call(["systemctl", "restart", "cp-tunnel"])
                    except Exception as exc:
                        atomic_write_json(NODE_JSON, old_cfg)
                        subprocess.call(["systemctl", "restart", "cp-tunnel"])
                        return self.send_json({"error": f"Restart failed, rolled back: {exc}"}, 500)
                return self.send_json({"message": f"Removed {path} & restarted cp-tunnel."})

            if route == "/api/port/change":
                field = data.get("field", "")
                port = str(data.get("port", ""))
                allowed_fields = ("PublicListen", "BackListen", "Upload", "Download", "Backhaul", "PublicAddr", "UploadAddr", "DownloadAddr", "BackhaulAddr", "ListenAddr")
                if field not in allowed_fields or not valid_port(port):
                    return self.send_json({"error": "Invalid field or port"}, 400)
                if not is_port_free(port):
                    return self.send_json({"error": f"Port {port} is already in use"}, 409)
                with _node_lock:
                    cfg = get_node_cfg()
                    val = cfg.get(field)
                    if not val or ":" not in str(val):
                        return self.send_json({"error": f"{field} not present in node.json"}, 400)
                    old_cfg = json.loads(json.dumps(cfg))
                    host = str(val).rsplit(":", 1)[0]
                    cfg[field] = f"{host}:{port}"
                    if field == "PublicListen":
                        paired = "Download" if cfg.get("Role") == "exit" else "Upload"
                        if cfg.get(paired) and ":" in str(cfg[paired]):
                            cfg[paired] = f"{str(cfg[paired]).rsplit(':', 1)[0]}:{port}"
                    elif field == "BackListen" and cfg.get("Backhaul") and ":" in str(cfg["Backhaul"]):
                        cfg["Backhaul"] = f"{str(cfg['Backhaul']).rsplit(':', 1)[0]}:{port}"
                    atomic_write_json(NODE_JSON, cfg)
                    try:
                        subprocess.check_call(["systemctl", "restart", "cp-tunnel"])
                    except Exception as exc:
                        atomic_write_json(NODE_JSON, old_cfg)
                        subprocess.call(["systemctl", "restart", "cp-tunnel"])
                        return self.send_json({"error": f"Restart failed, rolled back: {exc}"}, 500)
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
        except subprocess.CalledProcessError as exc:
            return self.send_json({"error": f"Command failed (exit {exc.returncode})"}, 500)
        except Exception as exc:
            return self.send_json({"error": str(exc)}, 500)


class DashServer(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True


if __name__ == "__main__":
    server = DashServer((LISTEN_HOST, LISTEN_PORT), DashProxyHandler)
    server.serve_forever()
