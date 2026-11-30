from std.collections import Dict

from flare.http import Handler, Request, Response

from mojobox.http import HttpIn, HttpInReq

from .node_table import NodeTable


def _bytes_of(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    var p = s.unsafe_ptr()
    for i in range(s.byte_length()):
        out.append(p[unsafe_offset=i])
    return out^


def _headers_of(headers: Dict[String, String]) -> Dict[String, String]:
    var out = Dict[String, String]()
    for e in headers.items():
        out[e.key.lower()] = e.value
    return out^


struct BridgeHandler[T: HttpIn & Movable & Deinitable](Handler, Movable):
    var inner: Self.T
    var nodes: NodeTable

    def __init__(out self, var inner: Self.T, var nodes: NodeTable):
        self.inner = inner^
        self.nodes = nodes^

    def serve(self, req: Request) raises -> Response:
        var headers = Dict[String, String]()
        for i in range(req.headers.len()):
            headers[req.headers.name_at(i).lower()] = req.headers.value_at(i)
        var peer_node = String()
        var auth = req.headers.get(String("authorization"))
        if auth.startswith(String("Bearer ")):
            peer_node = self.nodes.node_for_token(String(auth[byte=7:]))
        var inbound = HttpInReq(
            req.method,
            req.url,
            headers^,
            String(unsafe_from_utf8=req.body),
            peer_node,
        )
        var resp = self.inner.serve(inbound)
        var out = Response(resp.status, String(), _bytes_of(resp.body))
        for e in resp.headers.items():
            out.headers.set(e.key, e.value)
        return out^
