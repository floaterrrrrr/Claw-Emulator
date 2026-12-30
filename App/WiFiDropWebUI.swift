// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

enum WiFiDropWebUI {
    static let clawMarkSVGPath = "M .682 .002 C .355 -.012 .105 .176 0 .456 C .105 .268 .261 .158 .425 .096 C .292 .257 .195 .447 .161 .668 C .274 .488 .449 .356 .650 .290 C .494 .452 .373 .655 .306 .834 C .465 .658 .649 .558 .854 .554 C .794 .672 .539 .769 .472 1 C .607 .735 .941 .685 .998 .498 C .809 .474 .658 .520 .500 .582 C .600 .397 .770 .270 .969 .175 C .732 .172 .516 .225 .334 .371 C .412 .194 .535 .074 .682 .002 Z"

    static func faviconDataURI(theme: WiFiDropThemeSnapshot) -> String {
        let tile = theme.appearance == .light ? "#FFFFFF" : "#14171A"
        let stroke = theme.appearance == .light ? "#D1D1D6" : "#2C2C2E"
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" width="64" height="64" viewBox="0 0 1024 1024"><rect x="16" y="16" width="992" height="992" rx="224" fill="\(tile)" stroke="\(stroke)" stroke-width="24"/><path fill="\(theme.accentHex)" transform="translate(154 154) scale(716)" d="\(clawMarkSVGPath)"/></svg>
        """
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")
        let encoded = svg.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        return "data:image/svg+xml;charset=utf-8," + encoded
    }

    static func html(theme: WiFiDropThemeSnapshot = .default, endpoint: String? = nil) -> String {
        let supported = WiFiDropImportKind.acceptedExtensions.map { "." + $0 }.joined(separator: ", ")
        let escapedDevice = escapeHTML(theme.deviceLabel)
        let statusLabel: String
        if let endpoint, !endpoint.isEmpty {
            statusLabel = "Connected to \(escapedDevice) (\(escapeHTML(endpoint)))"
        } else {
            statusLabel = "Connected to \(escapedDevice)"
        }
        let favicon = faviconDataURI(theme: theme)
        return """
        <!doctype html>
        <html lang="en" data-theme="\(theme.appearance.rawValue)" style="--accent:\(theme.accentHex);--accent-ink:\(theme.accentInkHex);--accent-soft:\(theme.accentSoftCSS);">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
        <title>Claw Wi-Fi Drop</title>
        <link id="claw-favicon" rel="icon" type="image/svg+xml" href="\(favicon)">
        <style>
        :root, html[data-theme="dark"] {
          color-scheme: dark;
          --bg: #121214;
          --card: #1C1C1E;
          --card2: #262629;
          --border: rgba(255,255,255,0.08);
          --drop-border: rgba(255,255,255,0.16);
          --tile-bg: #14171A;
          --tile-border: rgba(255,255,255,0.10);
          --text: #F5F5F7;
          --muted: #9A9AA0;
          --ok: #30D158;
          --ok-bg: rgba(48,209,88,0.14);
          --ok-border: rgba(48,209,88,0.28);
          --warn: #FF9F0A;
          --err: #FF453A;
        }
        html[data-theme="light"] {
          color-scheme: light;
          --bg: #F2F2F7;
          --card: #FFFFFF;
          --card2: #E5E5EA;
          --border: rgba(0,0,0,0.08);
          --drop-border: rgba(0,0,0,0.14);
          --tile-bg: #FFFFFF;
          --tile-border: rgba(0,0,0,0.08);
          --text: #111113;
          --muted: #6C6C70;
          --ok: #1F9D45;
          --ok-bg: rgba(31,157,69,0.10);
          --ok-border: rgba(31,157,69,0.24);
          --warn: #C97A00;
          --err: #D93025;
        }
        * { box-sizing: border-box; }
        body {
          margin: 0;
          min-height: 100vh;
          background: var(--bg);
          color: var(--text);
          font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Segoe UI", Roboto, sans-serif;
          line-height: 1.45;
          padding: 28px 18px 44px;
        }
        .wrap { max-width: 720px; margin: 0 auto; display: flex; flex-direction: column; gap: 18px; }
        header {
          display: flex;
          align-items: center;
          justify-content: space-between;
          flex-wrap: wrap;
          gap: 12px;
        }
        .brand { display: flex; align-items: center; gap: 13px; }
        .logo-tile {
          width: 46px; height: 46px; border-radius: 13px;
          background: var(--tile-bg);
          border: 1px solid var(--tile-border);
          display: grid; place-items: center;
          flex-shrink: 0;
          box-shadow: 0 2px 10px rgba(0,0,0,0.14);
        }
        .logo-svg { width: 34px; height: 34px; display: block; }
        h1 { font-size: 22px; font-weight: 700; margin: 0; letter-spacing: -0.02em; }
        .sub { color: var(--muted); font-size: 13px; margin: 2px 0 0; }
        .pill {
          display: inline-flex; align-items: center; gap: 7px;
          font-size: 12px; font-weight: 600; color: var(--ok);
          background: var(--ok-bg);
          border: 1px solid var(--ok-border);
          padding: 6px 12px; border-radius: 999px; white-space: nowrap;
        }
        .pill-dot {
          width: 7px; height: 7px; border-radius: 50%; background: var(--ok);
        }
        .card {
          background: var(--card);
          border: 1px solid var(--border);
          border-radius: 20px;
          padding: 18px;
        }
        .drop {
          border: 1.5px dashed var(--drop-border);
          border-radius: 15px;
          padding: 34px 20px;
          text-align: center;
          transition: border-color 0.16s ease, background 0.16s ease, transform 0.16s ease;
          cursor: pointer;
        }
        .drop.active {
          border-color: var(--accent);
          background: var(--accent-soft);
          transform: scale(1.004);
        }
        .upload-glyph {
          width: 44px; height: 44px; border-radius: 12px;
          margin: 0 auto 14px;
          background: var(--accent-soft);
          color: var(--accent);
          display: grid; place-items: center;
        }
        .drop h2 { margin: 0 0 6px; font-size: 18px; font-weight: 650; letter-spacing: -0.01em; }
        .drop p { margin: 0 0 18px; color: var(--muted); font-size: 13.5px; }
        .btn {
          display: inline-flex; align-items: center; justify-content: center;
          background: var(--accent);
          color: var(--accent-ink);
          font-weight: 600;
          font-size: 14px;
          border: none;
          border-radius: 999px;
          min-height: 42px;
          padding: 0 24px;
          cursor: pointer;
          transition: opacity 0.14s ease, transform 0.14s ease;
        }
        .btn:hover { opacity: 0.92; }
        .btn:active { transform: scale(0.98); }
        .formats {
          margin-top: 14px;
          font-size: 12px;
          color: var(--muted);
          text-align: center;
          line-height: 1.5;
        }
        .section-head {
          display: flex; align-items: baseline; justify-content: space-between; gap: 10px;
          margin-bottom: 10px;
        }
        .section-title { font-size: 16px; font-weight: 650; margin: 0; }
        .helper { font-size: 12.5px; color: var(--muted); margin: 0; }
        .list { display: flex; flex-direction: column; gap: 10px; margin-top: 12px; }
        .list:empty { display: none; }
        .item {
          background: var(--bg);
          border: 1px solid var(--border);
          border-radius: 14px;
          padding: 12px 14px;
        }
        .row {
          display: flex; justify-content: space-between; align-items: baseline; gap: 10px;
          font-size: 14px;
        }
        .name { font-weight: 600; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
        .status { font-size: 12px; font-weight: 600; white-space: nowrap; color: var(--muted); }
        .status.ok { color: var(--ok); }
        .status.err { color: var(--err); }
        .status.warn { color: var(--warn); }
        .bar-bg {
          margin-top: 8px;
          height: 6px;
          background: var(--card2);
          border-radius: 999px;
          overflow: hidden;
        }
        .bar {
          height: 100%;
          width: 0%;
          background: var(--accent);
          transition: width 0.08s linear;
        }
        .bar.ok { background: var(--ok); }
        .bar.err { background: var(--err); }
        .bar.warn { background: var(--warn); }
        .detail { margin-top: 6px; font-size: 12px; color: var(--muted); }
        input[type=file] { display: none; }
        </style>
        </head>
        <body>
        <div class="wrap">
          <header>
            <div class="brand">
              <div class="logo-tile">
                <svg class="logo-svg" viewBox="0 0 1024 1024" aria-hidden="true">
                  <path fill="var(--accent)" transform="translate(154 154) scale(716)" d="\(clawMarkSVGPath)"/>
                </svg>
              </div>
              <div>
                <h1>Claw Wi-Fi Drop</h1>
                <p class="sub">Local network transfer directly to your \(escapedDevice)</p>
              </div>
            </div>
            <div id="conn-pill" class="pill"><span class="pill-dot"></span><span id="conn-text">\(statusLabel)</span></div>
          </header>

          <section class="card">
            <div id="dropzone" class="drop" tabindex="0" role="button" aria-label="Choose or drop files to upload">
              <div class="upload-glyph" aria-hidden="true">
                <svg width="22" height="22" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">
                  <path d="M12 16V4"/>
                  <path d="m7 9 5-5 5 5"/>
                  <path d="M4 17v2a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2v-2"/>
                </svg>
              </div>
              <h2>Drop games, skins, or saves here</h2>
              <p>Large 3DS ROMs stream directly to your \(escapedDevice) over local Wi-Fi.</p>
              <button id="browse" class="btn" type="button">Choose Files</button>
              <input id="picker" type="file" multiple accept="\(supported)">
            </div>
            <div class="formats">Accepts games (.3ds, .cia, .nds, .gba, .gb, .gbc, .nes, .zip, .7z), skins (.deltaskin, .manicskin), and saves (.cst, .sav, .srm).</div>
          </section>

          <section class="card">
            <div class="section-head">
              <h2 class="section-title">Received files</h2>
            </div>
            <p class="helper">Keep Claw open on your \(escapedDevice) while transferring. Imported games, skins, and saves appear here automatically.</p>
            <div id="list" class="list"></div>
          </section>
        </div>

        <script>
        (function() {
          var dropzone = document.getElementById('dropzone');
          var picker = document.getElementById('picker');
          var browse = document.getElementById('browse');
          var list = document.getElementById('list');
          var connText = document.getElementById('conn-text');
          var favicon = document.getElementById('claw-favicon');
          var clawPath = '\(clawMarkSVGPath)';
          var queue = [];
          var running = false;

          function hexToRgba(hex, alpha) {
            var clean = (hex || '').replace('#', '');
            if (clean.length !== 6) return 'rgba(255,133,56,' + alpha + ')';
            var r = parseInt(clean.slice(0, 2), 16);
            var g = parseInt(clean.slice(2, 4), 16);
            var b = parseInt(clean.slice(4, 6), 16);
            return 'rgba(' + r + ',' + g + ',' + b + ',' + alpha + ')';
          }

          function applyTheme(status) {
            if (!status) return;
            var root = document.documentElement;
            if (status.appearance === 'light' || status.appearance === 'dark') {
              root.setAttribute('data-theme', status.appearance);
            }
            if (status.accentHex) {
              root.style.setProperty('--accent', status.accentHex);
              root.style.setProperty('--accent-soft', hexToRgba(status.accentHex, 0.14));
            }
            if (status.accentInkHex) {
              root.style.setProperty('--accent-ink', status.accentInkHex);
            }
            if (status.deviceLabel) {
              connText.textContent = status.endpoint
                ? ('Connected to ' + status.deviceLabel + ' (' + status.endpoint + ')')
                : ('Connected to ' + status.deviceLabel);
            }
            if (favicon && status.accentHex) {
              var isLight = (status.appearance === 'light');
              var tile = isLight ? '#FFFFFF' : '#14171A';
              var stroke = isLight ? '#D1D1D6' : '#2C2C2E';
              var svg = '<svg xmlns="http://www.w3.org/2000/svg" width="64" height="64" viewBox="0 0 1024 1024">' +
                '<rect x="16" y="16" width="992" height="992" rx="224" fill="' + tile + '" stroke="' + stroke + '" stroke-width="24"/>' +
                '<path fill="' + status.accentHex + '" transform="translate(154 154) scale(716)" d="' + clawPath + '"/></svg>';
              favicon.setAttribute('href', 'data:image/svg+xml;charset=utf-8,' + encodeURIComponent(svg));
            }
          }

          function pollStatus() {
            var req = new XMLHttpRequest();
            req.open('GET', '/status', true);
            req.onload = function() {
              if (req.status === 200) {
                try { applyTheme(JSON.parse(req.responseText)); } catch (e) {}
              }
            };
            req.send();
          }
          setInterval(pollStatus, 2500);

          function formatBytes(bytes) {
            if (!bytes || bytes <= 0) return '0 B';
            var units = ['B', 'KB', 'MB', 'GB'];
            var i = Math.min(units.length - 1, Math.floor(Math.log(bytes) / Math.log(1024)));
            return (bytes / Math.pow(1024, i)).toFixed(i >= 2 ? 1 : 0) + ' ' + units[i];
          }

          function addRow(file) {
            var item = document.createElement('div');
            item.className = 'item';
            var row = document.createElement('div');
            row.className = 'row';
            var name = document.createElement('span');
            name.className = 'name';
            name.textContent = file.name + ' (' + formatBytes(file.size) + ')';
            var status = document.createElement('span');
            status.className = 'status';
            status.textContent = 'Queued';
            row.appendChild(name);
            row.appendChild(status);
            var barBg = document.createElement('div');
            barBg.className = 'bar-bg';
            var bar = document.createElement('div');
            bar.className = 'bar';
            barBg.appendChild(bar);
            var detail = document.createElement('div');
            detail.className = 'detail';
            detail.textContent = 'Waiting in queue…';
            item.appendChild(row);
            item.appendChild(barBg);
            item.appendChild(detail);
            list.insertBefore(item, list.firstChild);
            return { status: status, bar: bar, detail: detail };
          }

          function enqueue(files) {
            for (var i = 0; i < files.length; i++) {
              var file = files[i];
              queue.push({ file: file, ui: addRow(file) });
            }
            if (!running) processNext();
          }

          function processNext() {
            if (queue.length === 0) { running = false; return; }
            running = true;
            var entry = queue.shift();
            uploadOne(entry.file, entry.ui, function() { processNext(); });
          }

          function pairingKey() {
            return window.location.hash.slice(1);
          }

          function uploadOne(file, ui, done) {
            if (!pairingKey()) {
              ui.bar.style.width = '100%';
              ui.bar.className = 'bar err';
              ui.status.className = 'status err';
              ui.status.textContent = 'Not paired';
              ui.detail.textContent = 'Scan the QR code or open the full address shown in Claw, including the code after #.';
              done();
              return;
            }
            var xhr = new XMLHttpRequest();
            var start = Date.now();
            ui.status.textContent = '0%';
            ui.detail.textContent = 'Uploading…';

            xhr.open('POST', '/upload?filename=' + encodeURIComponent(file.name), true);
            xhr.setRequestHeader('X-File-Name', encodeURIComponent(file.name));
            xhr.setRequestHeader('\(WiFiDropPairing.headerName)', pairingKey());
            xhr.setRequestHeader('Content-Type', 'application/octet-stream');

            xhr.upload.onprogress = function(e) {
              if (!e.lengthComputable) return;
              var pct = Math.min(100, Math.round((e.loaded / e.total) * 100));
              var elapsed = Math.max(0.1, (Date.now() - start) / 1000);
              var speed = e.loaded / elapsed;
              ui.bar.style.width = pct + '%';
              if (pct >= 100) {
                ui.status.textContent = 'Importing…';
                ui.detail.textContent = formatBytes(e.loaded) + ' sent · Verifying and importing on device…';
              } else {
                ui.status.textContent = pct + '%';
                ui.detail.textContent = formatBytes(e.loaded) + ' / ' + formatBytes(e.total) + ' · ' + formatBytes(speed) + '/s';
              }
            };

            xhr.onload = function() {
              var payload = null;
              try { payload = JSON.parse(xhr.responseText); } catch (e) {}
              if (xhr.status >= 200 && xhr.status < 300 && payload && payload.ok) {
                ui.bar.style.width = '100%';
                if (payload.status === 'skipped') {
                  ui.bar.className = 'bar warn';
                  ui.status.className = 'status warn';
                  ui.status.textContent = 'Skipped';
                } else {
                  ui.bar.className = 'bar ok';
                  ui.status.className = 'status ok';
                  ui.status.textContent = 'Imported';
                }
                ui.detail.textContent = payload.message || 'Imported into Claw.';
              } else {
                ui.bar.style.width = '100%';
                ui.bar.className = 'bar err';
                ui.status.className = 'status err';
                ui.status.textContent = 'Failed';
                ui.detail.textContent = (payload && payload.message) ? payload.message : ('HTTP ' + xhr.status);
              }
              done();
            };

            xhr.onerror = function() {
              ui.bar.style.width = '100%';
              ui.bar.className = 'bar err';
              ui.status.className = 'status err';
              ui.status.textContent = 'Error';
              ui.detail.textContent = 'Connection lost during upload. If you reopened Wi-Fi Drop, scan its new QR code.';
              done();
            };

            xhr.send(file);
          }

          browse.addEventListener('click', function(e) {
            e.stopPropagation();
            picker.click();
          });
          dropzone.addEventListener('click', function() { picker.click(); });
          dropzone.addEventListener('keydown', function(e) {
            if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); picker.click(); }
          });
          picker.addEventListener('change', function() {
            if (picker.files && picker.files.length) enqueue(picker.files);
            picker.value = '';
          });
          ['dragenter', 'dragover'].forEach(function(ev) {
            dropzone.addEventListener(ev, function(e) {
              e.preventDefault(); e.stopPropagation();
              dropzone.classList.add('active');
            });
          });
          ['dragleave', 'drop'].forEach(function(ev) {
            dropzone.addEventListener(ev, function(e) {
              e.preventDefault(); e.stopPropagation();
              dropzone.classList.remove('active');
            });
          });
          dropzone.addEventListener('drop', function(e) {
            if (e.dataTransfer && e.dataTransfer.files && e.dataTransfer.files.length) {
              enqueue(e.dataTransfer.files);
            }
          });
        })();
        </script>
        </body>
        </html>
        """
    }

    private static func escapeHTML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
