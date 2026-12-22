from std.atomic import Atomic, Ordering
from std.collections import Dict, Optional
from std.memory import Layout, Pointer, alloc
from std.time import perf_counter_ns

from flare.runtime import libc_usleep
from flare.runtime._thread import ThreadHandle, _OpaquePtr, _null_ptr
from flare.uds import UnixListener, UnixStream

from mxtree import XMLform, data_limits
from .http import (
    HTTP_BAD_REQUEST,
    HTTP_INTERNAL_SERVER_ERROR,
    HTTP_UNAUTHORIZED,
    Http,
    HttpIn,
    HttpInReq,
    HttpReader,
    HttpReq,
    HttpResp,
    HttpResult,
    NET_DENIED,
    NET_OK,
    NET_REFUSED,
    valid_http_req,
)

from .node_table import NodeTable

comptime UDS_HEADER_BYTES = 10
comptime UDS_MAX_FRAME = 8 * 1024 * 1024


def _frame_header(n: Int) raises -> String:
    if n < 0 or n > UDS_MAX_FRAME:
        raise Error("uds: frame too large")
    var text = String(n)
    while text.byte_length() < UDS_HEADER_BYTES:
        var prev = text
        text = String("0") + prev
    return text^


def _read_exact(mut stream: UnixStream, n: Int) raises -> String:
    var out = String(capacity_bytes=n)
    var chunk = List[UInt8](capacity=8192)
    chunk.resize(8192, 0)
    var remaining = n
    while remaining > 0:
        var want = 8192 if remaining > 8192 else remaining
        var got = stream.read(chunk.unsafe_ptr(), want)
        if got <= 0:
            raise Error("uds: eof")
        for i in range(got):
            out += chr(Int(chunk[i]))
        remaining -= got
    return out^


def _read_frame(mut stream: UnixStream) raises -> String:
    var header = _read_exact(stream, UDS_HEADER_BYTES)
    var size = Int(header)
    if size <= 0 or size > UDS_MAX_FRAME:
        raise Error("uds: bad frame size")
    return _read_exact(stream, size)


def _write_frame(mut stream: UnixStream, text: String) raises:
    if text.byte_length() > UDS_MAX_FRAME:
        raise Error("uds: frame too large")
    var payload = _frame_header(text.byte_length()) + text
    stream.write_all(payload.as_bytes())


def read_frame(mut stream: UnixStream) raises -> String:
    return _read_frame(stream)


def write_frame(mut stream: UnixStream, text: String) raises:
    _write_frame(stream, text)


def _tag(node: XMLform) raises -> String:
    return String(node.tag())


def _attr(node: XMLform, name: String, default: String) raises -> String:
    return node.getAttribute(name, default)


def _add_headers(node: XMLform, headers: Dict[String, String]) raises:
    var holder = node.addElement(String("headers"))
    for e in headers.items():
        var item = holder.addElement(String("header"))
        _ = item.setAttribute(String("name"), e.key)
        _ = item.setAttribute(String("value"), e.value)


def _read_headers(node: XMLform) raises -> Dict[String, String]:
    var out = Dict[String, String]()
    var kids = node.children()
    for child in kids:
        if _tag(child) != String("header"):
            continue
        out[_attr(child, String("name"), String())] = _attr(
            child, String("value"), String()
        )
    return out^


def encode_request(req: HttpReq) raises -> String:
    var root = XMLform(String("mx_request"))
    _ = root.setAttribute(String("method"), req.method)
    _ = root.setAttribute(String("path"), req.path)
    _add_headers(root, req.headers)
    var body = root.addElement(String("body"))
    _ = body.setText(req.body)
    return root.toString()


def decode_request(text: String) raises -> HttpReq:
    var root = XMLform.parse(text, data_limits())
    if _tag(root) != String("mx_request"):
        raise Error("uds: bad request root")
    var method = _attr(root, String("method"), String())
    var path = _attr(root, String("path"), String())
    if method.byte_length() == 0 or not path.startswith(String("/")):
        raise Error("uds: bad request envelope")
    var headers = Dict[String, String]()
    var body = String()
    for child in root.children():
        var tag = _tag(child)
        if tag == String("headers"):
            headers = _read_headers(child)
        elif tag == String("body"):
            body = child.text()
    return HttpReq(method, path, headers^, body)


def encode_response(resp: HttpResp) raises -> String:
    var root = XMLform(String("mx_response"))
    _ = root.setAttribute(String("status"), String(resp.status))
    _add_headers(root, resp.headers)
    var body = root.addElement(String("body"))
    _ = body.setText(resp.body)
    return root.toString()


def decode_response(text: String) raises -> HttpResp:
    var root = XMLform.parse(text, data_limits())
    if _tag(root) != String("mx_response"):
        raise Error("uds: bad response root")
    var status = Int(_attr(root, String("status"), String("0")))
    if status < 100 or status >= 600:
        raise Error("uds: bad response status")
    var headers = Dict[String, String]()
    var body = String()
    for child in root.children():
        var tag = _tag(child)
        if tag == String("headers"):
            headers = _read_headers(child)
        elif tag == String("body"):
            body = child.text()
    return HttpResp(status, headers^, body)


def uds_path(base_url: String) raises -> String:
    if not base_url.startswith(String("unix:")):
        return String()
    var path = String(base_url[byte=5:])
    if path.startswith(String("//")):
        var stripped = String(path[byte=2:])
        path = stripped^
    if path.byte_length() == 0:
        raise Error("uds: empty path")
    return path^


def _safe_request(req: HttpReq) raises -> Bool:
    var headers = Dict[String, String]()
    for e in req.headers.items():
        if e.key.lower() == String("authorization"):
            continue
        headers[e.key] = e.value
    return valid_http_req(
        HttpReq(req.method.copy(), req.path.copy(), headers^, req.body.copy())
    )


def error_response(status: Int, detail: String) raises -> HttpResp:
    return HttpResp(status, Dict[String, String](), detail)


struct SameHostHttp(Http, Movable):
    var nodes: NodeTable

    def __init__(out self, var nodes: NodeTable):
        self.nodes = nodes^

    def send(mut self, node: String, req: HttpReq, timeout_ms: Int) raises -> HttpResult:
        _ = timeout_ms
        if not valid_http_req(req):
            return HttpResult(NET_DENIED, HttpResp())
        var found = self.nodes.get(node)
        if not found:
            return HttpResult(NET_DENIED, HttpResp())
        var cfg = found.take()
        var path = uds_path(cfg.base_url.copy())
        if path.byte_length() == 0:
            return HttpResult(NET_DENIED, HttpResp())
        try:
            var stream = UnixStream.connect(path)
            var wire = req.copy()
            wire.headers[String("authorization")] = String("Bearer ") + cfg.token
            _write_frame(stream, encode_request(wire))
            var resp = decode_response(_read_frame(stream))
            return HttpResult(NET_OK, resp^)
        except:
            return HttpResult(NET_REFUSED, HttpResp())

    def open_stream(
        mut self, node: String, req: HttpReq, timeout_ms: Int
    ) raises -> HttpReader:
        _ = node
        _ = req
        _ = timeout_ms
        return HttpReader()


def _bearer_token(req: HttpReq) raises -> String:
    for e in req.headers.items():
        if e.key.lower() != String("authorization"):
            continue
        var auth = e.value.copy()
        if auth.startswith(String("Bearer ")):
            return String(auth[byte=7:])
    return String()


def _peer_of(
    req: HttpReq, nodes: Pointer[NodeTable, MutUntrackedOrigin]
) raises -> String:
    return nodes[].node_for_token(_bearer_token(req))


@fieldwise_init
struct UdsAuth(Copyable, Movable):
    var token: String
    var node: String


def _peer_of_auth(req: HttpReq, auth: UdsAuth) raises -> String:
    var token = _bearer_token(req)
    if token.byte_length() == 0 or auth.token.byte_length() == 0:
        return String()
    if token == auth.token:
        return auth.node.copy()
    return String()


def _serve_stream[T: HttpIn & Movable & Deinitable](
    mut stream: UnixStream,
    handler: Pointer[T, MutUntrackedOrigin],
    nodes: Pointer[NodeTable, MutUntrackedOrigin],
) raises:
    var resp: HttpResp
    try:
        var req = decode_request(_read_frame(stream))
        if not _safe_request(req):
            resp = error_response(HTTP_BAD_REQUEST, String("bad request"))
        else:
            var peer = _peer_of(req, nodes)
            var inbound = HttpInReq(
                req.method.copy(),
                req.path.copy(),
                req.headers.copy(),
                req.body.copy(),
                peer,
            )
            resp = handler[].serve(inbound)
    except:
        resp = error_response(HTTP_INTERNAL_SERVER_ERROR, String("handler failed"))
    try:
        _write_frame(stream, encode_response(resp))
    except:
        pass


def serve_uds_once[T: HttpIn & Movable & Deinitable](
    path: String, var handler: T, var nodes: NodeTable
) raises:
    var handler_ptr = Pointer[T, MutUntrackedOrigin](
        unsafe_from_address=Int(Pointer(to=handler))
    )
    var nodes_ptr = Pointer[NodeTable, MutUntrackedOrigin](
        unsafe_from_address=Int(Pointer(to=nodes))
    )
    var listener = UnixListener.bind_with_options(path)
    var stream = listener.accept()
    _serve_stream(stream, handler_ptr, nodes_ptr)


def serve_uds[T: HttpIn & Movable & Deinitable](
    path: String, var handler: T, var nodes: NodeTable
) raises:
    var handler_ptr = Pointer[T, MutUntrackedOrigin](
        unsafe_from_address=Int(Pointer(to=handler))
    )
    var nodes_ptr = Pointer[NodeTable, MutUntrackedOrigin](
        unsafe_from_address=Int(Pointer(to=nodes))
    )
    var listener = UnixListener.bind_with_options(path)
    while True:
        var stream = listener.accept()
        try:
            _serve_stream(stream, handler_ptr, nodes_ptr)
        except:
            pass


def _serve_stream_auth[T: HttpIn & Movable & Deinitable](
    mut stream: UnixStream,
    handler: Pointer[T, MutUntrackedOrigin],
    auth: UdsAuth,
) raises:
    var resp: HttpResp
    try:
        var req = decode_request(_read_frame(stream))
        if not _safe_request(req):
            resp = error_response(HTTP_BAD_REQUEST, String("bad request"))
        else:
            var peer = _peer_of_auth(req, auth)
            if peer.byte_length() == 0:
                resp = error_response(HTTP_UNAUTHORIZED, String("unauthorized"))
            else:
                var inbound = HttpInReq(
                    req.method.copy(),
                    req.path.copy(),
                    req.headers.copy(),
                    req.body.copy(),
                    peer,
                )
                resp = handler[].serve(inbound)
    except:
        resp = error_response(HTTP_INTERNAL_SERVER_ERROR, String("handler failed"))
    try:
        _write_frame(stream, encode_response(resp))
    except:
        pass


@fieldwise_init
struct UdsOnceContext[I: HttpIn & Movable & Deinitable]:
    var path: String
    var handler: Pointer[Self.I, MutUntrackedOrigin]
    var auth: UdsAuth
    var ready: Int64


def _uds_once_loop[I: HttpIn & Movable & Deinitable](arg: _OpaquePtr) -> _OpaquePtr:
    var ctx = Pointer[UdsOnceContext[I], MutUntrackedOrigin](
        unsafe_from_address=Int(arg)
    )
    var ready = Pointer(to=ctx[].ready).unsafe_bitcast[Scalar[DType.int64]]()
    try:
        var listener = UnixListener.bind_with_options(ctx[].path)
        Atomic[Int64].store[ordering=Ordering.release](ready, Int64(1))
        var stream = listener.accept()
        _serve_stream_auth(stream, ctx[].handler, ctx[].auth)
        Atomic[Int64].store[ordering=Ordering.release](ready, Int64(2))
    except:
        Atomic[Int64].store[ordering=Ordering.release](ready, Int64(-1))
    return _null_ptr()


struct UdsServerThread[I: HttpIn & Movable & Deinitable](Movable):
    var handle: Optional[ThreadHandle]
    var context: Pointer[UdsOnceContext[Self.I], MutUntrackedOrigin]

    def __init__(
        out self,
        var handle: ThreadHandle,
        context: Pointer[UdsOnceContext[Self.I], MutUntrackedOrigin],
    ):
        self.handle = Optional[ThreadHandle](handle^)
        self.context = context

    def wait_ready(mut self, timeout_ms: Int) raises:
        var ready = Pointer(to=self.context[].ready).unsafe_bitcast[
            Scalar[DType.int64]
        ]()
        var deadline = perf_counter_ns() + timeout_ms * 1_000_000
        while True:
            var state = Atomic[Int64].load[ordering=Ordering.acquire](ready)
            if state == 1 or state == 2:
                return
            if state < 0:
                raise Error("uds server failed to bind")
            if perf_counter_ns() >= deadline:
                raise Error("uds server not ready")
            _ = libc_usleep(1000)

    def join(mut self) raises:
        if self.handle:
            var handle = self.handle.take()
            handle.join()
        self.context.unsafe_free()


def spawn_uds_once[I: HttpIn & Movable & Deinitable](
    path: String,
    handler: Pointer[I, MutUntrackedOrigin],
    var auth: UdsAuth,
) raises -> UdsServerThread[I]:
    var context = alloc(Layout[UdsOnceContext[I]](length=1)).unsafe_leak()
    context.unsafe_write(UdsOnceContext[I](path, handler, auth^, Int64(0)))
    var handle = ThreadHandle.spawn_os[_uds_once_loop[I]](
        _OpaquePtr(unsafe_from_address=Int(context))
    )
    return UdsServerThread[I](handle^, context)
