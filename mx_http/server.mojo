from flare.prelude import ServerConfig, SocketAddr, HttpServer

from mojobox.http import HttpIn

from .inbound_flare import BridgeHandler
from .node_table import NodeTable


def serve[T: HttpIn & Movable & Deinitable](
    addr: SocketAddr, var handler: T, var nodes: NodeTable
) raises:
    var bridge = BridgeHandler[T](handler^, nodes^)
    var srv = HttpServer.bind(addr)
    srv.serve(bridge^)


def serve_with_config[T: HttpIn & Movable & Deinitable](
    addr: SocketAddr,
    var handler: T,
    var nodes: NodeTable,
    var config: ServerConfig,
) raises:
    var bridge = BridgeHandler[T](handler^, nodes^)
    var srv = HttpServer.bind(addr, config^)
    srv.serve(bridge^)


def serve_port[T: HttpIn & Movable & Deinitable](
    port: Int, var handler: T, var nodes: NodeTable
) raises:
    serve(SocketAddr.localhost(UInt16(port)), handler^, nodes^)
