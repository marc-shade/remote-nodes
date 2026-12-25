# /// script
# requires-python = "==3.13.*"
# dependencies = ["asyncssh==2.25.0"]
# ///
"""Interoperability endpoint. Bind only loopback and never execute a command."""
import asyncio
import hmac
import json
import os
import sys
import asyncssh

LOOPBACK = "127.0.0.1"

async def echo(reader, writer):
    try:
        while chunk := await reader.read(32768):
            writer.write(chunk)
            await writer.drain()
    finally:
        writer.close()
        await writer.wait_closed()

class PTY(asyncssh.SSHServerSession):
    def connection_made(self, chan):
        self.chan = chan
        self.size = None

    def pty_requested(self, term_type, term_size, term_modes):
        self.size = term_size[:2]
        return term_type == "xterm-256color" and min(self.size) > 0

    def shell_requested(self):
        return self.size is not None

    def session_started(self):
        self.show_size()

    def terminal_size_changed(self, width, height, pixwidth, pixheight):
        self.size = width, height
        self.show_size()

    def show_size(self):
        self.chan.write(("%dx%d\n" % self.size).encode())

    def data_received(self, data, datatype):
        self.chan.write(data)

async def main():
    ephemeral = os.environ.get("RN_TEST_SESSION")
    if not ephemeral:
        sys.exit("Requires a one-use test session from the parent process.")
    host = asyncssh.generate_private_key("ssh-ed25519")
    validation = dict(password=0, forward=0, key=0)
    public = None
    target = await asyncio.start_server(echo, LOOPBACK, 0)
    port = target.sockets[0].getsockname()[1]

    class Server(asyncssh.SSHServer):
        def password_auth_supported(self):
            return True

        def public_key_auth_supported(self):
            return public is not None

        def validate_public_key(self, username, key):
            validation["key"] += 1
            return username == "test" and public is not None and public == key

        def validate_password(self, username, supplied):
            validation["password"] += 1
            return username == "test" and hmac.compare_digest(ephemeral, supplied)

        def session_requested(self):
            return PTY()

        def connection_requested(self, dest_host, dest_port, orig_host, orig_port):
            if dest_host != LOOPBACK or dest_port != port:
                return False
            validation["forward"] += 1
            return True

    listener = await asyncssh.listen(LOOPBACK, 0, server_factory=Server, server_host_keys=[host],
                                     encoding=None, line_editor=False)
    try:
        print(json.dumps({"ssh": listener.get_port(), "port": port,
                          "fingerprint": host.get_fingerprint()}), flush=True)
        while line := await asyncio.to_thread(sys.stdin.buffer.readline):
            event = json.loads(line)
            if "allow" in event:
                public = asyncssh.import_public_key(event["allow"])
            print(json.dumps(validation), flush=True)
    finally:
        listener.close()
        target.close()
        await listener.wait_closed()
        await target.wait_closed()

if __name__ == "__main__":
    if sys.stdin.isatty() or sys.stdout.isatty():
        sys.exit("Run through the Swift tests with a private pipe.")
    asyncio.run(main())
