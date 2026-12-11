from std.collections import Dict

from flare.http import (
    HttpClient,
    HeaderMap,
    RedirectPolicy,
    Request,
    Response,
)

from .http import (
    HTTP_OK,
    Http,
    HttpReader,
    HttpReq,
    HttpResp,
    HttpResult,
    NET_DENIED,
    NET_OK,
    NET_REFUSED,
    NET_TIMEOUT,
    valid_http_req,
)

from .node_table import NodeConfig, NodeTable


def _bytes_of(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    var p = s.unsafe_ptr()
    for i in range(s.byte_length()):
        out.append(p[unsafe_offset=i])
    return out^


def _headers_of(headers: HeaderMap) raises -> Dict[String, String]:
    var out = Dict[String, String]()
    for i in range(headers.len()):
        out[headers.name_at(i).lower()] = headers.value_at(i)
    return out^


def _error_kind(e: Error) -> Int:
    var msg = String(e).lower()
    if msg.find("timeout") >= 0:
        return NET_TIMEOUT
    return NET_REFUSED


struct FlareHttp(Http, Movable):
    var nodes: NodeTable

    def __init__(out self, var nodes: NodeTable):
        self.nodes = nodes^

    def _send_with_url(
        mut self, url: String, req: HttpReq, timeout_ms: Int, inject_auth: Bool, token: String
    ) raises -> HttpResult:
        var client = HttpClient(
            max_redirects=0,
            timeout_ms=timeout_ms,
        ).with_read_timeout(timeout_ms).with_redirect_policy(RedirectPolicy.deny())
        var flare_req = Request(method=req.method, url=url)
        for e in req.headers.items():
            flare_req.headers.set(e.key, e.value)
        if inject_auth:
            flare_req.headers.set(String("authorization"), String("Bearer ") + token)
        flare_req.body = _bytes_of(req.body)
        try:
            var resp = client.send(flare_req)
            return HttpResult(NET_OK, HttpResp(resp.status, _headers_of(resp.headers), resp.text()))
        except e:
            return HttpResult(_error_kind(e), HttpResp())

    def send(mut self, node: String, req: HttpReq, timeout_ms: Int) raises -> HttpResult:
        if not valid_http_req(req):
            return HttpResult(NET_DENIED, HttpResp())
        if node not in self.nodes.by_name:
            return HttpResult(NET_DENIED, HttpResp())
        var cfg = self.nodes.by_name[node].copy()
        var url = cfg.base_url + req.path
        return self._send_with_url(url.copy(), req.copy(), timeout_ms, True, cfg.token.copy())

    def send_url(
        mut self, url: String, req: HttpReq, timeout_ms: Int
    ) raises -> HttpResult:
        # Generic-URL send: the caller owns auth headers, so the node
        # transport's header ban does not apply here.
        if req.method.byte_length() == 0 or url.byte_length() == 0:
            return HttpResult(NET_DENIED, HttpResp())
        return self._send_with_url(url.copy(), req.copy(), timeout_ms, False, String())

    def open_stream(
        mut self, node: String, req: HttpReq, timeout_ms: Int
    ) raises -> HttpReader:
        _ = node
        _ = req
        _ = timeout_ms
        return HttpReader()
