"""The control API: HTTP and JSON on 127.0.0.1."""

import asyncio
import json
from http import HTTPStatus
from urllib.parse import parse_qsl, urlsplit

from .bench import Bench, RequestError
from .calls import Call, USERS
from .engine import EngineError

MAX_BODY = 64 * 1024


class Control:
    def __init__(self, bench: Bench):
        self.bench = bench
        self.server: asyncio.Server | None = None

    async def listen(self) -> None:
        self.server = await asyncio.start_server(self._serve, "127.0.0.1", self.bench.control_port)

    def close(self) -> None:
        if self.server:
            self.server.close()

    async def _serve(self, reader, writer) -> None:
        try:
            status, answer = await self._one(reader)
        except RequestError as e:
            status, answer = e.status, {"error": str(e)}
        except (EngineError, ValueError, TypeError, KeyError) as e:
            status, answer = 500, {"error": f"{type(e).__name__}: {e}"}
        except (OSError, asyncio.IncompleteReadError):
            writer.close()
            return
        body = json.dumps(answer).encode()
        writer.write(f"HTTP/1.1 {status} {HTTPStatus(status).phrase}\r\nContent-Type: application/json\r\n"
                     f"Content-Length: {len(body)}\r\nConnection: close\r\n\r\n".encode() + body)
        try:
            await writer.drain()
        except OSError:
            pass
        writer.close()

    async def _one(self, reader) -> tuple[int, dict]:
        start = (await reader.readline()).decode("latin-1").split()
        if len(start) != 3:
            raise RequestError(400, "not HTTP")
        method, target = start[0], urlsplit(start[1])
        headers = {}
        while (line := (await reader.readline()).decode("latin-1").strip()):
            name, _, value = line.partition(":")
            headers[name.lower()] = value.strip()
        # A web page open on this computer must not be able to drive the bench.
        host = headers.get("host", "").rsplit(":", 1)[0]
        if "origin" in headers or host not in ("127.0.0.1", "localhost"):
            raise RequestError(403, "local tools only")
        length = int(headers.get("content-length") or 0)
        if not 0 <= length <= MAX_BODY:
            raise RequestError(413, "body too big")
        raw = await reader.readexactly(length)
        try:
            body = json.loads(raw) if raw else {}
        except ValueError:
            raise RequestError(400, "the body is not JSON") from None
        if not isinstance(body, dict):
            raise RequestError(400, "the body must be a JSON object")
        return 200, await self._route(method, target.path.strip("/").split("/"), dict(parse_qsl(target.query)), body)

    async def _route(self, method: str, path: list[str], query: dict, body: dict) -> dict:
        bench = self.bench
        match (method, *path):
            case ("GET", "health"):
                return bench.health()
            case ("GET", "check"):
                return await bench.check()
            case ("POST", "reset"):
                await bench.reset()
                return bench.health()
            case ("POST", "restart"):
                down = body.get("downSeconds", 0)
                if not isinstance(down, (int, float)) or not 0 <= down <= 300:
                    raise RequestError(400, "downSeconds must be 0 to 300")
                await bench.restart(down)
                return bench.health()
            case ("POST", "refuse"):
                user, on = body.get("user"), body.get("on")
                if not isinstance(on, bool) or user not in [name for name, _ in USERS]:
                    raise RequestError(400, "refuse needs a user of the bench, and on: true or false")
                (bench.relay.refusing.add if on else bench.relay.refusing.discard)(user)
                if on:
                    bench.relay.refusals.clear()
                return {"refusing": sorted(bench.relay.refusing), "refusals": bench.relay.refusals}
            case ("GET", "refusals"):
                return {"refusing": sorted(bench.relay.refusing), "refusals": bench.relay.refusals}
            case ("POST", "cut"):
                down = body.get("downSeconds", 0)
                if not isinstance(down, (int, float)) or not 0 <= down <= 300:
                    raise RequestError(400, "downSeconds must be 0 to 300")
                return {"cut": bench.relay.cut_links(down)}
            case ("POST", "ring"):
                return {"id": (await bench.ring(body)).id}
            case ("GET", "calls"):
                for c in bench.relay.calls:
                    await bench.refresh(c)
                return {"calls": [c.facts() for c in bench.relay.calls]}
            case ("GET", "calls", cid):
                call = self._call(cid)
                if wanted := query.get("waitFor"):
                    if wanted not in ("ringing", "answered", "ended"):
                        raise RequestError(400, "waitFor must be ringing, answered or ended")
                    if not await call.wait_for(wanted, min(float(query.get("timeout", 20)), 600)):
                        raise RequestError(408, f"{call.id} is {call.state}, not {wanted}")
                await bench.refresh(call)
                return call.facts()
            case ("POST", "calls", cid, "do"):
                call = self._call(cid)
                await bench.act(call, body.get("action", ""))
                return call.facts()
            case ("GET", "trace"):
                return {"messages": bench.relay.trace}
        raise RequestError(404, "no such request; see tool/sip_bench/README.md")

    def _call(self, cid: str) -> Call:
        calls = self.bench.relay.calls
        call = calls[-1] if cid == "latest" and calls else next((c for c in calls if c.id == cid), None)
        if call is None:
            raise RequestError(404, f"no call {cid}")
        return call
