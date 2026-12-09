#!/usr/bin/env python3
"""PC-side host tool for the FPGA FX2 link (rtl/fx2_pc_link.sv).

Reuses the validated WinUSB helper from the handwriting-ML project
(D:/fpga/cyclone2-handwriting-ml/python/fx2_winusb_ui.py, class FX2 with
out_pipe/in_pipe) and the overlapped transfer pattern from
/d/fpga/fx2-loopback/fx2_loopback_test.py (WinUsb_WritePipe / WinUsb_ReadPipe
+ OVERLAPPED).  EP2 OUT = out_pipe, EP6 IN = in_pipe (discovered by FX2.open).

Wire protocol (16-bit little-endian words, must match rtl/fx2_pc_link.sv):

  FPGA->PC frame mirror on EP6 IN (108 words = 216 bytes, a multiple of the
  FX2 firmware's 24-byte EP6 AUTOINLEN so the packet auto-commits):
      0x5AA5, session_lo, 0x0000, 98 pixel words, 0xA55A, 0x0000 x6 (pad)
      pixel word k = {pixel[2k+1], pixel[2k]}  (low nibble = even pixel)
  FPGA->PC result on EP6 IN (12 words = 24 bytes = exactly 1x the FX2
  firmware's 24-byte EP6 AUTOINLEN, so it auto-commits, no PKTEND):
      0xC33C, session_lo, 0x0000, {accepted,3'b0,digit} low byte, confidence,
      margin, cycles_lo, cycles_hi, 0x3CC3, 0x0000, 0x0000, 0x0000 (pad)
  PC->FPGA command on EP2 OUT (3 words):
      0xA5A5, cmd (0x0001 finish, 0x0002 clear), session_lo

Per SPEC section 7 a result whose session does not match the collected frame
mirror is rejected.

CLI:
  --selftest    offline: feed synthetic captured byte streams through the
                decoder/validator, print PASS (no device needed)
  --read        live: open the device and read/validate EP6 IN packets
  --finish      live: send the finish command (0x0001) on EP2 OUT
  --clear       live: send the clear command (0x0002) on EP2 OUT
"""
from __future__ import annotations

import argparse
import ctypes
import struct
import sys
from ctypes import wintypes

# Reuse the validated WinUSB helper; do not copy it.  Avoid dropping .pyc
# files into the other project directory.
sys.dont_write_bytecode = True
sys.path.insert(0, r"D:\fpga\cyclone2-handwriting-ml\python")
from fx2_winusb_ui import FX2, OVERLAPPED  # noqa: E402

# ---- protocol constants (must match rtl/fx2_pc_link.sv exactly) ----
MIRROR_MARKER = 0x5AA5
MIRROR_TRAILER = 0xA55A
MIRROR_PIXEL_WORDS = 98                    # 98 words x 2 nibbles = 196 pixels
MIRROR_WORDS = 3 + MIRROR_PIXEL_WORDS + 1 + 6  # header+98 pixel+trailer+6 pad = 108 (216 B = 9x24 B AUTOIN)
PIXEL_COUNT = 2 * MIRROR_PIXEL_WORDS       # 196
FRAME_SIDE = 14                            # 14x14 logical ML frame

RESULT_MARKER = 0xC33C
RESULT_TRAILER = 0x3CC3
RESULT_WORDS = 12                          # 9 content words + 3 pad (24 B = 2x12 B AUTOIN)

CMD_MARKER = 0xA5A5
CMD_FINISH = 0x0001
CMD_CLEAR = 0x0002
CMD_WORDS = 3
RESERVED_WORD = 0x0000

READ_CHUNK = 512  # bytes requested per EP6 IN overlapped read


class ProtocolError(ValueError):
    """A packet failed marker/length/field validation."""


# ---------------- word/byte packing ----------------

def pack_words(words: list[int]) -> bytes:
    return struct.pack("<%dH" % len(words), *words)


def unpack_words(data: bytes) -> list[int]:
    n = len(data) // 2
    return list(struct.unpack("<%dH" % n, data[:n * 2]))


def pack_command(cmd: int, session_lo: int = 0) -> bytes:
    """PC->FPGA command on EP2 OUT: 0xA5A5, cmd, session_lo (3 words)."""
    if cmd not in (CMD_FINISH, CMD_CLEAR):
        raise ProtocolError(f"unknown command 0x{cmd:04X}")
    return pack_words([CMD_MARKER, cmd, session_lo & 0xFFFF])


def build_mirror_words(session: int, pixels: list[int]) -> list[int]:
    """Synthesize an FPGA->PC mirror packet (selftest vector / documentation)."""
    if len(pixels) != PIXEL_COUNT:
        raise ProtocolError(f"mirror needs {PIXEL_COUNT} pixels, got {len(pixels)}")
    words = [MIRROR_MARKER, session & 0xFFFF, RESERVED_WORD]
    for k in range(MIRROR_PIXEL_WORDS):
        words.append(((pixels[2 * k + 1] & 0xF) << 4) | (pixels[2 * k] & 0xF))
    words.append(MIRROR_TRAILER)
    words.extend([RESERVED_WORD] * 6)  # pad to 108 words = 216 B = 9x24 B AUTOIN
    return words


def build_result_words(session: int, accepted: bool, digit: int,
                       confidence: int, margin: int, cycles: int) -> list[int]:
    """Synthesize an FPGA->PC result packet (selftest vector / documentation)."""
    if not 0 <= digit <= 9:
        raise ProtocolError(f"digit out of range: {digit}")
    if not 0 <= confidence <= 0xFF:
        raise ProtocolError(f"confidence out of range: {confidence}")
    if not 0 <= margin <= 0xFFFF:
        raise ProtocolError(f"margin out of range: {margin}")
    if not 0 <= cycles <= 0xFFFFFFFF:
        raise ProtocolError(f"cycles out of range: {cycles}")
    status = (0x80 if accepted else 0x00) | digit  # {accepted,3'b0,digit}
    return [RESULT_MARKER, session & 0xFFFF, RESERVED_WORD, status, confidence,
            margin, cycles & 0xFFFF, (cycles >> 16) & 0xFFFF, RESULT_TRAILER,
            RESERVED_WORD, RESERVED_WORD, RESERVED_WORD]  # pad to 12 words


# ---------------- packet decoders (marker validation) ----------------

def decode_mirror(words: list[int]) -> dict:
    """Validate and decode a 108-word frame mirror packet (trailer at index 101, then 6 pad words)."""
    if len(words) != MIRROR_WORDS:
        raise ProtocolError(f"mirror must be {MIRROR_WORDS} words, got {len(words)}")
    if words[0] != MIRROR_MARKER:
        raise ProtocolError(f"bad mirror marker 0x{words[0]:04X}")
    if words[2] != RESERVED_WORD:
        raise ProtocolError(f"mirror reserved word must be 0x0000, got 0x{words[2]:04X}")
    if words[101] != MIRROR_TRAILER:
        raise ProtocolError(f"bad mirror trailer 0x{words[101]:04X}")
    for k in range(102, MIRROR_WORDS):
        if words[k] != RESERVED_WORD:
            raise ProtocolError(f"mirror pad word {k} must be 0x0000, got 0x{words[k]:04X}")
    pixels = []
    for k in range(MIRROR_PIXEL_WORDS):
        w = words[3 + k]
        if w & 0xFF00:
            raise ProtocolError(f"pixel word {k} has nonzero high byte 0x{w:04X}")
        pixels.append(w & 0xF)          # pixel[2k]   = low nibble
        pixels.append((w >> 4) & 0xF)   # pixel[2k+1] = high nibble
    return {"type": "mirror", "session": words[1], "pixels": pixels}


def decode_result(words: list[int]) -> dict:
    """Validate and decode a 12-word result packet (trailer at index 8, then 3 pad words)."""
    if len(words) != RESULT_WORDS:
        raise ProtocolError(f"result must be {RESULT_WORDS} words, got {len(words)}")
    if words[0] != RESULT_MARKER:
        raise ProtocolError(f"bad result marker 0x{words[0]:04X}")
    if words[2] != RESERVED_WORD:
        raise ProtocolError(f"result reserved word must be 0x0000, got 0x{words[2]:04X}")
    if words[8] != RESULT_TRAILER:
        raise ProtocolError(f"bad result trailer 0x{words[8]:04X}")
    for k in (9, 10, 11):
        if words[k] != RESERVED_WORD:
            raise ProtocolError(f"result pad word {k} must be 0x0000, got 0x{words[k]:04X}")
    status = words[3]
    if status & 0xFF00:
        raise ProtocolError(f"result status high byte must be 0, got 0x{status:04X}")
    accepted = bool(status & 0x80)
    digit = status & 0xF
    if digit > 9:
        raise ProtocolError(f"digit out of range: {digit}")
    if words[4] & 0xFF00:
        raise ProtocolError(f"confidence high byte must be 0, got 0x{words[4]:04X}")
    return {
        "type": "result",
        "session": words[1],
        "accepted": accepted,
        "digit": digit,
        "confidence": words[4] & 0xFF,
        "margin": words[5],
        "cycles": words[6] | (words[7] << 16),
    }


def decode_packet(words: list[int]) -> dict:
    """Decode one packet, dispatching on the leading marker."""
    if not words:
        raise ProtocolError("empty packet")
    if words[0] == MIRROR_MARKER:
        return decode_mirror(words)
    if words[0] == RESULT_MARKER:
        return decode_result(words)
    raise ProtocolError(f"unknown packet marker 0x{words[0]:04X}")


# ---------------- EP6 IN byte-stream reassembly ----------------

class PacketStream:
    """Reassembles the EP6 IN byte stream into validated packets.

    Handles arbitrary USB packetization: packets may be split across reads,
    preceded by garbage, or arrive in any order.
    """

    MARKERS = (MIRROR_MARKER, RESULT_MARKER)

    def __init__(self) -> None:
        self._buf = bytearray()

    def feed(self, data: bytes) -> list[dict]:
        self._buf += data
        packets: list[dict] = []
        while True:
            nwords = len(self._buf) // 2
            if nwords == 0:
                break
            words = unpack_words(bytes(self._buf[:nwords * 2]))
            idx = next((i for i, w in enumerate(words) if w in self.MARKERS), None)
            if idx is None:
                # No marker in the complete words: they are garbage (a marker
                # is always a whole word).  Keep only a possible odd tail byte.
                self._buf = self._buf[nwords * 2:]
                break
            if idx > 0:
                del self._buf[:idx * 2]  # drop garbage before the marker
                continue
            need = MIRROR_WORDS if words[0] == MIRROR_MARKER else RESULT_WORDS
            if nwords < need:
                break  # wait for the rest of the packet
            try:
                packets.append(decode_packet(words[:need]))
                del self._buf[:need * 2]
            except ProtocolError:
                del self._buf[:2]  # resync past the bad marker
        return packets


# ---------------- session match check (SPEC section 7) ----------------

class SessionTracker:
    """Enforce SPEC section 7: a result is accepted only when its session
    matches the frame mirror being collected; mismatched sessions are
    rejected.  A result that arrives before any mirror (the RTL TX engine
    gives the result priority) is held pending and validated when the
    matching mirror arrives."""

    def __init__(self, window: int = 8) -> None:
        self.mirror_sessions: list[int] = []
        self.pending: list[dict] = []
        self.rejected: list[dict] = []
        self.window = window

    def observe(self, pkt: dict) -> str:
        """Returns 'mirror', 'result', 'pending' or 'rejected'."""
        if pkt["type"] == "mirror":
            self.mirror_sessions.append(pkt["session"])
            self.mirror_sessions = self.mirror_sessions[-self.window:]
            for p in list(self.pending):
                self.pending.remove(p)
                if p["session"] != pkt["session"]:
                    self.rejected.append(p)  # pending result never matched
            return "mirror"
        if pkt["session"] in self.mirror_sessions:
            return "result"
        if not self.mirror_sessions:
            self.pending.append(pkt)  # result may precede its mirror
            return "pending"
        self.rejected.append(pkt)
        return "rejected"


# ---------------- live transfers (fx2-loopback pattern) ----------------

def transfer(dev: FX2, fn, pipe: int, payload: bytes, label: str) -> bytes:
    """One overlapped bulk transfer via WinUsb_WritePipe/ReadPipe + OVERLAPPED."""
    buf = ctypes.create_string_buffer(payload, len(payload))
    done = wintypes.ULONG()
    event = dev.k32.CreateEventW(None, True, False, None)
    if not event:
        raise OSError("CreateEventW failed")
    ov = OVERLAPPED()
    ov.hEvent = event
    try:
        ok = fn(dev.usb, pipe, buf, len(payload), ctypes.byref(done), ctypes.byref(ov))
        if not ok:
            code = dev.k32.GetLastError()
            if code != 997:  # ERROR_IO_PENDING
                raise OSError(f"{label} failed (Windows error {code})")
            if dev.k32.WaitForSingleObject(event, 3000) != 0:
                dev.k32.CancelIoEx(dev.dev, ctypes.byref(ov))
                raise TimeoutError(f"{label} timed out")
            if not dev.wusb.WinUsb_GetOverlappedResult(dev.usb, ctypes.byref(ov),
                                                       ctypes.byref(done), False):
                raise OSError(f"{label} overlapped result failed")
        return bytes(buf.raw[:done.value])
    finally:
        dev.k32.CloseHandle(event)


def render_frame(pixels: list[int]) -> str:
    return "\n".join(
        " ".join(f"{pixels[r * FRAME_SIDE + c]:X}" for c in range(FRAME_SIDE))
        for r in range(FRAME_SIDE)
    )


def do_read(args: argparse.Namespace) -> int:
    dev = FX2()
    try:
        print(dev.open())
        stream = PacketStream()
        tracker = SessionTracker()
        seen = 0
        print("reading EP6 IN packets (Ctrl+C to stop) ...")
        while args.count <= 0 or seen < args.count:
            try:
                data = transfer(dev, dev.wusb.WinUsb_ReadPipe, dev.in_pipe,
                                b"\x00" * READ_CHUNK, "EP6 read")
            except TimeoutError:
                continue  # no packet within the pipe timeout; keep polling
            for pkt in stream.feed(data):
                seen += 1
                status = tracker.observe(pkt)
                if pkt["type"] == "mirror":
                    print(f"[{seen}] mirror session=0x{pkt['session']:04X} "
                          f"pixels={len(pkt['pixels'])} status={status}")
                    if args.show_frame:
                        print(render_frame(pkt["pixels"]))
                else:
                    print(f"[{seen}] result session=0x{pkt['session']:04X} "
                          f"digit={pkt['digit']} accepted={int(pkt['accepted'])} "
                          f"confidence={pkt['confidence']} margin=0x{pkt['margin']:04X} "
                          f"cycles={pkt['cycles']} status={status}")
                    if status == "rejected":
                        print(f"    REJECTED per SPEC section 7: result session "
                              f"0x{pkt['session']:04X} does not match the collected "
                              f"frame mirror session")
        print(f"read done: {seen} packets, {len(tracker.rejected)} rejected, "
              f"{len(tracker.pending)} unmatched pending")
        return 0
    finally:
        dev.close()


def do_command(args: argparse.Namespace, cmd: int, name: str) -> int:
    dev = FX2()
    try:
        print(dev.open())
        payload = pack_command(cmd, args.session)
        sent = transfer(dev, dev.wusb.WinUsb_WritePipe, dev.out_pipe,
                        payload, "EP2 write")
        words = unpack_words(payload)
        print(f"sent {name} command on EP2 OUT 0x{dev.out_pipe:02X}: "
              + " ".join(f"0x{w:04X}" for w in words)
              + f" ({len(sent)} bytes)")
        return 0
    finally:
        dev.close()


# ---------------- offline selftest ----------------

def selftest() -> int:
    checks = 0

    def ok(cond: bool, label: str) -> None:
        nonlocal checks
        if not cond:
            raise AssertionError("selftest FAILED: " + label)
        checks += 1
        print(f"ok {checks:2d} - {label}")

    def raises(fn, label: str) -> None:
        nonlocal checks
        try:
            fn()
        except ProtocolError:
            checks += 1
            print(f"ok {checks:2d} - {label}")
            return
        raise AssertionError("selftest FAILED (no ProtocolError): " + label)

    # 1-3: command packing round-trip (PC->FPGA, EP2 OUT)
    payload = pack_command(CMD_FINISH, 0x1234)
    ok(len(payload) == CMD_WORDS * 2, "finish command is 3 words / 6 bytes")
    ok(unpack_words(payload) == [CMD_MARKER, CMD_FINISH, 0x1234],
       "finish command words = 0xA5A5, 0x0001, session_lo")
    ok(unpack_words(pack_command(CMD_CLEAR, 0xFFFF)) == [CMD_MARKER, CMD_CLEAR, 0xFFFF],
       "clear command words = 0xA5A5, 0x0002, session_lo")
    raises(lambda: pack_command(0x0003, 0), "unknown command rejected")

    # 4-5: mirror packet build + decode round-trip
    session = 0x00AB
    pixels = [(i * 7 + 3) % 16 for i in range(PIXEL_COUNT)]
    mwords = build_mirror_words(session, pixels)
    ok(len(mwords) == MIRROR_WORDS, "mirror packet is 102 words")
    mpayload = pack_words(mwords)
    ok(len(mpayload) == MIRROR_WORDS * 2, "mirror packet is 204 bytes on the wire")
    mpkt = decode_packet(unpack_words(mpayload))
    ok(mpkt["type"] == "mirror" and mpkt["session"] == session
       and mpkt["pixels"] == pixels, "mirror decode round-trips session + 196 pixels")
    pix = [0] * PIXEL_COUNT
    pix[0], pix[1] = 0xA, 0x5
    ok(build_mirror_words(0, pix)[3] == 0x005A,
       "pixel word k = {pixel[2k+1], pixel[2k]} (low nibble = even pixel)")

    # 6-7: result packet build + decode round-trip
    rwords = build_result_words(session, True, 7, 200, 0xBEEF, 0x01234567)
    ok(len(rwords) == RESULT_WORDS and rwords[3] == 0x0087 and rwords[4] == 0x00C8,
       "result status word = {accepted,3'b0,digit} low byte, confidence in low byte")
    rpayload = pack_words(rwords)
    ok(len(rpayload) == RESULT_WORDS * 2, "result packet is 12 words / 24 bytes (2x12B AUTOIN)")
    rpkt = decode_packet(unpack_words(rpayload))
    ok(rpkt == {"type": "result", "session": session, "accepted": True, "digit": 7,
                "confidence": 200, "margin": 0xBEEF, "cycles": 0x01234567},
       "result decode round-trips all fields")
    ok(decode_result(build_result_words(1, False, 0, 0, 0, 0))["accepted"] is False,
       "result with accepted=0 decodes")

    # 8: marker / length / field validation rejects bad packets
    raises(lambda: decode_packet([0x1234] + [0] * 8), "unknown marker rejected")
    raises(lambda: decode_mirror(mwords[:MIRROR_WORDS - 1]), "short mirror rejected")
    bad = list(mwords); bad[101] = 0x0000
    raises(lambda: decode_mirror(bad), "bad mirror trailer rejected")
    bad = list(mwords); bad[105] = 0x0001
    raises(lambda: decode_mirror(bad), "nonzero mirror pad rejected")
    bad = list(mwords); bad[2] = 0x0001
    raises(lambda: decode_mirror(bad), "mirror reserved word must be 0x0000")
    bad = list(mwords); bad[3] = 0xFF00
    raises(lambda: decode_mirror(bad), "pixel word high byte must be 0")
    bad = list(rwords); bad[8] = 0x0000
    raises(lambda: decode_result(bad), "bad result trailer rejected")
    bad = list(rwords); bad[10] = 0x0001
    raises(lambda: decode_result(bad), "nonzero result pad rejected")
    bad = list(rwords); bad[3] = 0x008A  # digit 10
    raises(lambda: decode_result(bad), "digit > 9 rejected")
    bad = list(rwords); bad[3] = 0x0187
    raises(lambda: decode_result(bad), "status high byte must be 0")
    bad = list(rwords); bad[4] = 0x01C8
    raises(lambda: decode_result(bad), "confidence high byte must be 0")

    # 9-11: EP6 IN byte-stream reassembly (synthetic captured byte stream)
    capture = mpayload + rpayload
    stream = PacketStream()
    pkts = stream.feed(capture)
    ok([p["type"] for p in pkts] == ["mirror", "result"]
       and pkts[0]["session"] == pkts[1]["session"] == session,
       "one-shot feed of mirror+result capture decodes both packets")
    for chunk in (1, 3, 7, 64):
        stream = PacketStream()
        got = []
        for i in range(0, len(capture), chunk):
            got += stream.feed(capture[i:i + chunk])
        ok([p["type"] for p in got] == ["mirror", "result"]
           and got[0]["pixels"] == pixels and got[1]["digit"] == 7,
           f"split feed (chunk={chunk} bytes) reassembles both packets")
    garbage = b"\x11\x22\x33\x44" + mpayload + b"\x55\x66" + rpayload
    pkts = PacketStream().feed(garbage)
    ok([p["type"] for p in pkts] == ["mirror", "result"],
       "garbage bytes around packets are skipped")
    corrupt = pack_words([0x5AA6] + mwords[1:]) + rpayload
    pkts = PacketStream().feed(corrupt)
    ok([p["type"] for p in pkts] == ["result"],
       "corrupted mirror marker is skipped, following result still decoded")

    # 12: session match check (SPEC section 7)
    tracker = SessionTracker()
    m7 = decode_packet(unpack_words(pack_words(build_mirror_words(7, pixels))))
    r7 = decode_packet(unpack_words(pack_words(build_result_words(7, True, 3, 180, 0x0100, 123456))))
    r8 = decode_packet(unpack_words(pack_words(build_result_words(8, True, 9, 10, 1, 2))))
    ok(tracker.observe(m7) == "mirror" and tracker.observe(r7) == "result"
       and tracker.observe(r8) == "rejected" and len(tracker.rejected) == 1,
       "result with matching mirror session accepted, mismatched session rejected")
    t2 = SessionTracker()
    r9 = decode_packet(unpack_words(pack_words(build_result_words(9, True, 1, 50, 5, 6))))
    m9 = decode_packet(unpack_words(pack_words(build_mirror_words(9, pixels))))
    ok(t2.observe(r9) == "pending" and t2.observe(m9) == "mirror"
       and t2.observe(r9) == "result" and not t2.pending,
       "result arriving before its mirror is validated when the mirror arrives")
    t3 = SessionTracker()
    r5 = decode_packet(unpack_words(pack_words(build_result_words(5, True, 2, 60, 7, 8))))
    m6 = decode_packet(unpack_words(pack_words(build_mirror_words(6, pixels))))
    t3.observe(r5)
    t3.observe(m6)
    ok(len(t3.rejected) == 1, "pending result with non-matching mirror session rejected")

    # 13: end-to-end synthetic capture through stream + session tracker
    cap = (pack_words(build_mirror_words(0x0021, pixels))
           + pack_words(build_result_words(0x0021, True, 3, 180, 0x0100, 123456))
           + pack_words(build_result_words(0x0022, True, 9, 10, 1, 2)))  # stale/mismatched
    stream, tracker = PacketStream(), SessionTracker()
    statuses = []
    for i in range(0, len(cap), 5):
        for pkt in stream.feed(cap[i:i + 5]):
            statuses.append(tracker.observe(pkt))
    ok(statuses == ["mirror", "result", "rejected"],
       "end-to-end capture: mirror ok, matching result ok, mismatched result rejected")

    print(f"PASS: fx2_pc_link selftest ({checks} checks, offline decode/validation)")
    return 0


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(
        description="PC-side host tool for the FPGA FX2 link (rtl/fx2_pc_link.sv)")
    ap.add_argument("--selftest", action="store_true",
                    help="offline: decode synthetic captured byte streams, verify, print PASS")
    ap.add_argument("--read", action="store_true",
                    help="live: open the FX2 and read/validate EP6 IN packets")
    ap.add_argument("--finish", action="store_true",
                    help="live: send the finish command (0x0001) on EP2 OUT")
    ap.add_argument("--clear", action="store_true",
                    help="live: send the clear command (0x0002) on EP2 OUT")
    ap.add_argument("--session", type=lambda s: int(s, 0), default=0,
                    help="session_lo for --finish/--clear (default 0)")
    ap.add_argument("--count", type=int, default=0,
                    help="with --read: stop after N packets (0 = until Ctrl+C)")
    ap.add_argument("--show-frame", action="store_true",
                    help="with --read: render each mirror as a 14x14 hex-nibble frame")
    args = ap.parse_args(argv)
    if args.selftest:
        return selftest()
    if args.read:
        try:
            return do_read(args)
        except KeyboardInterrupt:
            print("\ninterrupted")
            return 0
    if args.finish:
        return do_command(args, CMD_FINISH, "finish")
    if args.clear:
        return do_command(args, CMD_CLEAR, "clear")
    ap.print_help()
    return 0


if __name__ == "__main__":
    sys.exit(main())
