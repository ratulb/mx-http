comptime NET_OK: Int = 0
comptime NET_TIMEOUT: Int = 1
comptime NET_REFUSED: Int = 2
comptime NET_DENIED: Int = 3

comptime HTTP_OK: Int = 200
comptime HTTP_ACCEPTED: Int = 202
comptime HTTP_NO_CONTENT: Int = 204
comptime HTTP_BAD_REQUEST: Int = 400
comptime HTTP_UNAUTHORIZED: Int = 401
comptime HTTP_FORBIDDEN: Int = 403
comptime HTTP_NOT_FOUND: Int = 404
comptime HTTP_CONFLICT: Int = 409
comptime HTTP_PAYLOAD_TOO_LARGE: Int = 413
comptime HTTP_TOO_MANY_REQUESTS: Int = 429
comptime HTTP_INTERNAL_SERVER_ERROR: Int = 500
comptime HTTP_BAD_GATEWAY: Int = 502
comptime HTTP_SERVICE_UNAVAILABLE: Int = 503
comptime HTTP_GATEWAY_TIMEOUT: Int = 504


@fieldwise_init
struct HttpReq(Copyable, Movable):
    var method: String
    var path: String
    var headers: Dict[String, String]
    var body: String


@fieldwise_init
struct HttpInReq(Copyable, Movable):
    var method: String
    var path: String
    var headers: Dict[String, String]
    var body: String
    var peer_node: String


struct HttpResp(Copyable, Movable):
    var status: Int
    var headers: Dict[String, String]
    var body: String

    def __init__(out self):
        self.status = HTTP_OK
        self.headers = Dict[String, String]()
        self.body = String()

    def __init__(out self, status: Int, var headers: Dict[String, String], body: String):
        self.status = status
        self.headers = headers^
        self.body = body

    def header(self, name: String) -> String:
        for e in self.headers.items():
            if e.key.lower() == name.lower():
                return e.value
        return String()

    def responded(self) -> Bool:
        return self.status >= 100 and self.status < 600

    def retryable(self) -> Bool:
        return (
            self.status == HTTP_TOO_MANY_REQUESTS
            or self.status == HTTP_INTERNAL_SERVER_ERROR
            or self.status == HTTP_BAD_GATEWAY
            or self.status == HTTP_SERVICE_UNAVAILABLE
            or self.status == HTTP_GATEWAY_TIMEOUT
        )


struct HttpResult(Copyable, Movable):
    var kind: Int
    var resp: HttpResp

    def __init__(out self):
        self.kind = NET_OK
        self.resp = HttpResp()

    def __init__(out self, kind: Int, var resp: HttpResp):
        self.kind = kind
        self.resp = resp^

    def responded(self) -> Bool:
        return self.kind == NET_OK and self.resp.responded()

    def retryable(self) -> Bool:
        if self.kind == NET_TIMEOUT or self.kind == NET_REFUSED:
            return True
        if self.kind != NET_OK:
            return False
        return self.resp.retryable()


@fieldwise_init
struct HttpChunk(Copyable, Movable):
    var kind: Int
    var data: String


comptime HttpReadFn = def(Int, Int, Int) raises thin -> HttpChunk
comptime HttpCloseFn = def(Int) raises thin -> None


def _http_read_closed(handle: Int, max_bytes: Int, timeout_ms: Int) raises -> HttpChunk:
    _ = handle
    _ = max_bytes
    _ = timeout_ms
    return HttpChunk(NET_DENIED, String())


def _http_close_none(handle: Int) raises -> None:
    _ = handle


struct HttpReader(Movable):
    var kind: Int
    var status: Int
    var headers: Dict[String, String]
    var handle: Int
    var read_fn: HttpReadFn
    var close_fn: HttpCloseFn

    def __init__(out self):
        self.kind = NET_DENIED
        self.status = 0
        self.headers = Dict[String, String]()
        self.handle = 0
        self.read_fn = _http_read_closed
        self.close_fn = _http_close_none

    def __init__(
        out self,
        kind: Int,
        status: Int,
        var headers: Dict[String, String],
        handle: Int,
        read_fn: HttpReadFn,
        close_fn: HttpCloseFn,
    ):
        self.kind = kind
        self.status = status
        self.headers = headers^
        self.handle = handle
        self.read_fn = read_fn
        self.close_fn = close_fn

    def ok(self) -> Bool:
        return self.kind == NET_OK and self.handle != 0

    def header(self, name: String) -> String:
        for e in self.headers.items():
            if e.key.lower() == name.lower():
                return e.value
        return String()

    def read_chunk(mut self, max_bytes: Int, timeout_ms: Int) raises -> HttpChunk:
        if self.handle == 0 or max_bytes <= 0:
            return HttpChunk(NET_DENIED, String())
        return self.read_fn(self.handle, max_bytes, timeout_ms)

    def close(mut self) raises:
        if self.handle == 0:
            return
        self.close_fn(self.handle)
        self.handle = 0


def valid_http_req(req: HttpReq) -> Bool:
    if not req.path.startswith("/"):
        return False
    if req.path.find("//") >= 0:
        return False
    for c in req.path.as_bytes():
        if c == 13 or c == 10 or c == 92:
            return False
    for e in req.headers.items():
        var name = e.key.lower()
        if (
            name == "host"
            or name == "authorization"
            or name == "cookie"
            or name == "x-forwarded-for"
            or name == "x-forwarded-proto"
            or name == "x-forwarded-host"
        ):
            return False
    return True


trait Http:
    def send(
        mut self, node: String, req: HttpReq, timeout_ms: Int
    ) raises -> HttpResult:
        ...

    def send_url(
        mut self, url: String, req: HttpReq, timeout_ms: Int
    ) raises -> HttpResult:
        # Default: transports without a generic-URL client refuse.
        _ = url
        _ = req
        _ = timeout_ms
        return HttpResult(NET_DENIED, HttpResp())

    def open_stream(
        mut self, node: String, req: HttpReq, timeout_ms: Int
    ) raises -> HttpReader:
        ...


trait HttpIn:
    def serve(self, req: HttpInReq) raises -> HttpResp:
        ...
