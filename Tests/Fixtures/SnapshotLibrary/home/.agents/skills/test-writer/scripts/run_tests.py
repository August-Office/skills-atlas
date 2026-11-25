#!/usr/bin/env python3
"""Run the test suite and print a short summary."""
import subprocess
import sys


def run(args):
    # Keep the output short so it fits in a prompt.
    result = subprocess.run(["pytest", "-q", *args], capture_output=True, text=True)
    lines = result.stdout.strip().splitlines()
    return result.returncode, lines[-3:]


if __name__ == "__main__":
    code, tail = run(sys.argv[1:])
    print("\n".join(tail))
    sys.exit(code)
