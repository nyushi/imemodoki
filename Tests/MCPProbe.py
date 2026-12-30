"""Read-only smoke test for the installed stdio server."""
import json
import subprocess
from pathlib import Path

app = Path.home() / "Library/Input Methods/Imemodoki.app/Contents/MacOS/Imemodoki"
requests = [
    ("initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name":"test","version":"1"}}),
    ("notifications/initialized", {}),
    ("tools/list", {}),
    ("tools/call", {"name":"get_status","arguments":{}}),
    ("tools/call", {"name":"preview_conversion","arguments":{"reading":"へんかん"}}),
    ("ping", {}),
]
lines = []
for i, (method, params) in enumerate(requests):
    req = {"jsonrpc":"2.0","method":method,"params":params}
    if not method.startswith("notifications/"):
        req["id"] = i
    lines.append(json.dumps(req))
out = subprocess.run([str(app),"--mcp"],input="\n".join(lines)+"\n",text=True,capture_output=True,check=True,timeout=12)
responses = [json.loads(line) for line in out.stdout.splitlines()]
assert [r["id"] for r in responses] == [0,2,3,4,5]
assert all(r["jsonrpc"] == "2.0" and "result" in r for r in responses)
assert responses[0]["result"]["protocolVersion"] == "2025-06-18"
tools = responses[1]["result"]["tools"]
assert len(tools) == 9
print("PASS", [t["name"] for t in tools])
for r in responses[2:4]:
    assert not r["result"].get("isError")
    result = json.loads(r["result"]["content"][0]["text"])
    if r["id"] == 3:
        print("PASS",result)
    else:
        assert result["candidates"]
        print("PASS preview")
