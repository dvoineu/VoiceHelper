#!/usr/bin/env python3
"""Run an already built Frazia XCTest bundle with an external macOS watchdog."""

import argparse
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile


def diagnose(pid, directory):
    # xcrun execs xctest. Keep only the test group, without command arguments.
    with (directory / "diagnostics.log").open("w") as log:
        try:
            table = subprocess.check_output(
                ["ps", "-axo", "pid=,ppid=,pgid=,stat=,comm="], text=True, errors="replace", timeout=2
            )
            for row in table.splitlines():
                fields = row.split(maxsplit=4)
                if len(fields) >= 3 and fields[2] == str(pid):
                    print(row, file=log)
            log.flush()
        except (OSError, subprocess.SubprocessError) as error:
            print(error, file=log)
        try:
            subprocess.run(
                ["sample", str(pid), "1", "5", "-file", str(directory / "stack.txt")],
                stdout=log, stderr=log, timeout=6, check=True,
            )
        except (OSError, subprocess.SubprocessError) as error:
            print(error, file=log)


def run(command, timeout, directory):
    with (directory / "stdout.log").open("wb") as out, (directory / "stderr.log").open("wb") as err:
        child = subprocess.Popen(command, stdout=out, stderr=err, start_new_session=True)
        try:
            return child.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            print(f"Test timeout after {timeout}s. Saving diagnostics in {directory}", file=sys.stderr)
            diagnose(child.pid, directory)
            return 124
        finally:
            # Only signal our private group while its leader is still ours and
            # unreaped. The HTTP fixture also exits on EOF if its parent dies.
            if child.poll() is None:
                try:
                    os.killpg(child.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                child.wait(timeout=5)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("-c", "--configuration", choices=["debug", "release"], default="debug")
    parser.add_argument("--filter", help="XCTest identifier, e.g. FraziaTests.SubmitTests")
    parser.add_argument("--timeout", type=int, default=600, help="seconds")
    parser.add_argument("--artifacts", type=Path, help="parent for a private run directory")
    args = parser.parse_args()
    if args.timeout <= 0:
        parser.error("--timeout must be positive")
    directory = Path(tempfile.mkdtemp(prefix="frazia-tests-", dir=args.artifacts))
    print(f"Test logs in {directory}", flush=True)
    command = ["xcrun", "xctest"]
    if args.filter:
        command.extend(["-XCTest", args.filter])
    command.append(f".build/{args.configuration}/FraziaTests.xctest")
    return run(command, args.timeout, directory)


if __name__ == "__main__":
    sys.exit(main())
