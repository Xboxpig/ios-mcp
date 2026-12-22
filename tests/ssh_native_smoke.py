"""Read-only regression. Pass the arguments of client/ssh_stdio.py."""
import json
import pathlib
import subprocess
import sys

client = pathlib.Path(__file__).resolve().parents[1]/"client"/"ssh_stdio.py"

def request(method, **params):
    raw = json.dumps(dict(jsonrpc="2.0", id=1, method=method, params=params))
    reply = subprocess.check_output([sys.executable, str(client), *sys.argv[1:]],
                                    input=raw.encode()+b"\n",timeout=20)
    return json.loads(reply)

def call(name, **args):
    return request("tools/call", name=name, arguments=args)

names = {t["name"] for t in request("tools/list")["result"]["tools"]}
assert {"unlock_iphone","get_unlock_state","ocr_screen"} <= names
state = call("get_unlock_state")["result"]["structuredContent"]
assert state["ready"] == (state["unlock_state"] == "unlocked")
for args in [dict(timeout_seconds=0), dict(timeout_seconds=True), dict(timeout_seconds=51),
             dict(timeout_seconds=2.5), dict(extra=True)]:
    assert call("unlock_iphone",**args)["error"]["code"] == -32602
print("PASS native tools, actual lock state, invalid argument rejection")
