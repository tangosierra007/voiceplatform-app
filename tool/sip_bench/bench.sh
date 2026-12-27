#!/bin/sh
# The SIP test bench. See README.md beside this file.
here=$(cd "$(dirname "$0")" && pwd) || exit 1
for python in python3 /opt/homebrew/bin/python3 /usr/local/bin/python3; do
  if command -v "$python" >/dev/null 2>&1 &&
    "$python" -c 'import sys; sys.exit(sys.version_info < (3, 11))' 2>/dev/null; then
    exec "$python" -B "$here/cli.py" "$@"
  fi
done
echo "bench: Python 3.11 or later is needed (brew install python)" >&2
exit 1
