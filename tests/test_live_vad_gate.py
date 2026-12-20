"""Tests that silence never calls backend.send_audio in LiveAgent."""

import asyncio
import math
import struct
from unittest.mock import AsyncMock

from freefall.live.agent import LiveAgent


class _Clock:
    def __init__(self):
        self.t = 0.0

    def now(self):
        return self.t


class _Session:
    def __init__(self):
        self.clock = _Clock()
        self.emitted = []

    async def emit(self, typ, **data):
        self.emitted.append((typ, data))


def _tone(samples: int = 960, amp: int = 10000, freq: float = 440.0, rate: int = 24000) -> bytes:
    return struct.pack(f"<{samples}h", *(int(amp * math.sin(2 * math.pi * freq * i / rate)) for i in range(samples)))


def _silence(samples: int = 960) -> bytes:
    return b"\x00\x00" * samples


def test_silent_buffer_never_calls_send_audio():
    async def run():
        backend = AsyncMock()
        backend.full_duplex = False
        agent = LiveAgent(_Session(), backend, resolver=None, decider=None)
        pump = asyncio.create_task(agent._audio())
        for _ in range(30):
            agent.feed_audio(_silence())
        agent.audio_q.put_nowait(None)
        await pump
        backend.send_audio.assert_not_awaited()
        backend.send_audio_end.assert_not_awaited()

    asyncio.run(run())


def test_speech_then_hangover_sends_audio_and_ends():
    async def run():
        backend = AsyncMock()
        backend.full_duplex = False
        agent = LiveAgent(_Session(), backend, resolver=None, decider=None)
        pump = asyncio.create_task(agent._audio())
        # Pre-silence (dropped), then speech (> 90 ms), then hangover (> 500 ms).
        for _ in range(5):
            agent.feed_audio(_silence())
        for _ in range(5):  # 200 ms speech
            agent.feed_audio(_tone())
        for _ in range(20):  # 800 ms silence
            agent.feed_audio(_silence())
        agent.audio_q.put_nowait(None)
        await pump
        assert backend.send_audio.await_count > 0
        backend.send_audio_end.assert_awaited_once()

    asyncio.run(run())
