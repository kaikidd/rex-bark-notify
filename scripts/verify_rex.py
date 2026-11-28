#!/usr/bin/env python3
"""
End-to-end integration verification for rex-bark-notify against a real,
completely isolated local Rex server + loopback HTTP mock Bark server.

Does NOT touch the user's running Rex server, sessions, or ~/.config/rex.
Does NOT send any request to external Bark servers.
"""
import json
import os
import pathlib
import shutil
import subprocess
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

REPO = pathlib.Path(__file__).resolve().parents[1]


def find_rex():
    env_bin = os.environ.get("REX_BIN")
    if env_bin and os.path.isfile(env_bin):
        return env_bin
    on_path = shutil.which("rex")
    if on_path:
        return on_path
    mac_bin = "/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex"
    if os.path.isfile(mac_bin):
        return mac_bin
    raise RuntimeError("Cannot find rex CLI; set REX_BIN=/path/to/rex")


def main():
    rex = find_rex()
    received = []
    retry_counter = {"n": 0}

    class MockBark(BaseHTTPRequestHandler):
        def do_POST(self):
            length = int(self.headers.get("Content-Length", "0"))
            raw = self.rfile.read(length)
            payload = json.loads(raw.decode("utf-8"))

            if self.path == "/flaky":
                retry_counter["n"] += 1
                if retry_counter["n"] == 1:
                    self.send_response(503)
                    self.end_headers()
                    return
                received.append({"path": self.path, "payload": payload})
                self.send_response(200)
                self.end_headers()
                self.wfile.write(b'{"code":200,"message":"success"}')
                return

            if self.path == "/redirect":
                self.send_response(302)
                self.send_header("Location", "/ok")
                self.end_headers()
                return

            if self.path == "/reject":
                self.send_response(200)
                self.end_headers()
                self.wfile.write(b'{"code":400,"message":"bad key"}')
                return

            if self.path == "/oversized":
                self.send_response(200)
                self.end_headers()
                self.wfile.write(b"x" * 70000)
                return

            if self.path == "/slow":
                time.sleep(1.5)
                self.send_response(200)
                self.end_headers()
                self.wfile.write(b'{"code":200}')
                return

            received.append({"path": self.path, "payload": payload})
            self.send_response(200)
            self.end_headers()
            self.wfile.write(b'{"code":200,"message":"success"}')

        def log_message(self, *args):
            pass

    http = ThreadingHTTPServer(("127.0.0.1", 0), MockBark)
    port = http.server_port
    threading.Thread(target=http.serve_forever, daemon=True).start()

    with tempfile.TemporaryDirectory(prefix="rex-bark-verify-", dir="/tmp") as tmp_str:
        tmp = pathlib.Path(tmp_str)
        sock = f"unix://{tmp}/server.sock"
        state_dir = tmp / "state"
        state_dir.mkdir()
        xdg_cfg = tmp / "xdg_config"
        rex_cfg_dir = xdg_cfg / "rex"
        rex_cfg_dir.mkdir(parents=True)
        init_lua = rex_cfg_dir / "init.lua"
        init_lua.write_text(
            f'package.path = "{REPO}/?.lua;" .. package.path\n'
            'require("src.actions").register()\n'
        )
        bark_cfg = rex_cfg_dir / "bark-notify.json"

        env = {k: v for k, v in os.environ.items() if not k.startswith(("REX_", "BARK_"))}
        env["HOME"] = str(tmp)
        env["XDG_CONFIG_HOME"] = str(xdg_cfg)
        env["XDG_STATE_HOME"] = str(tmp / "xdg_state")
        env["REX_SERVER"] = sock
        env["REX_CONFIG"] = str(init_lua)

        srv_log = open(tmp / "server.log", "w")
        srv = subprocess.Popen(
            [
                rex, "server", "run",
                "--listen", sock,
                "--state-dir", str(state_dir),
                "--restore=false",
                "--config", str(init_lua),
            ],
            env=env,
            stdout=srv_log,
            stderr=srv_log,
        )

        def run_rex(*args, timeout=15, check=True, extra_env=None):
            e = dict(env)
            if extra_env:
                e.update(extra_env)
            r = subprocess.run(
                [rex, "--autostart=false", *args],
                env=e,
                capture_output=True,
                text=True,
                timeout=timeout,
            )
            if check and r.returncode != 0:
                raise RuntimeError(f"rex {args} failed ({r.returncode}):\nSTDOUT: {r.stdout}\nSTDERR: {r.stderr}")
            return r

        try:
            for _ in range(50):
                if (tmp / "server.sock").exists():
                    break
                if srv.poll() is not None:
                    raise RuntimeError((tmp / "server.log").read_text())
                time.sleep(0.1)
            else:
                raise RuntimeError("Isolated Rex server failed to start")

            print("VERSION:", run_rex("version").stdout.splitlines()[0])

            # 1. Run pure Lua unit tests directly inside Rex's Lua 5.1 runtime
            ut = run_rex("do", str(REPO / "test" / "run.lua"))
            print("PASS: Lua unit tests inside Rex Lua 5.1 runtime")
            assert "0 failed" in ut.stdout, ut.stdout

            # 2. Validate init.lua config check & Command Palette actions
            cc = run_rex("config", "check")
            assert "actions: 5" in cc.stdout, cc.stdout
            print("PASS: init.lua loads cleanly with 5 Command Palette actions")

            # 3. Test CLI cmd=init, cmd=check, cmd=preview, cmd=test, cmd=event
            run_rex("do", str(REPO / "bark-notify.lua"), "cmd=init")
            assert bark_cfg.exists()
            mode = oct(bark_cfg.stat().st_mode & 0o777)
            assert mode == "0o600", f"expected 0600, got {mode}"
            print("PASS: cmd=init creates 0600 config")

            # Overwrite with real mock endpoint + uuremote + zh-CN
            bark_cfg.write_text(json.dumps({
                "bark_url": f"http://127.0.0.1:{port}/ok",
                "locale": "zh-CN",
                "retries": 1,
                "timeout_ms": 2000,
                "dedup_window_ms": 5000,
                "rate_limit_ms": 200,
                "uuremote": {
                    "enabled": True,
                    "anonymous_device_id": "opaque+/=",
                    "window_type": 0,
                    "callback": "",
                },
            }))

            chk = run_rex("do", str(REPO / "bark-notify.lua"), "cmd=check")
            assert "Configuration valid" in chk.stdout
            prev = run_rex("do", str(REPO / "bark-notify.lua"), "cmd=preview", f"event={REPO / 'fixtures' / 'blocked.json'}")
            prev_json = json.loads(prev.stdout)
            assert "需要授权" in prev_json["title"]
            assert prev_json["url"].startswith("uuremote://external/device/control?anonymous_device_id=opaque%2B%2F%3D")
            assert len(received) == 0, "check/preview must not make HTTP requests"
            print("PASS: cmd=check and cmd=preview (no network)")

            # Invoke init.lua Command Palette actions
            act_chk = json.loads(run_rex("do", "bark_check").stdout)
            assert act_chk["valid"] is True
            act_done = json.loads(run_rex("do", "bark_test_done").stdout)
            assert act_done["sent"] is True
            act_err = json.loads(run_rex("do", "bark_test_error").stdout)
            assert act_err["sent"] is True
            assert len(received) == 2
            assert received[0]["payload"]["title"].startswith("[TEST / 测试]")
            print("PASS: init.lua actions (bark_check, bark_test_done, bark_test_error)")

            # 4. Real curl HTTP edge-case tests
            r_flaky = run_rex(
                "do", str(REPO / "bark-notify.lua"), "cmd=test", "state=done",
                extra_env={"BARK_URL": f"http://127.0.0.1:{port}/flaky"},
            )
            assert "attempts=2" in r_flaky.stdout, r_flaky.stdout
            print("PASS: curl retries HTTP 503 and succeeds on attempt 2")

            for path, expected in [
                ("/redirect", "redirect"),
                ("/reject", "rejected"),
                ("/oversized", "too large"),
            ]:
                r_fail = run_rex(
                    "do", str(REPO / "bark-notify.lua"), "cmd=test", "state=done",
                    check=False,
                    extra_env={"BARK_URL": f"http://127.0.0.1:{port}{path}"},
                )
                assert r_fail.returncode == 1, f"{path} should fail"
                assert expected in r_fail.stderr.lower(), f"{path}: {r_fail.stderr}"
            print("PASS: curl refuses redirects, Bark error codes, and >64KB responses")

            # Timeout check
            timeout_cfg = tmp / "timeout.json"
            timeout_cfg.write_text(json.dumps({
                "bark_url": f"http://127.0.0.1:{port}/slow",
                "timeout_ms": 300,
                "retries": 0,
            }))
            r_to = run_rex("do", str(REPO / "bark-notify.lua"), "cmd=test", f"config={timeout_cfg}", check=False)
            assert r_to.returncode == 1 and "timed out" in r_to.stderr.lower(), r_to.stderr
            print("PASS: curl enforces timeout")

            # 5. Live OSC 7501 watcher end-to-end test
            received.clear()
            watcher_proc = subprocess.Popen(
                [rex, "--autostart=false", "do", str(REPO / "bark-notify.lua"), "--all"],
                env=env,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
            )
            time.sleep(0.5)

            sh_cmd = (
                r"printf '\033]0;Agent Terminal\007';"
                r"printf '\033]7501;state=working:app=claude-code:msg=V29ya2luZw==\033\\';"
                r"sleep 0.25;"
                r"printf '\033]7501;state=blocked:kind=permission:app=claude-code:msg=QXBwcm92ZSBkZXBsb3k/\033\\';"
                r"sleep 0.1;"
                # Duplicate blocked within dedup_window_ms -> should be deduplicated!
                r"printf '\033]7501;state=blocked:kind=permission:app=claude-code:msg=QXBwcm92ZSBkZXBsb3k/\033\\';"
                r"sleep 0.25;"
                # Child record inheriting effective_app=claude-code
                r"printf '\033]7501;state=blocked:kind=question:id=worker/1:title=V29ya2VyIDE=:msg=V2hpY2ggYnJhbmNoPw==\033\\';"
                r"sleep 0.3;"
                r"printf '\033]7501;state=working:app=claude-code:msg=UmVzdW1lZA==\033\\';"
                r"sleep 0.3;"
                r"printf '\033]7501;state=done:app=claude-code:msg=RGVwbG95ZWQ=\033\\';"
                r"sleep 0.3;"
                r"printf '\033]7501;state=error:app=terraform:msg=QXBwbHkgZmFpbGVk\033\\';"
                r"sleep 0.5"
            )
            run_rex("new", "rex-smoke", "--json", "--", "/bin/sh", "-c", sh_cmd)

            deadline = time.monotonic() + 8
            while len(received) < 4 and time.monotonic() < deadline:
                time.sleep(0.1)

            watcher_proc.terminate()
            w_out, w_err = watcher_proc.communicate(timeout=5)

            assert len(received) == 4, f"expected 4 notifications, got {len(received)}: {received}\nSTDERR:\n{w_err}"
            titles = [item["payload"]["title"] for item in received]
            subtitles = [item["payload"]["subtitle"] for item in received]
            bodies = [item["payload"]["body"] for item in received]

            assert titles == [
                "⚠ Claude Code · 需要授权",
                "⚠ Claude Code · 等待回答",
                "✓ Claude Code · 完成",
                "✕ terraform · 执行出错",
            ], titles
            assert subtitles == [
                "rex-smoke / Agent Terminal",
                "rex-smoke / Worker 1",
                "rex-smoke / Agent Terminal",
                "rex-smoke / Agent Terminal",
            ], subtitles
            assert bodies[0].startswith("Approve deploy?"), bodies[0]
            assert bodies[1].startswith("Which branch?"), bodies[1]
            assert bodies[2].startswith("Deployed"), bodies[2]
            assert bodies[3].startswith("Apply failed"), bodies[3]
            assert received[0]["payload"]["icon"].endswith("/claudecode.png")
            assert received[1]["payload"]["icon"].endswith("/claudecode.png")
            assert "icon" not in received[3]["payload"]
            print("PASS: Live OSC 7501 watcher (working ignored, dedup worked, child effective_app inherited, done/blocked/error delivered)")
            print("\nREX_VERIFY_PASS")
        finally:
            try:
                subprocess.run([rex, "--autostart=false", "server", "stop"], env=env, capture_output=True, timeout=3)
            except Exception:
                pass
            try:
                srv.wait(timeout=3)
            except subprocess.TimeoutExpired:
                srv.terminate()
                try:
                    srv.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    srv.kill()
            srv_log.close()
            http.shutdown()
            http.server_close()


if __name__ == "__main__":
    main()
