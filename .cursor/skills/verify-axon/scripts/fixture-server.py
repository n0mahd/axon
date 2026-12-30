#!/usr/bin/env python3
"""Isolated HTTP fixture server for verify-axon end-to-end verification.

Serves a realistic multi-state interactive web app with zero external deps:
- Navigation landmark (for --collapse-nav)
- Interactive form with inputs, <select>, checkbox, submit, and live status region
- Dynamic modal overlay (for occlusion, --force, and `if @ref click`)
- Table with row-prepend action (for stale_shifted guarded ref testing)
- Delayed async reveal (for `wait` and settle testing)
- Uncaught JS error + failing /api/fail triggers (for passive telemetry)
- 60-item catalog list (for --budget, --range, --focus, and truncation)
"""

from __future__ import annotations

import argparse
import json
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

INDEX_HTML = """<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <title>Axon Verification Workbench</title>
  <style>
    body { font-family: system-ui, sans-serif; margin: 0; padding: 16px; color: #111; background: #fafafa; }
    nav { display: flex; gap: 12px; padding: 10px 14px; background: #e9ecef; border-radius: 6px; margin-bottom: 16px; }
    nav a { color: #0b5ed7; text-decoration: none; font-weight: 600; }
    main { max-width: 960px; margin: 0 auto; }
    section { background: #fff; border: 1px solid #ddd; border-radius: 8px; padding: 16px; margin-bottom: 16px; position: relative; }
    .row { display: flex; gap: 10px; align-items: center; margin: 8px 0; flex-wrap: wrap; }
    label { font-weight: 600; }
    input[type="text"], select { padding: 6px 8px; border: 1px solid #bbb; border-radius: 4px; }
    button { padding: 7px 12px; border: 1px solid #0b5ed7; background: #0b5ed7; color: #fff; border-radius: 4px; cursor: pointer; }
    button.secondary { background: #fff; color: #0b5ed7; }
    table { width: 100%; border-collapse: collapse; margin-top: 8px; }
    th, td { text-align: left; border-bottom: 1px solid #eee; padding: 6px 8px; }
    #modal-backdrop {
      display: none;
      position: fixed;
      inset: 0;
      background: rgba(0, 0, 0, 0.55);
      z-index: 1000;
      align-items: center;
      justify-content: center;
    }
    #modal-backdrop.open { display: flex; }
    #modal-dialog {
      background: #fff;
      padding: 24px;
      border-radius: 10px;
      min-width: 340px;
      box-shadow: 0 12px 32px rgba(0, 0, 0, 0.25);
    }
    #status-banner { padding: 8px 12px; background: #eef6ff; border-radius: 4px; margin-top: 10px; }
    #catalog-list { max-height: 240px; overflow-y: auto; padding-left: 18px; }
    #catalog-list li { margin: 4px 0; }
  </style>
</head>
<body>
  <nav aria-label="Primary navigation">
    <a href="#tokens" aria-current="page">Tokens</a>
    <a href="#deployments">Deployments</a>
    <a href="#telemetry">Telemetry</a>
    <a href="#catalog">Catalog</a>
    <a href="#docs">Docs</a>
  </nav>

  <main>
    <h1>Axon Verification Workbench</h1>
    <p>Deterministic local target for verifying axon CLI, axond daemon, and CDP driver.</p>

    <section id="tokens" aria-label="API Tokens">
      <h2>Create API Token</h2>
      <form id="token-form">
        <div class="row">
          <label for="env-name">Environment Name</label>
          <input id="env-name" name="envName" type="text" placeholder="Environment Name" />
          <label for="scope-select">Access Scope</label>
          <select id="scope-select" aria-label="Access Scope">
            <option value="read">read</option>
            <option value="write">write</option>
            <option value="admin">admin</option>
          </select>
          <label>
            <input id="audit-check" type="checkbox" aria-label="Enable Audit Log" />
            Enable Audit Log
          </label>
        </div>
        <div class="row">
          <button id="create-token-btn" type="submit">Create Token</button>
          <button id="open-modal-btn" type="button" class="secondary">Open Modal</button>
          <button id="prepend-row-btn" type="button" class="secondary">Prepend Row</button>
        </div>
      </form>
      <div id="status-banner" role="status">Ready</div>

      <table id="token-table" aria-label="Active Tokens">
        <thead>
          <tr><th>Name</th><th>Scope</th><th>Action</th></tr>
        </thead>
        <tbody id="token-tbody">
          <tr data-row-key="row-prod">
            <td>production</td>
            <td>read</td>
            <td><button type="button" class="revoke-btn" data-name="production">Revoke production</button></td>
          </tr>
          <tr data-row-key="row-dev">
            <td>development</td>
            <td>write</td>
            <td><button type="button" class="revoke-btn" data-name="development">Revoke development</button></td>
          </tr>
        </tbody>
      </table>
    </section>

    <section id="telemetry" aria-label="Telemetry and Async">
      <h2>Async Settle and Telemetry</h2>
      <div class="row">
        <button id="async-btn" type="button">Trigger Async Reveal</button>
        <button id="js-err-btn" type="button" class="secondary">Trigger JS Error</button>
        <button id="net-err-btn" type="button" class="secondary">Trigger Failing Request</button>
      </div>
      <div id="async-output" role="status">Waiting for trigger</div>
    </section>

    <section id="catalog" aria-label="Catalog Items">
      <h2>Catalog Items</h2>
      <ul id="catalog-list"></ul>
    </section>
  </main>

  <div id="modal-backdrop">
    <div id="modal-dialog" role="dialog" aria-label="Blocking Confirmation Modal">
      <h2>Blocking Modal Active</h2>
      <p>This modal occludes controls behind it until dismissed.</p>
      <button id="dismiss-modal-btn" type="button">Dismiss Modal</button>
    </div>
  </div>

  <script>
    const statusBanner = document.getElementById('status-banner');
    const tokenTbody = document.getElementById('token-tbody');
    let prependedCount = 0;

    document.getElementById('token-form').addEventListener('submit', (e) => {
      e.preventDefault();
      const name = document.getElementById('env-name').value.trim() || 'unnamed';
      const scope = document.getElementById('scope-select').value;
      const audit = document.getElementById('audit-check').checked ? 'audit=on' : 'audit=off';
      statusBanner.textContent = `Token created: ${name} (${scope}, ${audit})`;
      const tr = document.createElement('tr');
      tr.setAttribute('data-row-key', `row-${name}`);
      tr.innerHTML = `<td>${name}</td><td>${scope}</td><td><button type="button" class="revoke-btn" data-name="${name}">Revoke ${name}</button></td>`;
      tokenTbody.appendChild(tr);
    });

    tokenTbody.addEventListener('click', (e) => {
      const btn = e.target.closest('.revoke-btn');
      if (!btn) return;
      const name = btn.getAttribute('data-name');
      statusBanner.textContent = `Revoked token: ${name}`;
      btn.closest('tr').remove();
    });

    document.getElementById('open-modal-btn').addEventListener('click', () => {
      document.getElementById('modal-backdrop').classList.add('open');
      statusBanner.textContent = 'Modal opened';
    });

    document.getElementById('dismiss-modal-btn').addEventListener('click', () => {
      document.getElementById('modal-backdrop').classList.remove('open');
      statusBanner.textContent = 'Modal dismissed';
    });

    document.getElementById('prepend-row-btn').addEventListener('click', () => {
      prependedCount += 1;
      const name = `shifted-${prependedCount}`;
      const tr = document.createElement('tr');
      tr.setAttribute('data-row-key', `row-${name}`);
      tr.innerHTML = `<td>${name}</td><td>admin</td><td><button type="button" class="revoke-btn" data-name="${name}">Revoke ${name}</button></td>`;
      tokenTbody.prepend(tr);
      statusBanner.textContent = `Prepended row: ${name}`;
    });

    document.getElementById('async-btn').addEventListener('click', () => {
      const out = document.getElementById('async-output');
      out.textContent = 'Loading async payload...';
      setTimeout(() => {
        out.textContent = 'Async payload ready';
      }, 400);
    });

    document.getElementById('js-err-btn').addEventListener('click', () => {
      setTimeout(() => {
        throw new Error('axon-verify-js-error');
      }, 10);
    });

    document.getElementById('net-err-btn').addEventListener('click', () => {
      fetch('/api/fail').then((r) => {
        document.getElementById('async-output').textContent = `Network status: ${r.status}`;
      });
    });

    const catalog = document.getElementById('catalog-list');
    for (let i = 1; i <= 60; i++) {
      const li = document.createElement('li');
      const code = String(i).padStart(2, '0');
      li.setAttribute('data-row-key', `item-${code}`);
      li.innerHTML = `Catalog Item ${code} <button type="button">Inspect ${code}</button>`;
      catalog.appendChild(li);
    }
  </script>
</body>
</html>
"""


class FixtureHandler(BaseHTTPRequestHandler):
    def log_message(self, format: str, *args: object) -> None:
        return

    def _send(self, code: int, body: bytes, content_type: str) -> None:
        self.send_response(code)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self) -> None:
        if self.path in ("/", "/index.html"):
            self._send(200, INDEX_HTML.encode("utf-8"), "text/html; charset=utf-8")
        elif self.path == "/health":
            self._send(200, b"ok\n", "text/plain; charset=utf-8")
        elif self.path == "/api/fail":
            payload = json.dumps({"error": "intentional_verify_failure"}).encode("utf-8")
            self._send(500, payload, "application/json")
        elif self.path == "/api/slow":
            time.sleep(0.35)
            payload = json.dumps({"status": "slow_ok"}).encode("utf-8")
            self._send(200, payload, "application/json")
        else:
            self._send(404, b"not found\n", "text/plain; charset=utf-8")


def main() -> int:
    parser = argparse.ArgumentParser(description="verify-axon local HTTP fixture server")
    parser.add_argument("--port", type=int, default=0, help="Port to bind (0 for ephemeral)")
    parser.add_argument("--port-file", type=str, default="", help="Write bound port to this file")
    args = parser.parse_args()

    server = ThreadingHTTPServer(("127.0.0.1", args.port), FixtureHandler)
    bound_port = server.server_address[1]
    if args.port_file:
        Path(args.port_file).write_text(f"{bound_port}\n", encoding="utf-8")
    print(f"READY http://127.0.0.1:{bound_port}/", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
