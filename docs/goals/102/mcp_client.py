"""A minimal MCP client over stdio (goal 102): starts a server command, initializes, lists its tools and resources, makes the
calls given, and prints one JSON report. Python 3.9 and the standard library only, so it runs on the Mac as it ships.

    python3 mcp_client.py '<calls as JSON: [["tool", {args}], …]>' -- <server command …>
"""
import json
import subprocess
import sys


def main():
    sep = sys.argv.index("--")
    calls = json.loads(sys.argv[1]) if sep > 1 else []
    cmd = sys.argv[sep + 1:]
    p = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, bufsize=1)
    n = [0]

    def ask(method, params=None):
        n[0] += 1
        p.stdin.write(json.dumps({"jsonrpc": "2.0", "id": n[0], "method": method, "params": params or {}}) + "\n")
        p.stdin.flush()
        line = p.stdout.readline()
        if not line:
            raise RuntimeError("the server closed its output: " + p.stderr.read()[-400:])
        reply = json.loads(line)
        if reply.get("id") != n[0]:
            raise RuntimeError("reply id %r for request %d" % (reply.get("id"), n[0]))
        return reply

    report = {}
    try:
        init = ask("initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "omxcode-check", "version": "1"}})
        report["initialize"] = init.get("result")
        p.stdin.write(json.dumps({"jsonrpc": "2.0", "method": "notifications/initialized"}) + "\n")
        p.stdin.flush()
        report["tools"] = ask("tools/list").get("result", {}).get("tools", [])
        res = ask("resources/list")
        report["resources"] = res.get("result", {}).get("resources", []) if "result" in res else res.get("error")
        if isinstance(report["resources"], list) and report["resources"]:
            first = ask("resources/read", {"uri": report["resources"][0]["uri"]})
            report["read"] = first.get("result", first.get("error"))
        report["read_missing"] = ask("resources/read", {"uri": "note:///999999"}).get("error")
        report["calls"] = []
        for name, args in calls:
            r = ask("tools/call", {"name": name, "arguments": args})
            report["calls"].append(r.get("result", r.get("error")))
        report["unknown_method"] = ask("nope/nothing").get("error")
    except Exception as e:  # (the report says what broke; the checker judges it)
        report["error"] = str(e)
    p.stdin.close()
    try:
        p.wait(timeout=10)
    except subprocess.TimeoutExpired:
        p.kill()
        report["error"] = report.get("error", "") + " (the server didn't exit on EOF)"
    report["exit"] = p.returncode
    print(json.dumps(report))


if __name__ == "__main__":
    main()
