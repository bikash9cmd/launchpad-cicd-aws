import os
import shutil
import subprocess
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

import pytest

DEPLOY_SCRIPT = Path(__file__).resolve().parents[1] / "scripts" / "deploy.sh"


@pytest.mark.parametrize(
    ("statuses", "expected_returncode", "expected_output", "minimum_requests"),
    [
        ([503, 200], 0, "Canary healthy. Promoting version 2", 2),
        ([503], 1, "ROLLBACK: 1 smoke requests failed", 3),
    ],
)
def test_smoke_check_retries_transient_failures(
    tmp_path, statuses, expected_returncode, expected_output, minimum_requests
):
    class HealthHandler(BaseHTTPRequestHandler):
        requests = 0

        def do_GET(self):
            status = statuses[min(type(self).requests, len(statuses) - 1)]
            type(self).requests += 1
            self.send_response(status)
            self.end_headers()

        def log_message(self, *_):
            pass

    server = ThreadingHTTPServer(("127.0.0.1", 0), HealthHandler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        bin_dir = tmp_path / "bin"
        bin_dir.mkdir()
        aws = bin_dir / "aws"
        aws.write_text(
            """#!/bin/sh
case "$1 $2" in
  "lambda get-alias") echo 1 ;;
  "lambda publish-version") echo 2 ;;
  "cloudwatch get-metric-statistics") echo None ;;
  "cloudwatch describe-alarms") echo OK ;;
esac
"""
        )
        aws.chmod(0o755)
        sleep = bin_dir / "sleep"
        sleep.write_text(
            f"""#!/bin/sh
if [ "$1" = "30" ]; then exit 0; fi
exec {shutil.which("sleep")} "$@"
"""
        )
        sleep.chmod(0o755)

        package = tmp_path / "package.zip"
        package.touch()
        env = os.environ | {
            "PATH": f"{bin_dir}:{os.environ['PATH']}",
            "CANARY_SECONDS": "1",
        }
        result = subprocess.run(
            [
                str(DEPLOY_SCRIPT),
                "test-function",
                str(package),
                f"http://127.0.0.1:{server.server_port}",
                "test-alarm",
            ],
            capture_output=True,
            text=True,
            env=env,
            timeout=20,
        )
    finally:
        server.shutdown()
        server.server_close()

    assert result.returncode == expected_returncode, result.stdout + result.stderr
    assert expected_output in result.stdout
    assert HealthHandler.requests >= minimum_requests
