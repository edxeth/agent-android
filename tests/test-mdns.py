"""Exercise the launcher's real DNS parser with a deterministic UDP boundary."""
import contextlib
import io
import os
from pathlib import Path
import socket
import struct
import sys
import unittest
from unittest.mock import patch

source = Path(sys.argv.pop(1)).read_text()
program = source.split("discover_adb_mdns() {", 1)[1].split("<<'PY'\n", 1)[1].split("\nPY\n}", 1)[0]
PHONE_IP = "192.0.2.2"
ADB_PORT = 47000
MDNS_PORT = 5353
GROUP = "224.0.0.251"

# A DNS SRV answer advertises port 47000. It is independent of the parser.
service = b"\x07fixture\x10_adb-tls-connect\x04_tcp\x05local\0"
target = b"\x05phone\x05local\0"
rdata = struct.pack("!HHH", 0, 0, ADB_PORT) + target
answer = (struct.pack("!HHHHHH", 0, 0x8400, 0, 1, 0, 0) + service
          + struct.pack("!HHIH", 33, 1, 120, len(rdata)) + rdata)


class Network:
    def __init__(self, responding_host):
        self.responding_host = responding_host
        self.now = 0.0
        self.timeout = 0.35
        self.responses = []

    def setsockopt(self, *args):
        pass

    def bind(self, address):
        pass

    def settimeout(self, timeout):
        self.timeout = timeout

    def sendto(self, query, destination):
        header = struct.unpack_from("!HHHHHH", query)
        if header[1] & 0x8000 or header[2] != 1:
            raise AssertionError("Expected a DNS query with one question")
        if query[12:] != b"\x10_adb-tls-connect\x04_tcp\x05local\0\x00\x0c\x00\x01":
            raise AssertionError("Expected an ADB service PTR query")
        if destination == (self.responding_host, MDNS_PORT):
            self.responses.append((answer, (PHONE_IP, MDNS_PORT)))
        return len(query)

    def recvfrom(self, size):
        if self.responses:
            return self.responses.pop(0)
        self.now += self.timeout
        raise socket.timeout()


class DiscoveryTest(unittest.TestCase):
    def discover(self, hint, responding_host):
        network = Network(responding_host)
        output = io.StringIO()
        with patch.dict(os.environ, {"SCRCPY_MDNS_HOST": hint}), \
                patch("socket.socket", return_value=network), \
                patch("time.monotonic", side_effect=lambda: network.now), \
                contextlib.redirect_stdout(output), \
                self.assertRaises(SystemExit) as stopped:
            exec(compile(program, "embedded-mdns", "exec"), {"__name__": "__main__"})
        return stopped.exception.code, output.getvalue()

    def test_cached_host_works_when_multicast_is_not_delivered(self):
        self.assertEqual((0, f"{PHONE_IP}\t{ADB_PORT}\n"), self.discover(PHONE_IP, PHONE_IP))

    def test_multicast_still_discovers_an_unknown_address(self):
        self.assertEqual((0, f"{PHONE_IP}\t{ADB_PORT}\n"), self.discover("", GROUP))

    def test_no_reply_is_not_a_success(self):
        self.assertEqual((1, ""), self.discover(PHONE_IP, None))


if __name__ == "__main__":
    unittest.main()
