from .http import Http, HttpReader, HttpReq, HttpResp, HttpResult, NET_DENIED

from .http_flare import FlareHttp
from .node_table import NodeTable
from .same_host import SameHostHttp


struct CompositeHttp(Http, Movable):
    var http: FlareHttp
    var uds: SameHostHttp

    def __init__(out self, var nodes: NodeTable) raises:
        self.http = FlareHttp(nodes.copy())
        self.uds = SameHostHttp(nodes^)

    def send(mut self, node: String, req: HttpReq, timeout_ms: Int) raises -> HttpResult:
        var cfg = self.http.nodes.get(node)
        if not cfg:
            return HttpResult(NET_DENIED, HttpResp())
        var base_url = cfg.value().base_url.copy()
        if base_url.startswith(String("unix:")):
            return self.uds.send(node, req, timeout_ms)
        return self.http.send(node, req, timeout_ms)

    def send_url(
        mut self, url: String, req: HttpReq, timeout_ms: Int
    ) raises -> HttpResult:
        return self.http.send_url(url.copy(), req.copy(), timeout_ms)

    def open_stream(
        mut self, node: String, req: HttpReq, timeout_ms: Int
    ) raises -> HttpReader:
        _ = node
        _ = req
        _ = timeout_ms
        return HttpReader()
