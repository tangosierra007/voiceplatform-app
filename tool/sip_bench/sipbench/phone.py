"""The supervised phone test: one real iPhone on the same Wi-Fi, for minutes.
And the media relay, which every call goes through so its gaps can be timed.

Everything that is reachable from the network is in this file. It binds one
private address of this computer and answers one private address, checked
before TLS, SIP or RTP is looked at. FreeSWITCH and the control API stay on
127.0.0.1, so the media goes through here too.
"""

import asyncio
import ipaddress
import random
import socket
import struct

LAN = [ipaddress.ip_network(n) for n in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16")]
MAX_MINUTES = 60
MAX_CONNECTIONS = 8


class PhoneError(Exception):
    pass


def lan_address(text: str, what: str) -> str:
    """One RFC 1918 IPv4 address. No names, ranges, loopback or public ones."""
    try:
        address = ipaddress.IPv4Address(text)
    except ValueError:
        raise PhoneError(f"{what} must be one IPv4 address, not {text!r}") from None
    if not any(address in n for n in LAN):
        raise PhoneError(f"{what} must be a private address (10.x, 172.16-31.x or 192.168.x), not {text}")
    return str(address)


class PhoneMode:
    """The checked settings of `up --phone`."""

    def __init__(self, address: str, allow: str | None, minutes: float):
        self.address = lan_address(address, "--phone")
        if not allow:
            raise PhoneError("--phone needs --allow with the iPhone's address")
        self.allow = lan_address(allow, "--allow")
        if self.allow == self.address:
            raise PhoneError("--allow is the iPhone's address, not this computer's")
        if not 1 <= minutes <= MAX_MINUTES:
            raise PhoneError(f"--minutes must be 1 to {MAX_MINUTES}")
        self.minutes = minutes
        self.dropped = 0

    def is_phone(self, peer) -> bool:
        if peer and peer[0] == self.allow:
            return True
        if not peer or peer[0] != self.address:  # not the bench checking itself
            self.dropped += 1
        return False


class Loopback:
    """The same for an app on this computer: nothing leaves 127.0.0.1."""

    address = allow = "127.0.0.1"

    @staticmethod
    def is_phone(peer) -> bool:
        return True  # only this computer can reach a loopback port


MEDIA_PORTS = 20000, 40000


def bind(address: str, port: int, kind: int) -> socket.socket:
    sock = socket.socket(socket.AF_INET, kind)
    try:
        if kind == socket.SOCK_STREAM:
            sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        sock.bind((address, port))
        sock.setblocking(False)
        return sock
    except OSError as e:
        sock.close()
        raise PhoneError(f"cannot use {address} port {port} on this computer: {e.strerror}") from None


class Door:
    """The TLS port on the network. A stranger is reset before TLS starts."""

    def __init__(self, mode: PhoneMode, port: int, tls, on_link):
        self.mode, self.tls, self.on_link = mode, tls, on_link
        self.sock = bind(mode.address, port, socket.SOCK_STREAM)
        self.sock.listen(8)
        self.open = 0
        self.tasks: set[asyncio.Task] = set()
        self.task = asyncio.create_task(self._serve())

    async def _serve(self) -> None:
        loop = asyncio.get_running_loop()
        while True:
            try:
                sock, peer = await loop.sock_accept(self.sock)
            except OSError:
                await asyncio.sleep(0.1)  # gone already, or out of files
                continue
            if not self.mode.is_phone(peer) or self.open >= MAX_CONNECTIONS:
                sock.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0))
                sock.close()
                continue
            self.open += 1
            task = asyncio.create_task(self._greet(sock))
            self.tasks.add(task)
            task.add_done_callback(self._gone)

    def _gone(self, task: asyncio.Task) -> None:
        self.open -= 1
        self.tasks.discard(task)

    async def _greet(self, sock: socket.socket) -> None:
        loop = asyncio.get_running_loop()
        reader = asyncio.StreamReader(limit=256 * 1024)
        protocol = asyncio.StreamReaderProtocol(reader)
        try:
            transport, _ = await loop.connect_accepted_socket(lambda: protocol, sock, ssl=self.tls,
                                                              ssl_handshake_timeout=10)
        except (OSError, TimeoutError):
            sock.close()
            return
        await self.on_link(reader, asyncio.StreamWriter(transport, protocol, reader, loop))

    def close(self) -> None:
        self.task.cancel()
        self.sock.close()
        for t in self.tasks:
            t.cancel()


class MediaPair:
    """One call's RTP and RTCP, carried between the phone and FreeSWITCH.

    The SRTP inside is not touched: the phone and FreeSWITCH hold the keys.
    `sound` is told of every packet that was passed on.
    """

    def __init__(self, mode: "PhoneMode | Loopback", sound):
        self.mode = mode
        self.sound = sound
        self.engine_port = 0
        self.phone_port = 0
        self.to_phone, self.phone_side = self._two(mode.address)
        try:
            self.to_engine, self.engine_side = self._two("127.0.0.1")
        except PhoneError:
            self._shut(self.to_phone)
            raise
        loop = asyncio.get_running_loop()
        for i in (0, 1):
            loop.add_reader(self.to_phone[i], self._from_phone, i)
            loop.add_reader(self.to_engine[i], self._from_engine, i)

    @staticmethod
    def _two(address: str) -> tuple[list[socket.socket], int]:
        """An even port and the one after it, below the ones macOS gives out
        by itself (49152 up). The app's own come from there, and with one port
        held by both, macOS gives the app's packets to the bench: a call with no
        sound that is nobody's fault."""
        for _ in range(100):
            port = random.randrange(*MEDIA_PORTS, 2)
            try:
                first = bind(address, port, socket.SOCK_DGRAM)
            except PhoneError:
                continue
            try:
                return [first, bind(address, port + 1, socket.SOCK_DGRAM)], port
            except PhoneError:
                first.close()
        raise PhoneError("no free media ports")

    def _from_phone(self, i: int) -> None:
        for data, peer in self._waiting(self.to_phone[i]):
            if self.mode.is_phone(peer) and self.engine_port:
                if self._send(self.to_engine[i], data, ("127.0.0.1", self.engine_port + i)) and i == 0:
                    self.sound.packet("fromApp", data)

    def _from_engine(self, i: int) -> None:
        for data, peer in self._waiting(self.to_engine[i]):
            if peer == ("127.0.0.1", self.engine_port + i) and self.phone_port:
                if self._send(self.to_phone[i], data, (self.mode.allow, self.phone_port + i)) and i == 0:
                    self.sound.packet("toApp", data)

    @staticmethod
    def _waiting(sock: socket.socket):
        for _ in range(50):  # then let the rest of the bench run
            try:
                yield sock.recvfrom(2048)
            except OSError:
                return

    @staticmethod
    def _send(sock: socket.socket, data: bytes, to: tuple[str, int]) -> bool:
        try:
            sock.sendto(data, to)
            return True
        except OSError:
            return False  # like a packet lost on the way

    def _shut(self, socks: list[socket.socket]) -> None:
        for s in socks:
            s.close()

    def close(self) -> None:
        loop = asyncio.get_running_loop()
        for s in (*self.to_phone, *self.to_engine):
            loop.remove_reader(s)
        self._shut(self.to_phone)
        self._shut(self.to_engine)
