from std.collections import Dict

from .http import (
    HTTP_ACCEPTED,
    HTTP_OK,
    HTTP_UNAUTHORIZED,
    Http,
    HttpChunk,
    HttpIn,
    HttpInReq,
    HttpReader,
    HttpReq,
    NET_DENIED,
    NET_OK,
    NET_REFUSED,
    NET_TIMEOUT,
    valid_http_req,
)


def _check(cond: Bool, what: String) raises:
    if not cond:
        raise Error("http contract failure: " + what)


def _case(name: String):
    print("  ok  ", name)


def _read_stream(handle: Int, max_bytes: Int, timeout_ms: Int) raises -> HttpChunk:
    _ = max_bytes
    _ = timeout_ms
    if handle == 1:
        return HttpChunk(NET_OK, String("a"))
    if handle == 2:
        return HttpChunk(NET_OK, String("b"))
    if handle == 3:
        return HttpChunk(NET_OK, String())
    return HttpChunk(NET_DENIED, String())


def _close_stream(handle: Int) raises -> None:
    _ = handle


def _request(method: String, path: String) -> HttpReq:
    return HttpReq(method, path, Dict[String, String](), String())


def run_http_contract[H: Http](mut h: H) raises:
    var req = _request(String("POST"), String("/v1/actors/n1/messages"))
    var ok = h.send(String("ok"), req, 1000)
    _check(ok.kind == NET_OK, "ok transport kind")
    _check(ok.resp.status == HTTP_ACCEPTED, "ok status")
    _check(ok.resp.header(String("location")) == String("/v1/completions/c1"), "location")
    _check(not ok.retryable(), "accepted is terminal")
    _case("send response and headers")

    var timeout = h.send(String("timeout"), req, 1000)
    _check(timeout.kind == NET_TIMEOUT and timeout.retryable(), "timeout retryable")
    var refused = h.send(String("refused"), req, 1000)
    _check(refused.kind == NET_REFUSED and refused.retryable(), "refused retryable")
    var denied = h.send(String("denied"), req, 1000)
    _check(denied.kind == NET_DENIED and not denied.retryable(), "denied terminal")
    _case("transport outcomes")

    var bad = _request(String("POST"), String("https://evil.example/x"))
    _check(not valid_http_req(bad), "absolute url rejected")
    var bad_header = _request(String("GET"), String("/x"))
    bad_header.headers[String("Authorization")] = String("Bearer x")
    _check(not valid_http_req(bad_header), "trusted headers rejected")
    var good = _request(String("GET"), String("/x?a=1"))
    _check(valid_http_req(good), "relative path accepted")
    _case("request confinement")

    var stream = h.open_stream(String("stream"), req, 1000)
    _check(stream.ok(), "stream opened")
    var c1 = stream.read_chunk(16, 1000)
    _check(c1.kind == NET_OK and c1.data == String("a"), "stream chunk 1")
    stream.handle += 1
    var c2 = stream.read_chunk(16, 1000)
    _check(c2.kind == NET_OK and c2.data == String("b"), "stream chunk 2")
    stream.handle += 1
    var end = stream.read_chunk(16, 1000)
    _check(end.kind == NET_OK and end.data == String(), "stream end")
    stream.close()
    var closed = stream.read_chunk(16, 1000)
    _check(closed.kind == NET_DENIED, "closed stream rejects reads")
    _case("stream read and close")


def run_http_in_contract[I: HttpIn](i: I) raises:
    var ok = HttpInReq(
        String("POST"),
        String("/v1/actors/n1/messages"),
        Dict[String, String](),
        String("<message/>"),
        String("node-a"),
    )
    var accepted = i.serve(ok)
    _check(accepted.status == HTTP_ACCEPTED, "authenticated inbound accepted")

    var unauth = HttpInReq(
        String("POST"),
        String("/v1/actors/n1/messages"),
        Dict[String, String](),
        String("<message/>"),
        String(),
    )
    var rejected = i.serve(unauth)
    _check(rejected.status == HTTP_UNAUTHORIZED, "unauthenticated inbound rejected")
    _case("inbound authentication")
