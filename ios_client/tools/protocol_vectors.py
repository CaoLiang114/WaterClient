"""Generate/check XCTest fixtures using the supplied, unmodified Python reference."""
import argparse
import importlib.util
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("reference", ROOT / "analysis/protocol_reference.py")
reference = importlib.util.module_from_spec(spec)
spec.loader.exec_module(reference)
NOW = 1700000000000


def vectors():
    forms = []
    for fields, session in [
        ({"tel": "13800138000", "empty": ""}, None),
        ({"a b": "中 &+!*'()~", "Z": "2", "z": "1", "sign": "discard", "Sign": "kept"}, ("synthetic-token", "42")),
        ({"platform": "iOS", "nversion": "0", "dateTime": "0", "token": "old", "userId": "old", "linkOrder": "A801A9"}, ("synthetic-token", "42")),
    ]:
        signed = reference.signed_fields(fields, NOW, session)
        forms.append(dict(fields=list(map(list, fields.items())), now=NOW, token=session[0] if session else None,
                          userID=session[1] if session else None, sign=signed["sign"], body=reference.form_body(signed)))
    canonical = [{"strings": values, "hex": reference.canonical(*values).hex().upper()}
                 for values in [[], ["a", "水"], ["", "🙂", "A\x00B"], ["UE-REGISTER-1", "42", reference.sha256("token"), "key", "challenge", str(NOW), "nonce"]]]
    args = dict(token="synthetic-token", key_id="key-42", method="POST", path="/ue/app/device/endEquipment",
                raw_query="", body=forms[1]["body"].encode(), timestamp=str(NOW), nonce="N" * 32, request_id="R" * 32)
    request = dict(token=args["token"], keyID=args["key_id"], path=args["path"], body=args["body"].decode(),
                   timestamp=args["timestamp"], nonce=args["nonce"], requestID=args["request_id"],
                   hex=reference.request_message(**args).hex().upper())
    repairs = [{"input": s, "output": reference.recover_hnh_head(s)} for s in ["01A9", "01AA", "A801A9", "0100A9", "01A81", "01GG", "01", ""]]
    return dict(forms=forms, canonical=canonical, request=request, repairs=repairs)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    reference.self_check()
    path = ROOT / "ios_client/WaterClientTests/protocol_vectors.json"
    expected = vectors()
    if args.check:
        assert json.loads(path.read_text(encoding="utf-8")) == expected, "Swift fixture differs from Python reference"
        print("Committed XCTest vectors match protocol_reference.py")
    else:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(expected, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        print(path)
