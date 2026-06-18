"""
REFERENCE SKELETON — not a working module. It shows the ONE pattern that matters
in the interactive bridge: running headless `claude -p` and killing it as a
*process tree* on timeout so chromium/node grandchildren can't survive as orphans.

Hand this to your own agent and have it wire the rest (bot, config, handlers).
"""
import asyncio
import os
import signal
from dataclasses import dataclass

# Injected into EVERY run. Stateless `claude -p` calls don't remember conventions,
# so standing rules go here. The screenshot rule is the big one (see README).
SYSTEM_PROMPT = (
    "Screenshots / HTML->PNG: NEVER write ad-hoc puppeteer and NEVER use "
    "waitUntil 'networkidle0'/'networkidle2' (hangs forever on a headless VPS "
    "when HTML pulls an external font/CDN). Call the helper instead: "
    "`shot <input.html|URL> <output.png>` — it sets sane timeouts and uses "
    "system Chromium."
    # ... add your own standing instructions here.
)


@dataclass
class ClaudeResult:
    text: str
    is_error: bool = False


def _kill_tree(proc: asyncio.subprocess.Process) -> None:
    """Kill the whole process group. THE key line. A plain proc.kill() only
    kills `claude`; its bash->node->chromium grandchildren get re-parented to
    PID 1, keep holding resources, and the bot reads as busy until next timeout."""
    try:
        os.killpg(os.getpgid(proc.pid), signal.SIGKILL)
    except (ProcessLookupError, PermissionError):
        try:
            proc.kill()
        except ProcessLookupError:
            pass


async def run_claude(prompt: str, cwd: str, timeout: int = 300) -> ClaudeResult:
    args = [
        "claude", "-p", prompt,
        "--output-format", "text",
        "--dangerously-skip-permissions",       # headless: no interactive approvals
        "--append-system-prompt", SYSTEM_PROMPT,
    ]
    try:
        proc = await asyncio.create_subprocess_exec(
            *args, cwd=cwd,
            stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.PIPE,
            start_new_session=True,             # own process group -> killable as a tree
        )
        try:
            stdout, stderr = await asyncio.wait_for(proc.communicate(), timeout=timeout)
        except asyncio.TimeoutError:
            _kill_tree(proc)
            await proc.wait()
            return ClaudeResult(text=f"Timeout after {timeout}s", is_error=True)
        if proc.returncode != 0:
            return ClaudeResult(text=stderr.decode().strip() or "error", is_error=True)
        return ClaudeResult(text=stdout.decode().strip() or "(empty)")
    except FileNotFoundError:
        return ClaudeResult(text="Claude CLI not found on PATH.", is_error=True)


# --- Bot wiring (sketch only) -------------------------------------------------
# Use aiogram (or any TG lib) with LONG POLLING, run as a systemd service.
# Gate every update by a numeric allowlist BEFORE calling run_claude:
#
#   ALLOWED_IDS = {int(x) for x in os.environ["ALLOWED_TELEGRAM_IDS"].split(",")}
#   if message.from_user.id not in ALLOWED_IDS:
#       return                      # silently ignore — this runs a shell on your box
#   result = await run_claude(message.text, cwd=os.environ["WORKSPACE_DIR"])
#   await message.answer(result.text)
