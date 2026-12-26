import asyncio
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from sipbench.engine import EventSocket  # noqa: E402


class Answers(unittest.TestCase):
    def test_a_cancelled_command_does_not_shift_the_answers(self):
        async def run():
            async def server(reader, writer):
                writer.write(b"Content-Type: auth/request\n\n")
                while line := await reader.readline():
                    if line == b"\n":
                        continue
                    if line.startswith(b"api "):
                        await asyncio.sleep(0.05)
                        body = line[4:].strip()
                        writer.write(b"Content-Type: api/response\nContent-Length: %d\n\n%s" % (len(body), body))
                    else:
                        writer.write(b"Content-Type: command/reply\nReply-Text: +OK\n\n")
                writer.close()
            s = await asyncio.start_server(server, "127.0.0.1", 0)
            events = await EventSocket.connect(s.sockets[0].getsockname()[1], "x", lambda e: None)
            lost = asyncio.create_task(events.api("one"))
            await asyncio.sleep(0.01)
            lost.cancel()
            answers = [await events.api("two"), await events.api("three")]
            await events.close()
            s.close()
            return answers
        self.assertEqual(asyncio.run(run()), ["two", "three"])


if __name__ == "__main__":
    unittest.main()
