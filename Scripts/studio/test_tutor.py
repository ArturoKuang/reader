import http.client
import json
import subprocess
import threading
import unittest
from unittest.mock import patch

from reader_tutor import PREFIX, SLOT, TutorServer, route

DATA = dict(title="Book", location="p. 5", quote="Earth", context="The Earth", word="", question="What is it?")
OWNER = "reader@example.test"


class TutorTests(unittest.TestCase):
    def setUp(self):
        self.seen = []
        self.server = TutorServer(("127.0.0.1", 0), OWNER, lambda text: self.seen.append(text) or "A planet")
        threading.Thread(target=self.server.serve_forever, args=(0.02,), daemon=True).start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)

    def request(self, payload=None, login=OWNER, **extra):
        conn = http.client.HTTPConnection(*self.server.server_address)
        self.addCleanup(conn.close)
        headers = {"X-Reader-Tutor": "1", "Content-Type": "application/json", **extra}
        if login:
            headers["Tailscale-User-Login"] = login
        path = PREFIX + ("ask" if payload is not None else "health")
        conn.request("GET" if payload is None else "POST", path, json.dumps(payload), headers)
        res = conn.getresponse()
        return res.status, json.loads(res.read())

    def test_health_and_questions(self):
        self.assertEqual(self.request(), (200, {"service": "reader-tutor", "version": 1}))
        self.assertFalse(self.seen)
        self.assertEqual(self.request(DATA), (200, {"answer": "A planet"}))
        self.assertIn("Earth", self.seen[0])

    def test_rejection_precedes_routing(self):
        for identity in ["", "somebody@example.test"]:
            self.assertEqual(self.request(DATA, identity)[0], 403)
        self.assertEqual(self.request(DATA, Origin="https://example.com")[0], 403)
        for body in [dict(DATA, cwd="/"), dict(DATA, previous={}), dict(DATA, context="a"*4001),
                     dict(DATA, question=" "), dict(DATA, word=42), []]:
            self.assertEqual(self.request(body)[0], 400)
        self.assertFalse(self.seen)

    def test_busy_and_failure(self):
        with self.server.available:
            self.assertEqual(self.request(DATA)[0], 429)
        def timeout(_):
            raise subprocess.TimeoutExpired("router", 75)
        self.server.respond = timeout
        self.assertEqual(self.request(DATA), (504, {}))

    @patch("reader_tutor.subprocess.run")
    def test_fixed_command(self, run):
        data = dict(status="ok", provider="codex", slot=SLOT, mode="classify", output="Answer")
        run.return_value.stdout = json.dumps(data)
        self.assertEqual(route("--text from the book"), "Answer")
        args, kwargs = run.call_args
        self.assertNotIn("--text from the book", args[0])
        self.assertEqual(kwargs["input"], "--text from the book")
        self.assertEqual(args[0][args[0].index("--mode")+1], "classify")
        self.assertIn("--disable-skills", args[0])
        run.return_value.stdout = json.dumps(dict(data, mode="write"))
        with self.assertRaises(ValueError):
            route("question")
