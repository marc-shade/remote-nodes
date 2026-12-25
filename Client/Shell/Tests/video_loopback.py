# /// script
# requires-python = "==3.13.*"
# dependencies = ["asyncssh==2.25.0"]
# ///
"""Isolated SSH transport for the video channel tests. Never execute a command."""
import asyncio
import hmac
import json
import os
import sys

import asyncssh

LOOPBACK = "127.0.0.1"
COMMAND = 'exec "$HOME/.local/bin/remote-nodes-video"'


async def echo(reader, writer):
    try:
        while chunk := await reader.read(32768):
            writer.write(chunk)
            await writer.drain()
    finally:
        writer.close()
        await writer.wait_closed()


async def main():
    ephemeral = os.environ.get("RN_TEST_SESSION")
    if not ephemeral or sys.stdin.isatty() or sys.stdout.isatty():
        sys.exit("Run through the private test pipes.")

    host = asyncssh.generate_private_key("ssh-ed25519")
    desktop = await asyncio.start_server(echo, LOOPBACK, 0)
    port = desktop.sockets[0].getsockname()[1]
    counts = dict(logins=0, forwards=0, sessions=0, execs=0, closed=0, ptys=0)
    mode = "echo"
    allow_open = asyncio.Event()

    class Session(asyncssh.SSHServerSession):
        def connection_made(self, chan):
            self.chan = chan
            self.mode = mode
            self.header = None

        def connection_lost(self, exc):
            if self.header:
                self.header.cancel()
            counts["closed"] += 1

        def pty_requested(self, *args):
            counts["ptys"] += 1
            return self.mode == "shell"

        def shell_requested(self):
            return self.mode == "shell"

        def exec_requested(self, command):
            if command != COMMAND:
                return False
            counts["execs"] += 1
            if self.mode == "stall":
                return None  # Withhold SSH_MSG_CHANNEL_SUCCESS until the client closes.
            return self.mode == "echo"

        def session_started(self):
            if self.mode == "echo":
                self.chan.write_stderr(b"diagnostic\n")
                # A separate packet must satisfy the same outstanding read.
                self.header = asyncio.get_running_loop().call_later(0.1, self.chan.write, b"\x00\xff")

        def data_received(self, data, datatype):
            self.chan.write(data)

    async def delayed_open():
        await allow_open.wait()
        return Session()

    class Server(asyncssh.SSHServer):
        def password_auth_supported(self):
            return True

        def validate_password(self, username, supplied):
            counts["logins"] += 1
            return username == "test" and hmac.compare_digest(ephemeral, supplied)

        def connection_requested(self, dest_host, dest_port, orig_host, orig_port):
            if dest_host != LOOPBACK or dest_port != port:
                return False
            counts["forwards"] += 1
            return True

        def session_requested(self):
            counts["sessions"] += 1
            if mode == "deny":
                return False
            if mode == "delay":
                return delayed_open()
            return Session()

    server = await asyncssh.listen(LOOPBACK, 0, server_factory=Server, server_host_keys=[host],
                                   encoding=None, line_editor=False)
    try:
        print(json.dumps({"ssh": server.get_port(), "port": port,
                          "fingerprint": host.get_fingerprint()}), flush=True)
        while line := await asyncio.to_thread(sys.stdin.buffer.readline):
            mode = json.loads(line).get("mode", mode)
            if mode == "resume":
                allow_open.set()
            print(json.dumps(counts), flush=True)
    finally:
        server.close()
        desktop.close()
        await server.wait_closed()
        await desktop.wait_closed()


if __name__ == "__main__":
    asyncio.run(main())
