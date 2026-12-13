"""Bound logical-clock waiter calls even if the waiter bypasses fixture sleep."""

import subprocess
import sys


# Capture the waiter's stdout so a sleeping descendant cannot keep the caller's
# command-substitution pipe open after timeout. The suite supervisor cleans up
# descendants in the fixture session.
try:
    result = subprocess.run(sys.argv[1:], stdout=subprocess.PIPE, timeout=5)
except subprocess.TimeoutExpired:
    sys.exit(124)

sys.stdout.buffer.write(result.stdout)
sys.exit(result.returncode)
