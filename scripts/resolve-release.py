#!/usr/bin/env python3
"""解析 VirtuaMesh 官方下载页数据接口，输出服务端安装包的绝对地址。

数据源：https://api.virtuamesh.com/client/download/releases
  - 返回 {"latest": {"version": "...", "files": [{"platform","arch","filePath","fileSize"}...]}}
  - filePath 是绝对 URL（对象存储），**版本号目录不一定等于 latest.version**，
    所以必须直接使用 filePath，不能自己拼 https://.../<version>/<file>。

用法：
  python3 scripts/resolve-release.py                 # 输出 GitHub Actions outputs
  python3 scripts/resolve-release.py --json          # 输出 JSON（本地调试）
  python3 scripts/resolve-release.py --hash          # 额外下载并计算 sha256
  python3 scripts/resolve-release.py --version 1.0.20261122.222600 --hash
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import sys

import urllib.error
import urllib.request

API_URL = "https://api.virtuamesh.com/client/download/releases"
DOWNLOAD_ROOT = "https://download.virtuamesh.com/upload/download"
SERVER_FILE = "virtuamesh-server-linux-x64.tar.gz"
WEB_FILE = "virtuamesh-server-web.zip"
UA = "virtuamesh-docker-build/1.0 (+https://github.com/virtuamesh/virtuamesh-server)"


def fetch_json(url: str) -> dict:
    req = urllib.request.Request(url, headers={"User-Agent": UA, "Accept": "application/json"})
    with urllib.request.urlopen(req, timeout=30) as resp:
        return json.loads(resp.read().decode("utf-8"))


def url_exists(url: str) -> bool:
    """探测文件是否存在。

    不用 HEAD：对象存储/CDN 在 CI 出口常对 HEAD 返回 403/405 或直接断开，
    本地能通、runner 上失败的情况真实发生过。改用 Range GET（只取 1 字节），
    200/206 都算存在，对 CDN 更友好。
    """
    req = urllib.request.Request(url, headers={"User-Agent": UA, "Range": "bytes=0-0"})
    try:
        with urllib.request.urlopen(req, timeout=25) as resp:
            return resp.status in (200, 206)
    except urllib.error.HTTPError as exc:
        return exc.code in (200, 206)
    except Exception:
        return False


def sha256_of(url: str) -> str:
    digest = hashlib.sha256()
    req = urllib.request.Request(url, headers={"User-Agent": UA})
    with urllib.request.urlopen(req, timeout=180) as resp:
        while True:
            chunk = resp.read(1024 * 1024)
            if not chunk:
                break
            digest.update(chunk)
    return digest.hexdigest()


def pick(files: list[dict], suffix: str) -> str | None:
    for item in files:
        path = (item.get("filePath") or "").strip()
        if path.endswith("/" + suffix):
            return path
    return None


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--version", default="", help="强制指定版本（默认取下载页最新）")
    parser.add_argument("--json", action="store_true", help="输出 JSON 而不是 Actions outputs")
    parser.add_argument("--hash", action="store_true", help="下载服务端包并计算 sha256")
    args = parser.parse_args()

    try:
        payload = fetch_json(API_URL)
    except (urllib.error.URLError, TimeoutError, json.JSONDecodeError) as exc:
        print(f"ERROR: 下载页数据接口不可用: {exc}", file=sys.stderr)
        return 1

    latest = payload.get("latest") or {}
    files = latest.get("files") or []
    version = args.version.strip() or (latest.get("version") or "").strip()
    if not version:
        print("ERROR: 接口未返回版本号", file=sys.stderr)
        return 1

    server_url = pick(files, SERVER_FILE)
    web_url = pick(files, WEB_FILE)

    # 手动钉版本时，接口只给最新一版的 filePath，只能按约定路径拼（并做可用性探测）
    if args.version:
        pinned_root = f"{DOWNLOAD_ROOT}/{args.version}"
        candidate = f"{pinned_root}/{SERVER_FILE}"
        if url_exists(candidate):
            server_url = candidate
            candidate_web = f"{pinned_root}/{WEB_FILE}"
            if url_exists(candidate_web):
                web_url = candidate_web
        if not server_url:
            print(f"ERROR: 版本 {args.version} 没有可用的服务端包", file=sys.stderr)
            return 1

    if not server_url:
        print("ERROR: 下载页没有 linux-x64 服务端包（官方未发布该架构）", file=sys.stderr)
        return 1

    digest = sha256_of(server_url) if args.hash else ""

    result = {
        "version": version,
        "server_url": server_url,
        "web_url": web_url or "",
        "sha256": digest,
    }

    if args.json:
        print(json.dumps(result, ensure_ascii=False, indent=2))
        return 0

    out = os.environ.get("GITHUB_OUTPUT")
    lines = [f"{k}={v}" for k, v in result.items()]
    if out:
        with open(out, "a", encoding="utf-8") as fh:
            fh.write("\n".join(lines) + "\n")
    else:
        print("\n".join(lines))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
