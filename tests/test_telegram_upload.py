import contextlib
from email import policy
from email.parser import BytesParser
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import io
import json
import os
from pathlib import Path
import tempfile
from threading import Thread
import unittest
from unittest.mock import patch
from urllib.parse import parse_qs, urlsplit

from telebot import apihelper

from scripts.telegram_upload import main


TOKEN = "123456:test-only-token"


class TelegramUploadTest(unittest.TestCase):
    def setUp(self):
        temp = self.enterContext(tempfile.TemporaryDirectory())
        self.kernel = Path(temp, "Kernel_Test.zip")
        self.zram = Path(temp, "ZRAM_Test.zip")
        self.kernel.write_bytes(b"fake kernel ZIP")
        self.zram.write_bytes(b"fake ZRAM ZIP")
        self.env = {
            "TELEGRAM_BOT_TOKEN": TOKEN,
            "TELEGRAM_CHAT_ID": "-1001234567",
            "GITHUB_SERVER_URL": "https://github.example.com",
            "GITHUB_REPOSITORY": "example/Action-Build",
            "GITHUB_REF_NAME": "BakaSU",
            "RELEASE_NAME": "build #1 (<test>)",
            "RELEASE_MODEL": "OnePlus <script>",
            "RELEASE_BUILD_DATE": "2026-12-06",
            "BRANCH_NAME": "main/main//",
            "SUSFS_COMMIT_HASH": "abcdef01",
            "KSUVER": "35292",
            "TKERNEL_VERSION": "6.6.10",
            "DEVICE": "timelm",
        }
        self.requests = []
        self.api_error = False
        test = self

        class Handler(BaseHTTPRequestHandler):
            def do_POST(self):
                body = self.rfile.read(int(self.headers["Content-Length"]))
                test.requests.append((self.path, self.headers["Content-Type"], body))
                if test.api_error:
                    status, response = 400, {"ok": False, "error_code": 400, "description": TOKEN}
                else:
                    status, response = 200, {
                        "ok": True,
                        "result": {"message_id": 1, "date": 0, "chat": {"id": -1001234567, "type": "supergroup"}},
                    }
                self.send_response(status)
                self.send_header("Content-Type", "application/json")
                self.end_headers()
                self.wfile.write(json.dumps(response).encode())

            def log_message(self, *_args):
                pass

        server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.addCleanup(server.server_close)
        Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.shutdown)
        self.enterContext(patch.object(apihelper, "API_URL", f"http://127.0.0.1:{server.server_port}/bot{{0}}/{{1}}"))

    def invoke(self, *args):
        output = io.StringIO()
        with patch.dict(os.environ, self.env, clear=True), contextlib.redirect_stdout(output), contextlib.redirect_stderr(output):
            status = main(list(args))
        return status, output.getvalue()

    def sent_blocks(self, attachments):
        self.assertEqual(len(self.requests), 1)
        path, content_type, body = self.requests[0]
        url = urlsplit(path)
        self.assertEqual(url.path, f"/bot{TOKEN}/sendRichMessage")
        params = parse_qs(url.query)
        self.assertEqual(params["chat_id"], [self.env["TELEGRAM_CHAT_ID"]])
        blocks = json.loads(params["rich_message"][0])["blocks"]
        message = BytesParser(policy=policy.default).parsebytes(
            f"Content-Type: {content_type}\r\n\r\n".encode() + body
        )
        parts = {part.get_param("name", header="Content-Disposition"): part for part in message.iter_parts()}
        documents = [block["document"] for block in blocks if block["type"] == "document"]
        self.assertEqual(len(documents), len(attachments))
        for document, expected in zip(documents, attachments, strict=True):
            key = document["media"].removeprefix("attach://")
            self.assertEqual(parts[key].get_filename(), expected.name)
            self.assertEqual(parts[key].get_payload(decode=True), expected.read_bytes())
        return blocks

    def test_release_sends_kernel_and_release_link(self):
        self.assertEqual(self.invoke("release", str(self.kernel))[0], 0)
        text = json.dumps(self.sent_blocks([self.kernel]), ensure_ascii=False)
        self.assertIn("OnePlus <script>", text)
        self.assertIn("abcdef01", text)
        self.assertIn("https://github.example.com/example/Action-Build/releases/tag/build%20%231%20%28%3Ctest%3E%29", text)
        self.assertIn("刷入前请务必备份", text)

    def test_lgv60_sends_both_packages_in_one_message(self):
        self.assertEqual(self.invoke("lgv60", str(self.kernel), "--zram", str(self.zram))[0], 0)
        text = json.dumps(self.sent_blocks([self.kernel, self.zram]), ensure_ascii=False)
        self.assertIn("LG V60", text)
        self.assertIn("timelm", text)
        self.assertIn("BakaSU", text)
        self.assertIn("35292", text)
        self.assertIn("CST", text)

    def test_missing_secret_or_kernel_skips(self):
        self.assertEqual(self.invoke("release", str(self.kernel.with_suffix(".missing")))[0], 0)
        self.env.pop("TELEGRAM_CHAT_ID")
        self.assertEqual(self.invoke("release", str(self.kernel))[0], 0)
        self.assertEqual(self.requests, [])

    def test_api_failure_is_sanitized_and_not_retried(self):
        self.api_error = True
        status, log = self.invoke("release", str(self.kernel))
        self.assertEqual(status, 1)
        self.assertIn("400", log)
        self.assertNotIn(TOKEN, log)
        self.assertEqual(len(self.requests), 1)
