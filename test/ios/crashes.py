"""Print the stack traces of all crashes since the given time in seconds. Fail if there are any."""
import json
import sys
from pathlib import Path

# The crash reports of a simulator are on the Mac.
folder = Path.home() / "Library/Logs/DiagnosticReports"
reports = [report for report in sorted(folder.glob("Hatter*.ips")) if report.stat().st_mtime > float(sys.argv[1])]
for report in reports:
    # The first line is a summary.
    body = json.loads(report.read_text().split("\n", 1)[1])
    print(f"FAIL: {report.name}: {body.get('exception')} {body.get('asi', '')}")
    stacks = [("exception", body.get("lastExceptionBacktrace", []))]
    stacks += [(f"thread {thread.get('queue', '')}", thread["frames"]) for thread in body["threads"] if thread.get("triggered")]
    for name, frames in stacks:
        print(f"  {name}:")
        for frame in frames[:40]:
            print(f"    {body['usedImages'][frame['imageIndex']].get('name')} {frame.get('symbol', hex(frame['imageOffset']))}")
sys.exit(bool(reports))
