"""Shows that the page is there at once: `python3 -m unittest test_server`."""

import threading
import unittest
import unittest.mock
import urllib.request

import server


class Server(unittest.TestCase):
    def test_no_question_for_the_name_of_the_mac(self):
        # The answer can take half a minute on GitHub's Macs, and nobody can load the page until then.
        with unittest.mock.patch("socket.getfqdn", side_effect=AssertionError("asked for the name")):
            page = server.Server(("127.0.0.1", 0), server.Handler)
        threading.Thread(target=page.serve_forever, daemon=True).start()
        with urllib.request.urlopen(f"http://127.0.0.1:{page.server_port}/", timeout=5) as reply:
            self.assertIn(b"pim-web-lines", reply.read())
        page.shutdown()
        page.server_close()


if __name__ == "__main__":
    unittest.main()
