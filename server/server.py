#!/usr/bin/env python3
"""HelloRC 局域网控制服务（仅用 Python 标准库，无任何依赖）。

接口（全部 JSON，不含 HTML）：
  GET  /               服务自检信息 + 已注册设备列表（JSON）
  GET  /api/ui/<id>    返回 configs/<id>.json；不存在返回 404 + 提示
  POST /api/cmd/<id>   接收 {"action": "...", "value": ...}，打印/转发到硬件
  OPTIONS *            CORS 预检

启动：
  python3 server.py [端口]     # 默认 8080，绑定 0.0.0.0
"""

import json
import re
import socket
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

BASE_DIR = Path(__file__).resolve().parent
CONFIG_DIR = BASE_DIR / "configs"
HOST = "0.0.0.0"
DEFAULT_PORT = 8080

UI_RE = re.compile(r"^/api/ui/([A-Za-z0-9_.-]+)$")
CMD_RE = re.compile(r"^/api/cmd/([A-Za-z0-9_.-]+)$")


class Handler(BaseHTTPRequestHandler):
    server_version = "HelloRC/1.0"

    # ---------- 通用响应 ----------

    def _cors(self):
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
        self.send_header("Access-Control-Allow-Headers", "Content-Type")

    def _send_json(self, status: int, obj: dict, extra_headers: dict | None = None):
        body = json.dumps(obj, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self._cors()
        for k, v in (extra_headers or {}).items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(body)

    # ---------- 路由 ----------

    def do_OPTIONS(self):
        self.send_response(204)
        self._cors()
        self.send_header("Content-Length", "0")
        self.end_headers()

    def do_GET(self):
        path = self.path.split("?", 1)[0]

        if path in ("/", "/index.json"):
            devices = sorted(p.stem for p in CONFIG_DIR.glob("*.json"))
            return self._send_json(200, {
                "service": "HelloRC",
                "devices": devices,
                "endpoints": {
                    "ui": "GET /api/ui/<id>",
                    "cmd": "POST /api/cmd/<id>  body={\"action\": \"...\", \"value\": ...}",
                },
            })

        m = UI_RE.match(path)
        if not m:
            return self._send_json(404, {"error": "not found", "path": self.path})

        device_id = m.group(1)
        cfg_path = CONFIG_DIR / f"{device_id}.json"
        if not cfg_path.is_file():
            return self._send_json(404, {
                "error": f"unknown device '{device_id}'",
                "hint": f"请先在 configs/ 下创建 {device_id}.json 再试",
            })

        try:
            data = cfg_path.read_bytes()
            json.loads(data)  # 顺手校验 JSON 合法性
        except OSError as exc:
            return self._send_json(500, {"error": f"read failed: {exc}"})
        except json.JSONDecodeError as exc:
            return self._send_json(500, {"error": f"invalid JSON in {cfg_path.name}: {exc}"})

        self.send_response(200)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self._cors()
        self.end_headers()
        self.wfile.write(data)

    def do_POST(self):
        path = self.path.split("?", 1)[0]
        m = CMD_RE.match(path)
        if not m:
            return self._send_json(404, {"error": "not found", "path": self.path})

        device_id = m.group(1)
        try:
            length = int(self.headers.get("Content-Length") or 0)
            raw = self.rfile.read(length) if length > 0 else b"{}"
            payload = json.loads(raw)
            if not isinstance(payload, dict):
                raise ValueError("body 必须是 JSON 对象")
        except (ValueError, json.JSONDecodeError) as exc:
            return self._send_json(400, {"error": f"invalid body: {exc}"})

        action = payload.get("action")
        value = payload.get("value")
        if not isinstance(action, str) or not action:
            return self._send_json(400, {"error": "missing 'action' (string)"})

        # 打印收到的命令 —— 这就是"服务端终端收到命令"的验证点
        print(f"[CMD] device={device_id} action={action} value={value!r}", flush=True)

        # ==== 在这里把命令转发到真实硬件 ====
        # 例：subprocess.run(["ampcli", device_id, action, str(value)])
        # 例：写串口 / MQTT / 厂商 SDK ...

        return self._send_json(200, {
            "ok": True, "device": device_id, "action": action, "value": value,
        })


def lan_ip() -> str:
    """尽力拿到本机局域网 IPv4（不真的发包）。"""
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        s.connect(("8.8.8.8", 80))
        return s.getsockname()[0]
    except OSError:
        return "127.0.0.1"
    finally:
        s.close()


def main():
    port = DEFAULT_PORT
    if len(sys.argv) > 1:
        try:
            port = int(sys.argv[1])
        except ValueError:
            print(f"端口参数无效：{sys.argv[1]}")
            sys.exit(1)

    CONFIG_DIR.mkdir(parents=True, exist_ok=True)

    httpd = ThreadingHTTPServer((HOST, port), Handler)
    httpd.daemon_threads = True

    ip = lan_ip()
    print("=" * 56)
    print(f"HelloRC 服务已启动，监听 {HOST}:{port}")
    print(f"  自检:       http://{ip}:{port}/")
    print(f"  UI 接口:    GET  http://{ip}:{port}/api/ui/amp01")
    print(f"  命令接口:   POST http://{ip}:{port}/api/cmd/amp01")
    print(f"  配置目录:   {CONFIG_DIR}")
    print("  Ctrl+C 停止")
    print("=" * 56)

    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        print("\n已停止")
    finally:
        httpd.server_close()


if __name__ == "__main__":
    main()
