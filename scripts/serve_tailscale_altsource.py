#!/usr/bin/env python3
"""Build an unsigned ElysiumPlayer IPA and host a Tailscale-only AltSource feed.

Usage:
  python3 scripts/serve_tailscale_altsource.py              # build + update source.json + ensure server running
  python3 scripts/serve_tailscale_altsource.py --skip-build # update/serve existing latest IPA without rebuilding
  python3 scripts/serve_tailscale_altsource.py --stop       # stop the background Tailscale HTTP server
  python3 scripts/serve_tailscale_altsource.py --status     # print server status and URLs
"""

from __future__ import annotations

import argparse
import datetime as dt
import functools
import http.server
import json
import os
import pathlib
import re
import shutil
import signal
import socket
import subprocess
import sys
import urllib.parse

PROJECT_ROOT = pathlib.Path(__file__).resolve().parent.parent
SERVE_DIR = pathlib.Path.home() / ".local" / "share" / "elysium-altsource"
PID_FILE = SERVE_DIR / "server.pid"
LOG_FILE = SERVE_DIR / "server.log"
BUILD_LOG_FILE = SERVE_DIR / "build.log"
SOURCE_FILE = SERVE_DIR / "source.json"

BUNDLE_ID = "io.github.braineno.lyricforge"
APP_NAME = "Elysium Player"
DEFAULT_PORT = 8765


def get_tailscale_ip() -> str:
    res = subprocess.run(
        ["tailscale", "ip", "-4"],
        capture_output=True,
        text=True,
        check=False,
    )
    if res.returncode == 0:
        for line in res.stdout.splitlines():
            ip = line.strip()
            if ip.startswith("100."):
                return ip
    raise RuntimeError("无法获取 Tailscale IPv4，请确认 Tailscale 已连接。")


def read_pubspec_version() -> str:
    pubspec = (PROJECT_ROOT / "pubspec.yaml").read_text(encoding="utf-8")
    match = re.search(r"^version:\s*([0-9]+\.[0-9]+\.[0-9]+)", pubspec, re.M)
    if not match:
        raise RuntimeError("无法从 pubspec.yaml 解析 version")
    return match.group(1)


def is_pid_running(pid: int) -> bool:
    try:
        os.kill(pid, 0)
        return True
    except OSError:
        return False


def stop_server() -> None:
    if not PID_FILE.exists():
        print("Tailscale AltSource 服务未运行。")
        return
    pid = int(PID_FILE.read_text(encoding="utf-8").strip())
    if is_pid_running(pid):
        os.kill(pid, signal.SIGTERM)
        print(f"已停止服务 (PID {pid})。")
    else:
        print(f"PID {pid} 已退出。")
    PID_FILE.unlink(missing_ok=True)


def run_internal_server(ip: str, port: int) -> None:
    SERVE_DIR.mkdir(parents=True, exist_ok=True)
    handler = functools.partial(
        http.server.SimpleHTTPRequestHandler,
        directory=str(SERVE_DIR),
    )
    class QuietServer(http.server.ThreadingHTTPServer):
        allow_reuse_address = True

    with QuietServer((ip, port), handler) as httpd:
        print(f"Serving {SERVE_DIR} strictly on http://{ip}:{port}/", flush=True)
        httpd.serve_forever()


def ensure_server_running(ip: str, port: int) -> int:
    SERVE_DIR.mkdir(parents=True, exist_ok=True)
    if PID_FILE.exists():
        old_pid = int(PID_FILE.read_text(encoding="utf-8").strip())
        if is_pid_running(old_pid):
            # Verify it is actually listening on the port
            with socket.socket() as s:
                s.settimeout(0.5)
                if s.connect_ex((ip, port)) == 0:
                    return old_pid
            os.kill(old_pid, signal.SIGTERM)
        PID_FILE.unlink(missing_ok=True)

    log_fp = open(LOG_FILE, "a", encoding="utf-8")
    proc = subprocess.Popen(
        [
            sys.executable,
            str(pathlib.Path(__file__).resolve()),
            "--_serve-internal",
            "--ip",
            ip,
            "--port",
            str(port),
        ],
        stdout=log_fp,
        stderr=subprocess.STDOUT,
        start_new_session=True,
    )
    PID_FILE.write_text(str(proc.pid), encoding="utf-8")
    return proc.pid


def find_newest_ipa(directory: pathlib.Path) -> pathlib.Path | None:
    ipas = list(directory.glob("*.ipa"))
    if not ipas:
        return None
    ipas.sort(key=lambda p: p.stat().st_mtime, reverse=True)
    return ipas[0]


def write_source_json(
    ip: str,
    port: int,
    ipa_path: pathlib.Path,
    version: str,
    build_number: str,
    note: str,
    base_url: str | None = None,
) -> dict:
    resolved_base_url = (base_url or f"http://{ip}:{port}").rstrip("/")
    now_iso = dt.datetime.now(dt.timezone(dt.timedelta(hours=8))).isoformat(timespec="seconds")
    download_url = f"{resolved_base_url}/{urllib.parse.quote(ipa_path.name)}"
    source_url = f"{resolved_base_url}/source.json"
    size = ipa_path.stat().st_size

    payload = {
        "name": "Elysium Player (Tailscale Dev)",
        "identifier": f"{BUNDLE_ID}.tailscale-dev",
        "subtitle": "Tailscale 内网直连测试源",
        "sourceURL": source_url,
        "apps": [
            {
                "name": APP_NAME,
                "bundleIdentifier": BUNDLE_ID,
                "developerName": "BrainEno",
                "subtitle": "本地音乐与歌词播放器（Tailscale 测试版）",
                "localizedDescription": "Local-first music playback, lyric editing, and Media Hub.",
                "tintColor": "9C7CF8",
                "versions": [
                    {
                        "version": version,
                        "buildVersion": build_number,
                        "date": now_iso,
                        "downloadURL": download_url,
                        "size": size,
                        "localizedDescription": note,
                    }
                ],
                "appPermissions": {
                    "entitlements": [],
                    "privacy": {},
                },
            }
        ],
    }
    SOURCE_FILE.write_text(
        json.dumps(payload, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
    )
    return payload


def print_links(
    ip: str,
    port: int,
    ipa_name: str | None = None,
    base_url: str | None = None,
) -> None:
    resolved_base_url = (base_url or f"http://{ip}:{port}").rstrip("/")
    source_url = f"{resolved_base_url}/source.json"
    encoded = urllib.parse.quote(source_url, safe="")
    lc_link = f"livecontainer://sources?url={encoded}"
    print(f"\nLiveContainer 一键订阅源链接:\n  {lc_link}")
    print(f"AltSource JSON 地址:\n  {source_url}")
    if ipa_name:
        print(f"IPA 直链（备用 Install from URL）:\n  {resolved_base_url}/{urllib.parse.quote(ipa_name)}")


def main() -> int:
    parser = argparse.ArgumentParser(description="ElysiumPlayer Tailscale AltSource helper")
    parser.add_argument("--skip-build", action="store_true", help="跳过重新打包，直接使用现有最新 IPA")
    parser.add_argument("--stop", action="store_true", help="停止后台 HTTP 服务")
    parser.add_argument("--status", action="store_true", help="查看服务状态与链接")
    parser.add_argument("--port", type=int, default=DEFAULT_PORT)
    parser.add_argument("--base-url", type=str, default="", help="外部 HTTPS 基准地址（例如 https://beckimac.tail264bec.ts.net:8765）")
    parser.add_argument("--note", type=str, default="", help="本次更新说明")
    parser.add_argument("--_serve-internal", action="store_true", help=argparse.SUPPRESS)
    parser.add_argument("--ip", type=str, default="", help=argparse.SUPPRESS)
    args = parser.parse_args()

    if args._serve_internal:
        run_internal_server(args.ip, args.port)
        return 0

    if args.stop:
        stop_server()
        return 0

    ip = get_tailscale_ip()

    base_url = args.base_url.strip() or None

    if args.status:
        pid = int(PID_FILE.read_text(encoding="utf-8").strip()) if PID_FILE.exists() else None
        running = bool(pid and is_pid_running(pid))
        print(f"Tailscale IP: {ip}:{args.port}")
        print(f"Server running: {running} (PID={pid})")
        ipa = find_newest_ipa(SERVE_DIR)
        print_links(ip, args.port, ipa.name if ipa else None, base_url=base_url)
        return 0

    SERVE_DIR.mkdir(parents=True, exist_ok=True)
    version = read_pubspec_version()
    now_tag = dt.datetime.now().strftime("%Y%m%d%H%M")

    if not args.skip_build:
        print(f"开始构建 unsigned IPA: v{version} (build {now_tag}) ...")
        res = subprocess.run(
            [
                "bash",
                str(PROJECT_ROOT / "scripts" / "build_ios_ipa.sh"),
                "--mode",
                "unsigned",
                "--build-name",
                version,
                "--build-number",
                now_tag,
                "--output-dir",
                str(SERVE_DIR),
            ],
            cwd=str(PROJECT_ROOT),
            check=False,
        )
        if res.returncode != 0:
            return res.returncode

    newest = find_newest_ipa(SERVE_DIR)
    if newest is None:
        # Fallback: copy from build/ios/ipa if present
        fallback = find_newest_ipa(PROJECT_ROOT / "build" / "ios" / "ipa")
        if fallback is None:
            print("错误：未找到任何 IPA 文件。", file=sys.stderr)
            return 1
        target = SERVE_DIR / f"ElysiumPlayer-{version}-{now_tag}.ipa"
        shutil.copy2(fallback, target)
        newest = target
    else:
        # Rename to a clean versioned filename so cache-busting works cleanly
        desired = SERVE_DIR / f"ElysiumPlayer-{version}-{now_tag}.ipa"
        if newest != desired and not args.skip_build:
            newest.replace(desired)
            newest = desired

    # Prune old IPAs keeping only the 2 newest to save disk space
    ipas = sorted(SERVE_DIR.glob("*.ipa"), key=lambda p: p.stat().st_mtime, reverse=True)
    for old_ipa in ipas[2:]:
        old_ipa.unlink(missing_ok=True)

    note = args.note or f"Tailscale 开发测试版 {version} ({now_tag})"
    write_source_json(ip, args.port, newest, version, now_tag, note, base_url=base_url)
    pid = ensure_server_running(ip, args.port)
    print(f"服务已就绪 (PID {pid})，IPA: {newest.name} ({newest.stat().st_size / (1024*1024):.2f} MB)")
    print_links(ip, args.port, newest.name, base_url=base_url)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
