#!/usr/bin/env python3
"""Install a private Reader Tutor launch agent for the current Mac user."""
import json
import os
from pathlib import Path
import plistlib
import shutil
import socket
import subprocess
import sys
import time

from reader_tutor import ADDRESS, ROUTER

LABEL = "com.reader.studio-tutor"
PORT = "8443"
AGENT = Path.home() / "Library/LaunchAgents" / (LABEL + ".plist")
BASE = Path.home() / ".reader-tutor"


def tailscale(*args):
    return json.loads(subprocess.check_output(["tailscale", *args, "--json"]))


def install():
    status = tailscale("status")
    device = status["Self"]
    login = status["User"][str(device["UserID"])]["LoginName"]
    host = device["DNSName"].rstrip(".")
    if not login or not host.endswith(".ts.net") or status.get("BackendState") != "Running":
        sys.exit("Sign in to Tailscale on the Mac Studio first.")
    config = tailscale("serve", "status") or {}
    if PORT in (config.get("TCP") or {}) or any(key.endswith(":" + PORT) for key in config.get("Web") or {}):
        sys.exit("The HTTPS port is in use. Existing Serve settings have not been changed.")
    if not os.access(ROUTER, os.X_OK) or AGENT.exists() or BASE.exists():
        sys.exit("Expected ~/.local/bin/ai-route and no previous Reader tutor installation.")
    with socket.socket() as probe:
        probe.bind(ADDRESS)
    os.umask(0o077)
    BASE.mkdir(mode=0o700)
    script = BASE / "reader_tutor.py"
    shutil.copyfile(Path(__file__).with_name(script.name), script)
    AGENT.parent.mkdir(parents=True, exist_ok=True)
    with AGENT.open("xb") as output:
        plistlib.dump({
            "Label": LABEL, "RunAtLoad": True, "KeepAlive": True,
            "ProgramArguments": [sys.executable, "-I", str(script)],
            "WorkingDirectory": str(BASE),
            "EnvironmentVariables": {
                "READER_TUTOR_LOGIN": login,
                "PATH": "/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            },
        }, output)
    subprocess.run(["launchctl", "bootstrap", "gui/" + str(os.getuid()), str(AGENT)], check=True)
    for _ in range(100):
        try:
            with socket.create_connection(ADDRESS, timeout=1):
                break
        except OSError:
            time.sleep(0.1)
    else:
        sys.exit("The launch agent did not start. Serve settings are unchanged.")
    subprocess.run(["tailscale", "serve", "--bg", "--https=" + PORT, "http://%s:%s" % ADDRESS], check=True)
    print("Enter this address in Reader → Settings → Mac Studio tutor")
    print("https://" + host + ":" + PORT)


if __name__ == "__main__":
    install()
