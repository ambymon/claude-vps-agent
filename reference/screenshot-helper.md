# The screenshot helper (`shot`) — essence

The README explains *why* you need this. Here's the *what*, so your agent can rebuild it.

A small Node script installed at `/usr/local/bin/shot`, callable as:

```
shot <input.html | URL> <output.png> [--full] [--width=N] [--height=N] [--scale=N]
```

**Non-negotiable design rules** (each one is a production scar):

1. **Engine:** `puppeteer-core` pointed at the **system Chromium** (`executablePath`), not bundled Chromium. On a VPS you install chromium via the OS package manager and reuse it — smaller, patched, predictable.
2. **`waitUntil: 'load'`, never `'networkidle0'`/`'networkidle2'`.** Network-idle waits never resolve when HTML references a font/CDN that 404s or hangs on a headless box.
3. **Two timeouts:** a navigation timeout (~30s) AND an outer hard cap (~45s) via `Promise.race`/`setTimeout`. On the hard cap, **screenshot whatever has rendered and exit 0** — a partial image beats a hung process.
4. **Write temp HTML under `$HOME` or the workspace, not `/tmp`** (sandbox/permission quirks differ across distros).
5. Exit non-zero only on real failure (bad input, Chromium missing) so callers can branch.

**Three-layer defense** (the helper alone isn't enough):

- Layer 1 — this helper with its timeouts.
- Layer 2 — `--append-system-prompt` forces the agent to *call* it instead of writing ad-hoc puppeteer.
- Layer 3 — a **watchdog cron** every few minutes that SIGKILLs any `chromium`/renderer or orphaned claude-wrapper process older than N minutes. The catch-all for whatever slips past 1 and 2.

Pseudocode for the watchdog:

```bash
# chromium-watchdog.sh — cron: */4 * * * *
for pid in $(pgrep -f 'chromium|chrome_crashpad'); do
  age_seconds=$(ps -o etimes= -p "$pid" | tr -d ' ')
  [ "${age_seconds:-0}" -gt 300 ] && kill -9 "$pid"
done
# also reap claude-wrappers that have outlived any sane run
```

Hand the rules above to your agent and let it write the actual `shot.js` for your distro.
