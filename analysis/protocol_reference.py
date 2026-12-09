"""Offline codecs recovered from uy.apk. No network or BLE side effects."""
import hashlib
import re
import struct
from functools import reduce
from operator import xor
from urllib.parse import quote

SALT = "&df4b6acc-3950-4e5a-95db-b0b5b86db60c&"
VERSION = "3.2.0"


def sha256(value):
    if isinstance(value, str):
        value = value.encode("utf-8")
    return hashlib.sha256(value).hexdigest()


def signed_fields(fields, now_ms, session=None):
    """session is (token, userId); preserve insertion order for wire encoding."""
    if any(not isinstance(k, str) or not isinstance(v, str) for k, v in fields.items()):
        raise TypeError("All form keys and values must be strings")
    result = dict(fields)
    result.update(dateTime=str(now_ms), platform="Android", nversion=VERSION)
    suffix = str(now_ms)
    if session is not None:
        token, user_id = session
        if not token or not user_id:
            raise ValueError("Session needs token and userId")
        result.update(token=token, userId=user_id)
        suffix = token
    selected = [(k, v) for k, v in result.items() if k != "sign" and v != ""]
    selected.sort(key=lambda item: item[0].lower())
    canonical = "".join(f"{k}={v}&" for k, v in selected)
    result["sign"] = sha256(canonical + suffix + SALT + VERSION.replace(".", ""))
    return result


def form_body(fields):
    def component(value):
        return quote(value, safe="-_.!~*'()", encoding="utf-8")
    return "&".join(f"{component(k)}={component(v)}" for k, v in fields.items())


def canonical(*strings):
    parts = [s.encode("utf-8") for s in strings]
    return b"".join(struct.pack(">I", len(p)) + p for p in parts)


def request_message(token, key_id, method, path, raw_query, body,
                    timestamp, nonce, request_id):
    if not path.startswith("/ue/app/") or any(c in path for c in ("%", ";", "//")):
        raise ValueError("Unsupported API path")
    if any(part in (".", "..") for part in path.split("/")):
        raise ValueError("Path must already be normalized")
    return canonical("UE-REQUEST-1", sha256(token), key_id, method.upper(), path,
                     sha256(raw_query), "application/x-www-form-urlencoded",
                     timestamp, nonce, request_id, "", sha256(body))


def hex_bytes(value):
    cleaned = value.strip().replace(" ", "")
    if not cleaned or len(cleaned) % 2 or re.fullmatch(r"[0-9a-fA-F]+", cleaned) is None:
        raise ValueError("Expected a nonempty, even-length Hex frame")
    return bytes.fromhex(cleaned)


def recover_hnh_head(frame):
    # The app only applies this repair to a handshake missing its A8 byte.
    if len(frame) < 4 or not frame.startswith("01"):
        return frame
    try:
        parts = [int(frame[i:i + 2], 16) for i in range(0, len(frame), 2)]
    except ValueError:
        return frame
    return "A8" + frame if reduce(xor, parts, 0) == 0xA8 else frame


def accepts_settlement(frame, xinna=False):
    if xinna:
        return frame[:6] in {"100A04", "100A06", "100A41", "100A42"}
    return frame.startswith("A80410")


def self_check():
    assert sha256("") == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
    assert canonical("a", "水").hex() == "000000016100000003e6b0b4"
    assert form_body({"a b": "中 &+!*'()~"}) == "a%20b=%E4%B8%AD%20%26%2B!*'()~"
    fields = signed_fields({"tel": "13800138000", "empty": ""}, 1700000000000)
    plain = "dateTime=1700000000000&nversion=3.2.0&platform=Android&tel=13800138000&"
    assert fields["sign"] == sha256(plain + "1700000000000" + SALT + "320")
    assert fields["sign"] == "13694e4b28e82c213b9bf83b055b50eac8899881133f50255e240c2889e56589"
    assert "empty=" in form_body(fields)
    assert signed_fields({"tel": "13800138000"}, 1700000000000)["sign"] == fields["sign"]
    assert hex_bytes(" A8 01 A9 ") == b"\xa8\x01\xa9"
    for invalid in ("", "A", "GG", "A8\n01"):
        try:
            hex_bytes(invalid)
        except ValueError:
            pass
        else:
            raise AssertionError(invalid)
    assert recover_hnh_head("01A9") == "A801A9"
    assert recover_hnh_head("01AA") == "01AA"
    assert accepts_settlement("A8041000")
    assert not accepts_settlement("A8080800")
    assert accepts_settlement("100A4200", xinna=True)
    assert not accepts_settlement("100A4300", xinna=True)
    print("Offline protocol self-check passed")
    print("Synthetic login sign:", fields["sign"])


if __name__ == "__main__":
    self_check()
