"""Contract checks for streaming and ordinary-completion QA fixtures."""
import http.client
import json
import socket
import threading
import unittest
from http.server import ThreadingHTTPServer

from fake_openai_server import Handler


class FakeCompletionContract(unittest.TestCase):
    def setUp(self):
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.server.log_file = None
        self.server.response_cost = 0.12
        self.server.log_lock = threading.Lock()
        self.server.metrics_lock = threading.Lock()
        self.server.active_requests = 0
        self.server.max_active_requests = 0
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        self.thread.join()

    def complete(self, stream, prompt="PLAIN_TEXT_TURN"):
        connection = http.client.HTTPConnection("127.0.0.1", self.server.server_port, timeout=3)
        try:
            connection.request("POST", "/v1/chat/completions", json.dumps({
                "model": "test/model", "max_tokens": 128, "stream": stream,
                "messages": [{"role": "user", "content": prompt}]}),
                {"Authorization": "Bearer provider-secret", "Content-Type": "application/json"})
            response = connection.getresponse()
            self.assertEqual(response.status, 200)
            return response.getheader("Content-Type"), response.read()
        finally:
            connection.close()

    def open_speech(self, key):
        connection = socket.create_connection(("127.0.0.1", self.server.server_port), timeout=3)
        connection.sendall((
            "GET /v1/realtime?model=gpt-realtime-2.1-mini HTTP/1.1\r\nHost: localhost\r\n"
            "Upgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Version: 13\r\n"
            f"Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nAuthorization: Bearer {key}\r\n\r\n").encode())
        return connection, connection.makefile("rb")

    def test_realtime_speech_streams_five_seconds(self):
        connection, stream = self.open_speech("qa-openai-secret")
        with connection, stream:
            self.assertIn(b"101", stream.readline())
            headers = b"".join(iter(stream.readline, b"\r\n"))
            self.assertIn(b"s3pPLMBiTxaQ9kYGzzhZRbK+xOo=", headers)

            def event():
                length = stream.read(2)[1]
                if length > 125:
                    length = int.from_bytes(stream.read(2 if length == 126 else 8), "big")
                return json.loads(stream.read(length))

            self.assertEqual(event()["type"], "session.created")
            body = json.dumps({"type": "response.create", "response": {"metadata": {"line": "a"}}}).encode()
            connection.sendall(bytes([129, 128 | len(body)]) + bytes(4) + body)
            events = [event() for _ in range(7)]
            self.assertEqual(events[0]["response"]["metadata"], {"line": "a"})
            self.assertEqual(sum(len(item.get("delta", "")) for item in events), 5 * 64_000)
            self.assertEqual(events[-1]["response"]["status"], "completed")

    def test_realtime_speech_rejects_a_wrong_key(self):
        connection, stream = self.open_speech("wrong")
        with connection, stream:
            self.assertIn(b"401", stream.readline())

    def test_streaming_contract_unchanged(self):
        content_type, body = self.complete(True)
        self.assertEqual(content_type, "text/event-stream")
        self.assertTrue(body.endswith(b"data: [DONE]\n\n"))
        events = [json.loads(line[6:]) for line in body.decode().splitlines()
                  if line.startswith("data: {")]
        self.assertEqual("".join(event["choices"][0]["delta"].get("content", "") for event in events), "gateway ok")
        self.assertEqual(events[-1]["choices"][0]["finish_reason"], "stop")

    def test_nonstreaming_completion(self):
        content_type, body = self.complete(False)
        self.assertEqual(content_type, "application/json")
        value = json.loads(body)
        self.assertEqual(value["choices"][0]["message"], {"role": "assistant", "content": "gateway ok"})
        self.assertEqual(value["usage"]["cost"], 0.12)

    def test_nonstreaming_retains_tool_request_for_rejection(self):
        _, body = self.complete(False, "CALL_PERMISSION_TOOL")
        choice = json.loads(body)["choices"][0]
        self.assertEqual(choice["finish_reason"], "tool_calls")
        self.assertEqual(choice["message"]["tool_calls"][0]["function"]["name"], "bash")
        self.assertNotIn("index", choice["message"]["tool_calls"][0])


if __name__ == "__main__":
    unittest.main()
