from std.collections import Dict

from mojobox.http import (
    HTTP_ACCEPTED,
    HTTP_OK,
    HTTP_UNAUTHORIZED,
    Http,
    HttpChunk,
    HttpIn,
    HttpInReq,
    HttpReader,
    HttpReq,
    HttpResp,
    HttpResult,
    NET_DENIED,
    NET_OK,
    NET_REFUSED,
    NET_TIMEOUT,
)


def _sim_read(handle: Int, max_bytes: Int, timeout_ms: Int) raises -> HttpChunk:
    _ = max_bytes
    _ = timeout_ms
    if handle == 1:
        return HttpChunk(NET_OK, String("a"))
    if handle == 2:
        return HttpChunk(NET_OK, String("b"))
    if handle == 3:
        return HttpChunk(NET_OK, String())
    return HttpChunk(NET_DENIED, String())


def _sim_close(handle: Int) raises -> None:
    _ = handle


struct SimNet(Http, Movable):
    def __init__(out self):
        pass

    def send(mut self, node: String, req: HttpReq, timeout_ms: Int) raises -> HttpResult:
        _ = req
        _ = timeout_ms
        if node == String("ok"):
            var headers = Dict[String, String]()
            headers[String("location")] = String("/v1/completions/c1")
            return HttpResult(NET_OK, HttpResp(HTTP_ACCEPTED, headers^, String()))
        if node == String("timeout"):
            return HttpResult(NET_TIMEOUT, HttpResp())
        if node == String("refused"):
            return HttpResult(NET_REFUSED, HttpResp())
        if node == String("denied"):
            return HttpResult(NET_DENIED, HttpResp())
        return HttpResult(NET_DENIED, HttpResp())

    def open_stream(
        mut self, node: String, req: HttpReq, timeout_ms: Int
    ) raises -> HttpReader:
        _ = req
        _ = timeout_ms
        if node == String("stream"):
            return HttpReader(
                NET_OK,
                HTTP_OK,
                Dict[String, String](),
                1,
                _sim_read,
                _sim_close,
            )
        return HttpReader()


struct SimInbound(HttpIn, Movable):
    def __init__(out self):
        pass

    def serve(self, req: HttpInReq) raises -> HttpResp:
        if req.peer_node.byte_length() == 0:
            return HttpResp(HTTP_UNAUTHORIZED, Dict[String, String](), String())
        return HttpResp(HTTP_ACCEPTED, Dict[String, String](), String())
