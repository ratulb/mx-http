from std.collections import Dict
from std.testing import assert_true

from mojobox.http import HttpReq, HttpResp

from mx_http.same_host import (
    decode_request,
    decode_response,
    encode_request,
    encode_response,
)


def next_random(mut state: UInt64) raises -> UInt64:
    state = state * UInt64(6364136223846793005) + UInt64(1442695040888963407)
    return state


def random_text(mut state: UInt64, size: Int) raises -> String:
    var out = String()
    for _ in range(size):
        var value = Int(next_random(state) % UInt64(95)) + 32
        out += chr(value)
    return out^


def main() raises:
    var state = UInt64(0x4d5848545450)
    for i in range(500):
        var text = random_text(state, (i % 128) + 1)
        try:
            _ = decode_request(text)
        except:
            pass
        try:
            _ = decode_response(text.copy())
        except:
            pass
    for i in range(200):
        var payload = random_text(state, (i % 64) + 1)
        var headers = Dict[String, String]()
        headers[String("x-fuzz")] = payload.copy()
        var req = HttpReq(
            String("POST"),
            String("/fuzz"),
            headers^,
            payload.copy(),
        )
        var req_wire = encode_request(req)
        var req_back = decode_request(req_wire)
        assert_true(req_back.path == String("/fuzz"))
        assert_true(req_back.body == payload)
        var resp = HttpResp(200, Dict[String, String](), payload.copy())
        var resp_wire = encode_response(resp)
        var resp_back = decode_response(resp_wire)
        assert_true(resp_back.status == 200)
        assert_true(resp_back.body == payload)
    print("fuzz uds http: 1400 cases passed")
