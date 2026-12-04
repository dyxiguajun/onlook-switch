#!/usr/bin/env python3
"""Publish the download on an isolated Compose service behind the Dev Access vhost."""
import argparse
import fcntl
import hashlib
import json
from pathlib import Path
import subprocess
import time

ROOT = Path("/vol3/services/onlook-switch-preview")
VHOST = Path("/vol3/services/xigua-home/dev-access/nginx.conf")
CONTAINER = "xigua-dev-access-portal-1"
ANCHOR = b"    location / { return 404; }\n"
PREFIX = "/onlook-switch/"
ARCHIVE = "OnlookSwitch-macOS.zip"
NEIGHBORS = ("/dev/", "/homepage/", "/onlook/", "/ui-lab/", "/network/")
HOST = "dev.dyxiguajun.dpdns.org"


def run(*command):
    return subprocess.check_output(command, timeout=35)


def request(path, port=19886, *, body=False):
    args = ["curl", "--disable", "--noproxy", "*", "--silent", "--show-error",
            "--max-time", "6", "--header", f"Host: {HOST}"]
    if body:
        args.append("--fail")
    else:
        args.extend(["--output", "/dev/null", "--write-out", "%{http_code}"])
    return run(*args, f"http://127.0.0.1:{port}{path}")


def reload_proxy():
    run("docker", "exec", CONTAINER, "nginx", "-t")
    run("docker", "exec", CONTAINER, "nginx", "-s", "reload")


def stack(release, *args):
    return run("docker", "compose", "--project-name", "onlook-switch-preview",
               "-f", str(release / "compose.yaml"), *args)


def wait_until_ready(expected, port):
    deadline = time.monotonic() + 10
    while time.monotonic() < deadline:
        try:
            if request(PREFIX + "version.json", port, body=True) == expected:
                return
        except subprocess.CalledProcessError:
            pass
        time.sleep(0.25)
    raise RuntimeError(f"Preview on port {port} did not serve the expected release")


def check_gate():
    redirect = run("curl", "--disable", "--noproxy", "*", "--silent", "--max-time", "10",
                   "--output", "/dev/null", "--write-out", "%{redirect_url}",
                   f"https://{HOST}{PREFIX}").decode()
    if not redirect.startswith("https://dyxiguajun.cloudflareaccess.com/cdn-cgi/access/login/"):
        raise RuntimeError("The preview path is missing the existing Cloudflare Access gate")


def publish(release):
    expected = (release / "public/version.json").read_bytes()
    sha = json.loads(expected)["sha256"]
    if hashlib.sha256((release / "public" / ARCHIVE).read_bytes()).hexdigest() != sha:
        raise RuntimeError("The package does not match the release metadata")

    original = VHOST.read_bytes()
    snippet = (release / "dev-access.inc").read_bytes()
    current = ROOT / "current"
    old_release = current.resolve(strict=True) if current.is_symlink() else None
    if snippet not in original and (b"/onlook-switch" in original or original.count(ANCHOR) != 1):
        raise RuntimeError("The route or insertion point is already in use")

    baseline = {path: request(path) for path in NEIGHBORS}
    check_gate()
    changed_route = False
    try:
        stack(release, "up", "-d", "--wait")
        wait_until_ready(expected, 19974)
        if snippet not in original:
            if VHOST.read_bytes() != original:
                raise RuntimeError("Dev Access changed during release preparation")
            # Keep the inode of the bind-mounted vhost.
            VHOST.write_bytes(original.replace(ANCHOR, snippet + ANCHOR, 1))
            changed_route = True
            reload_proxy()
        wait_until_ready(expected, 19886)
        if hashlib.sha256(request(PREFIX + ARCHIVE, body=True)).hexdigest() != sha:
            raise RuntimeError("The reverse proxy returned an unexpected archive")
        if {path: request(path) for path in NEIGHBORS} != baseline:
            raise RuntimeError("An existing private preview changed status")
        check_gate()
        pending = ROOT / ".next"
        pending.unlink(missing_ok=True)
        pending.symlink_to(release)
        pending.replace(current)
    except BaseException:
        if changed_route:
            VHOST.write_bytes(original)
            reload_proxy()
        if old_release is None:
            stack(release, "down")
        else:
            stack(old_release, "up", "-d", "--wait")
        raise
    print(expected.decode().strip())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("release", type=Path)
    release = parser.parse_args().release.resolve()
    if release.parent != ROOT / "releases":
        parser.error("release must reside inside the private preview directory")
    with (ROOT / "publish.lock").open("w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        publish(release)


if __name__ == "__main__":
    main()
