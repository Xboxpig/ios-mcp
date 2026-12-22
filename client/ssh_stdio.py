"""Transport only. sshd authenticates the client and ios-mcp checks the Unix peer."""
import argparse
import concurrent.futures
import json
import os
import subprocess
import sys
import threading
import uuid

def arguments():
    parser = argparse.ArgumentParser()
    parser.add_argument('--host', required=True)
    parser.add_argument('--identity', required=True)
    parser.add_argument('--known-hosts', required=True)
    parser.add_argument('--port',type=int,default=8090)
    args = parser.parse_args()
    if not 1 <= args.port <= 65535 or args.host.startswith('-'):
        parser.error('invalid target')
    return args

def command(args):
    return ['/usr/bin/ssh','-F','/dev/null','-T','-oBatchMode=yes',
            '-oPreferredAuthentications=publickey','-oIdentitiesOnly=yes',
            '-oStrictHostKeyChecking=yes','-oForwardAgent=no','-oConnectTimeout=5',
            '-oServerAliveInterval=10','-oServerAliveCountMax=2',
            '-oUserKnownHostsFile='+os.path.abspath(args.known_hosts),
            '-i',os.path.abspath(args.identity),'root@'+args.host,
            "/var/jb/usr/bin/curl -q --noproxy '*' -fsS --max-time 115 "
            f"--unix-socket /var/mobile/Library/Caches/ios-mcp-{args.port}.sock "
            "-H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' "
            f"-H 'Mcp-Session-Id: {uuid.uuid4()}' --data-binary @- http://localhost/mcp"]

def dispatch(cmd, raw):
    request = {}
    try:
        request = json.loads(raw)
        if not isinstance(request,dict):
            return
        proc = subprocess.run(cmd,input=raw,capture_output=True,timeout=125)
        if 'id' not in request:
            return
        if proc.returncode:
            raise ConnectionError()
        reply = json.loads(proc.stdout)
        if not isinstance(reply,dict) or reply.get('id') != request['id']:
            raise ValueError()
    except (ValueError,OSError,subprocess.SubprocessError):
        reply = {'jsonrpc':'2.0','id':request.get('id'),'error':{
            'code':-32001,'message':'iPhone MCP unavailable. Check SSH key, pinned host and phone service.'}}
    with output_lock:
        print(json.dumps(reply,ensure_ascii=False,separators=(',',':')),flush=True)

output_lock = threading.Lock()
if __name__ == '__main__':
    cmd = command(arguments())
    slots = threading.BoundedSemaphore(6)
    with concurrent.futures.ThreadPoolExecutor(max_workers=6) as pool:
        for raw in sys.stdin.buffer:
            slots.acquire()
            pool.submit(dispatch,cmd,raw).add_done_callback(lambda _:slots.release())
