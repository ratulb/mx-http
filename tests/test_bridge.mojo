from flare.http import HeaderMap
from flare.testing import TestClient

from mx_http.inbound_flare import BridgeHandler
from mx_http.node_table import NodeTable
from mx_http.server import serve, serve_with_config
from mx_http.simnet import SimInbound


def _bytes_of(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    var p = s.unsafe_ptr()
    for i in range(s.byte_length()):
        out.append(p[unsafe_offset=i])
    return out^


def main() raises:
    var nodes = NodeTable()
    nodes.add(String("node-a"), String("http://127.0.0.1:1"), String("t-a"))
    var client = TestClient(BridgeHandler(SimInbound(), nodes^))

    var unauth = client.post(String("/v1/actors/n1/messages"), body=_bytes_of(String("<message/>")))
    if unauth.status != 401:
        raise Error("bridge: unauthenticated status")

    var headers = HeaderMap()
    headers.set(String("authorization"), String("Bearer t-a"))
    var auth = client.post(
        String("/v1/actors/n1/messages"),
        body=_bytes_of(String("<message/>")),
        headers=headers^,
    )
    if auth.status != 202:
        raise Error("bridge: authenticated status")
    print("BridgeHandler: inbound authentication passed")
