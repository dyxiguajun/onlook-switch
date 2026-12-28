"""Opt-in macOS test with the signed Onlook CLI, a fake token and a loopback server."""
import http.server
import json
from pathlib import Path
import select
import subprocess
import tempfile
import threading
import time


class Fixture(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        assert self.path == '/v1/models' and self.headers.get('Authorization') == 'Bearer fake-local-123'
        self.send_response(200)
        self.end_headers()
        self.wfile.write(b'{"data":[{"id":"local-fixture","capabilities":{"tools":true}},{"id":"local-fixture"}]}')

    def do_POST(self):
        assert self.path == '/v1/responses' and self.headers.get('Authorization') == 'Bearer fake-local-123'
        body = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        assert body['model'] == 'local-fixture' and body['stream'] and body['tools']
        self.send_response(200)
        self.send_header('Content-Type', 'text/event-stream')
        self.end_headers()

        def event(kind, **fields):
            line = json.dumps(dict(type=kind, **fields))
            self.wfile.write(f'event: {kind}\ndata: {line}\n\n'.encode())

        item = dict(id='msg_1', type='message', role='assistant', content=[])
        response = dict(id='resp_1', object='response', status='in_progress', output=[])
        event('response.created', response=response)
        event('response.output_item.added', output_index=0, item=item)
        event('response.output_text.delta', item_id='msg_1', output_index=0, content_index=0, delta='LOCAL_OK')
        item['content'] = [dict(type='output_text', text='LOCAL_OK', annotations=[])]
        event('response.output_item.done', output_index=0, item=item)
        response.update(status='completed', output=[item])
        event('response.completed', response=response)


def exercise(child, root, home):
    def request(number, method, **params):
        child.stdin.write((json.dumps(dict(id=number, method=method, params=params)) + '\n').encode())
        deadline = time.monotonic() + 15
        delta = ''
        while time.monotonic() < deadline and select.select([child.stdout], [], [], max(0, deadline-time.monotonic()))[0]:
            message = json.loads(child.stdout.readline())
            if message.get('id') == number:
                assert 'error' not in message, method
                if number != 5:
                    return message['result']
            if message.get('method') == 'item/agentMessage/delta':
                delta += message['params']['delta']
            if message.get('method') == 'turn/completed':
                assert message['params']['turn']['status'] == 'completed' and delta == 'LOCAL_OK'
                return delta
        raise TimeoutError(method)

    hello = request(1, 'initialize', clientInfo=dict(name='onlook_fixture', version='1'), capabilities={'experimentalApi': True})
    assert Path(hello['codexHome']).samefile(home)
    child.stdin.write(b'{"method":"initialized","params":{}}\n')
    assert request(2, 'account/read')['account']['type'] == 'apiKey'
    assert request(3, 'model/list')['data'][0]['model'] == 'local-fixture'
    thread = request(4, 'thread/start', cwd=str(root), ephemeral=True, sandbox='read-only', approvalPolicy='never',
                     dynamicTools=[dict(name='fixture', description='Fixture', inputSchema={'type': 'object', 'properties': {}})])
    assert request(5, 'turn/start', threadId=thread['thread']['id'], input=[dict(type='text', text='Reply OK')]) == 'LOCAL_OK'
    print('PASS: production profile → API key → model/list → dynamic tools → streamed response → completed')


if __name__ == '__main__':
    cli = Path.home() / 'Library/Caches/onlook-studio/codex-0.171.0/vendor/aarch64-apple-darwin/bin/codex'
    subprocess.run(['codesign', '--verify', '--strict', '-R=anchor apple generic and identifier "codex" and certificate leaf[subject.OU] = "2DC432GLL2"', cli], check=True)
    checks = Path(__file__).resolve().parents[1] / '.build/release/OnlookSwitchChecks'
    with tempfile.TemporaryDirectory() as scratch, http.server.HTTPServer(('127.0.0.1', 0), Fixture) as server:
        root = Path(scratch).resolve()
        threading.Thread(target=server.serve_forever, daemon=True).start()
        url = f'http://127.0.0.1:{server.server_port}/v1'
        env = dict(HOME=str(root), TMPDIR=str(root), PATH='/usr/bin:/bin', HTTPS_PROXY='http://127.0.0.1:1', NO_PROXY='127.0.0.1')
        env['CODEX_HOME'] = subprocess.check_output([checks, '--api-fixture', url, root], cwd=root, env=env, text=True, timeout=20).strip()
        config = Path(env["CODEX_HOME"]) / "config.toml"
        before = config.read_bytes()
        args = [cli, '--config', 'projects.' + json.dumps(str(root)) + '.trust_level="untrusted"',
                '--config', 'features.default_mode_request_user_input=true', '--config', 'model_reasoning_summary=detailed',
                'app-server', '--listen', 'stdio://']
        with subprocess.Popen(args, cwd=root, env=env, stdin=-1, stdout=-1, stderr=subprocess.DEVNULL, bufsize=0) as child:
            try:
                exercise(child, root, env['CODEX_HOME'])
            finally:
                child.stdin.close()
                try:
                    child.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    child.kill()
        assert config.read_bytes() == before, 'CLI rewrote configuration'
        assert (config.parent / 'auth.json').stat().st_mode & 0o077 == 0
