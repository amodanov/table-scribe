"""Opt-in macOS integration test. Real local agent binaries, simulated model."""
import json
import os
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
import subprocess
import tempfile
from threading import Thread

answer = json.dumps({"status": "found", "facts": [{"text": "Предложили меч.", "sources": ["s2"]}]})
arguments = {"terms": ["sword", "меч"]}
calls = []


class Model(BaseHTTPRequestHandler):
    def do_POST(self):
        data = json.loads(self.rfile.read(int(self.headers["content-length"])))
        codex = self.path == "/v1/responses"
        assert codex or self.path == "/v1/chat/completions"
        context = str(data["input" if codex else "messages"])
        assert "Filler" not in context and "SECRET_" not in context and "broken spear" not in context
        found = "Take the sword" in context
        calls.append((codex, found))
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()

        if not codex:
            text = answer if found else json.dumps({"tool": "chronicle_search", "arguments": arguments})
            chunk = {"id": "chatcmpl1", "object": "chat.completion.chunk", "created": 1700000000, "model": "local",
                     "choices": [{"index": 0, "delta": {"role": "assistant", "content": text}, "finish_reason": "stop"}]}
            self.wfile.write(b"data: " + json.dumps(chunk).encode() + b"\n\ndata: [DONE]\n\n")
            return

        assert not data["store"] and data["text"]["format"]["type"] == "json_schema"
        assert {tool["name"] for tool in data["tools"]} == {"chronicle_search", "chronicle_read"}

        def event(name, **fields):
            self.wfile.write(("event: " + name + "\ndata: " + json.dumps(dict(type=name, **fields)) + "\n\n").encode())

        event("response.created", response={"id": "r1"})
        if found:
            item = dict(type="message", id="msg_a", role="assistant", content=[dict(type="output_text", text=answer)])
        else:
            item = dict(type="function_call", name="chronicle_search", arguments=json.dumps(arguments), call_id="c1", id="fc_a")
        event("response.output_item.added", item=item, output_index=0)
        event("response.output_item.done", item=item, output_index=0)
        event("response.completed", response=dict(id="r1", status="completed", output=[item],
                                                  usage=dict(input_tokens=10, output_tokens=4, total_tokens=14)))


with tempfile.TemporaryDirectory() as work, HTTPServer(("127.0.0.1", 60177), Model) as server:
    Thread(target=server.serve_forever, daemon=True).start()
    config = Path(work) / "config" / "opencode"
    config.mkdir(parents=True)
    provider = {"npm": "@ai-sdk/openai-compatible", "name": "Mock", "models": {"local": {"name": "local"}},
                "options": {"baseURL": "http://127.0.0.1:60177/v1", "apiKey": "dummy"}}
    (config / "opencode.json").write_text(json.dumps({"provider": {"mock": provider}}))
    env = dict(PATH=os.environ["PATH"], HOME=work, TMPDIR=work, XDG_CONFIG_HOME=str(config.parent),
               XDG_CACHE_HOME=work + "/cache", XDG_DATA_HOME=work + "/data", XDG_STATE_HOME=work + "/state",
               OPENCODE_CONFIG=str(config / "opencode.json"), OPENCODE_DISABLE_AUTOUPDATE="1", TABLESCRIBE_CODEX_MOCK="1", TABLESCRIBE_OPENCODE_MOCK="1")
    subprocess.run(["./scripts/test-session.sh"], check=True, env=env, cwd=Path(__file__).resolve().parents[2])
    assert calls == [(True, False), (True, True), (False, False), (False, True)], calls
