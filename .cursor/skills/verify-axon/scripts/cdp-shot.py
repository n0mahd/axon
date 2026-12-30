#!/usr/bin/env python3
"""Minimal stdlib-only CDP screenshot capture helper for verify-axon.

Connects to an isolated Chromium CDP port on 127.0.0.1, finds the first page
target (optionally matching a URL substring), performs a minimal RFC 6455
WebSocket handshake, invokes Page.captureScreenshot, and writes the PNG.
"""

from __future__ import annotations

import argparse
import base64
import json
import os
import socket
import struct
import sys
import urllib.parse
import urllib.request
from pathlib import Path


def recv_exact(sock: socket.socket, n: int) -> bytes:
    buf = bytearray()
    while len(buf) < n:
        chunk = sock.recv(n - len(buf))
        if not chunk:
            raise RuntimeError("unexpected EOF from CDP WebSocket")
        buf.extend(chunk)
    return bytes(buf)


def ws_send_text(sock: socket.socket, text: str) -> None:
    payload = text.encode("utf-8")
    mask = os.urandom(4)
    header = bytearray([0x81])
    n = len(payload)
    if n < 126:
        header.append(0x80 | n)
    elif n < 65536:
        header.append(0x80 | 126)
        header.extend(struct.pack("!H", n))
    else:
        header.append(0x80 | 127)
        header.extend(struct.pack("!Q", n))
    header.extend(mask)
    masked = bytes(b ^ mask[i % 4] for i, b in enumerate(payload))
    sock.sendall(bytes(header) + masked)


def ws_recv_frame(sock: socket.socket) -> tuple[int, bytes]:
    b1, b2 = recv_exact(sock, 2)
    opcode = b1 & 0x0F
    masked = bool(b2 & 0x80)
    length = b2 & 0x7F
    if length == 126:
        length = struct.unpack("!H", recv_exact(sock, 2))[0]
    elif length == 127:
        length = struct.unpack("!Q", recv_exact(sock, 8))[0]
    mask = recv_exact(sock, 4) if masked else b""
    payload = recv_exact(sock, length)
    if masked:
        payload = bytes(b ^ mask[i % 4] for i, b in enumerate(payload))
    return opcode, payload


def main() -> int:
    parser = argparse.ArgumentParser(description="Capture PNG screenshot over localhost CDP")
    parser.add_argument("--cdp-port", type=int, required=True)
    parser.add_argument("--out", required=True)
    parser.add_argument("--url-contains", default="")
    args = parser.parse_args()

    with urllib.request.urlopen(f"http://127.0.0.1:{args.cdp_port}/json/list", timeout=5) as resp:
        targets = json.loads(resp.read().decode("utf-8"))

    target = None
    for t in targets:
        if t.get("type") != "page":
            continue
        if args.url_contains and args.url_contains not in t.get("url", ""):
            continue
        if t.get("webSocketDebuggerUrl"):
            target = t
            break

    if not target:
        print("cdp-shot: no matching page target found", file=sys.stderr)
        return 1

    ws_url = urllib.parse.urlparse(target["webSocketDebuggerUrl"])
    host = ws_url.hostname or "127.0.0.1"
    port = ws_url.port or args.cdp_port
    path = ws_url.path or "/"
    if ws_url.query:
        path += "?" + ws_url.query

    sock = socket.create_connection((host, port), timeout=10)
    try:
        key = base64.b64encode(os.urandom(16)).decode("ascii")
        req = (
            f"GET {path} HTTP/1.1\r\n"
            f"Host: {host}:{port}\r\n"
            f"Upgrade: websocket\r\n"
            f"Connection: Upgrade\r\n"
            f"Sec-WebSocket-Key: {key}\r\n"
            f"Sec-WebSocket-Version: 13\r\n\r\n"
        )
        sock.sendall(req.encode("ascii"))
        hdr = bytearray()
        while b"\r\n\r\n" not in hdr:
            chunk = sock.recv(1024)
            if not chunk:
                raise RuntimeError("EOF during WS handshake")
            hdr.extend(chunk)
        if b"101" not in hdr.split(b"\r\n", 1)[0]:
            raise RuntimeError(f"WS handshake rejected: {hdr[:120]!r}")

        # Handle any bytes already buffered after HTTP headers
        extra_idx = hdr.index(b"\r\n\r\n") + 4
        if extra_idx < len(hdr):
            raise RuntimeError("unexpected trailing bytes after WS handshake")

        ws_send_text(
            sock,
            json.dumps(
                {
                    "id": 1,
                    "method": "Page.captureScreenshot",
                    "params": {"format": "png"},
                }
            ),
        )

        while True:
            opcode, payload = ws_recv_frame(sock)
            if opcode == 0x8:
                raise RuntimeError("CDP WebSocket closed before screenshot response")
            if opcode != 0x1:
                continue
            msg = json.loads(payload.decode("utf-8"))
            if msg.get("id") == 1:
                if "error" in msg:
                    raise RuntimeError(f"CDP error: {msg['error']}")
                data_b64 = msg.get("result", {}).get("data", "")
                if not data_b64:
                    raise RuntimeError("empty screenshot data from CDP")
                out_path = Path(args.out)
                out_path.parent.mkdir(parents=True, exist_ok=True)
                raw_png = base64.b64decode(data_b64)
                out_path.write_bytes(raw_png)
                print(f"{out_path} ({len(raw_png)} bytes)")
                return 0
    finally:
        sock.close()


if __name__ == "__main__":
    sys.exit(main())
