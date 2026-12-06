from std.collections import Dict

from flare.prelude import HttpServer, SocketAddr
from flare.testing import fork_server, kill_forked_server

from mx_http.http import HttpReq, NET_OK

from mx_http.http_flare import FlareHttp
from mx_http.inbound_flare import BridgeHandler
from mx_http.node_table import NodeTable
from mx_http.simnet import SimInbound


def main() raises:
    var srv_nodes = NodeTable()
    srv_nodes.add(String("node-a"), String("http://127.0.0.1:1"), String("t-a"))
    var server = HttpServer.bind(SocketAddr.localhost(0))
    var port = server.local_addr().port
    var pid = fork_server(server^, BridgeHandler(SimInbound(), srv_nodes^))

    try:
        var client_nodes = NodeTable()
        client_nodes.add(
            String("node-a"),
            String("http://127.0.0.1:") + String(port),
            String("t-a"),
        )
        var client = FlareHttp(client_nodes^)
        var req = HttpReq(
            String("POST"),
            String("/v1/actors/n1/messages"),
            Dict[String, String](),
            String("<message/>"),
        )
        var result = client.send(String("node-a"), req, 5000)
        if result.kind != NET_OK:
            raise Error("FlareHttp: transport kind")
        if result.resp.status != 202:
            raise Error("FlareHttp: status")
        kill_forked_server(pid)
        print("FlareHttp: loopback send passed")
    except e:
        kill_forked_server(pid)
        raise e
