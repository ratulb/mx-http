from std.collections import Dict
from std.memory import Pointer
from std.os import getenv
from std.os.path import join
from std.testing import assert_equal, assert_true

from flare.uds import UnixStream
from flare.utils import SIGKILL, exit, fork, kill, usleep, waitpid

from mx_http.http import (
    HTTP_OK,
    HTTP_UNAUTHORIZED,
    HttpIn,
    HttpInReq,
    HttpReq,
    HttpResp,
    NET_DENIED,
    NET_OK,
)

from mx_http.composite_http import CompositeHttp
from mx_http.node_table import NodeTable
from mx_http.same_host import (
    SameHostHttp,
    UdsAuth,
    decode_request,
    decode_response,
    encode_request,
    encode_response,
    read_frame,
    spawn_uds_once,
    uds_path,
    serve_uds_once,
    write_frame,
)


def socket_path() raises -> String:
    return join(getenv("TMPDIR", "/tmp"), String("mx_http_same_host_test.sock"))


def composite_socket_path() raises -> String:
    return join(
        getenv("TMPDIR", "/tmp"), String("mx_http_composite_test.sock")
    )


struct EchoInbound(HttpIn, Movable):
    def __init__(out self):
        pass

    def serve(self, req: HttpInReq) raises -> HttpResp:
        return HttpResp(HTTP_OK, Dict[String, String](), String("ok"))


struct PeerEchoInbound(HttpIn, Movable):
    def __init__(out self):
        pass

    def serve(self, req: HttpInReq) raises -> HttpResp:
        return HttpResp(
            HTTP_OK, Dict[String, String](), String("peer=") + req.peer_node
        )


def make_nodes(base_url: String) raises -> NodeTable:
    var nodes = NodeTable()
    nodes.add(String("local"), base_url, String("t-local"))
    return nodes^


def make_request() raises -> HttpReq:
    var headers = Dict[String, String]()
    headers[String("x-test")] = String("yes")
    return HttpReq(
        String("POST"),
        String("/v1/actors/local/messages"),
        headers^,
        String("<message id='1'/>"),
    )


def test_uds_round_trip() raises:
    var socket = socket_path()
    var pid = fork()
    if pid < 0:
        raise Error("fork failed")
    if pid == 0:
        var handler = EchoInbound()
        var nodes = NodeTable()
        try:
            serve_uds_once(socket, handler^, nodes^)
        except:
            pass
        exit()
    _ = usleep(200_000)
    var client = UnixStream.connect(socket)
    write_frame(client, encode_request(make_request()))
    var resp = decode_response(read_frame(client))
    _ = kill(pid, SIGKILL)
    _ = waitpid(pid)
    assert_equal(resp.status, HTTP_OK)
    assert_equal(resp.body, String("ok"))


def test_codec_round_trip() raises:
    var req_back = decode_request(encode_request(make_request()))
    assert_equal(req_back.path, String("/v1/actors/local/messages"))
    assert_equal(req_back.body, String("<message id='1'/>"))
    assert_equal(req_back.headers[String("x-test")], String("yes"))
    var resp = HttpResp(HTTP_OK, Dict[String, String](), String("done"))
    var resp_back = decode_response(encode_response(resp))
    assert_equal(resp_back.status, HTTP_OK)
    assert_equal(resp_back.body, String("done"))


def test_uds_path() raises:
    assert_equal(uds_path(String("unix:///tmp/mx.sock")), String("/tmp/mx.sock"))
    assert_equal(uds_path(String("http://127.0.0.1:8080")), String())


def test_node_table_token() raises:
    var nodes = make_nodes(String("unix:///tmp/mx.sock"))
    assert_equal(nodes.node_for_token(String("t-local")), String("local"))
    assert_equal(nodes.node_for_token(String("missing")), String())


def test_composite_uds_round_trip() raises:
    var socket = composite_socket_path()
    var url = String("unix:") + socket
    var handler = PeerEchoInbound()
    var handler_ptr = Pointer[PeerEchoInbound, MutUntrackedOrigin](
        unsafe_from_address=Int(Pointer(to=handler))
    )
    var server = spawn_uds_once(
        socket,
        handler_ptr,
        UdsAuth(String("t-local"), String("local")),
    )
    server.wait_ready(2000)
    var http = CompositeHttp(make_nodes(url.copy()))
    var result = http.send(String("local"), make_request(), 1000)
    server.join()
    assert_equal(result.kind, NET_OK)
    assert_equal(result.resp.status, HTTP_OK)
    assert_equal(result.resp.body, String("peer=local"))


def test_composite_uds_rejects_wrong_token() raises:
    var socket = join(
        getenv("TMPDIR", "/tmp"), String("mx_http_composite_auth_test.sock")
    )
    var url = String("unix:") + socket
    var handler = PeerEchoInbound()
    var handler_ptr = Pointer[PeerEchoInbound, MutUntrackedOrigin](
        unsafe_from_address=Int(Pointer(to=handler))
    )
    var server = spawn_uds_once(
        socket,
        handler_ptr,
        UdsAuth(String("t-local"), String("local")),
    )
    server.wait_ready(2000)
    var nodes = NodeTable()
    nodes.add(String("local"), url.copy(), String("wrong"))
    var http = CompositeHttp(nodes^)
    var result = http.send(String("local"), make_request(), 1000)
    server.join()
    assert_equal(result.kind, NET_OK)
    assert_equal(result.resp.status, HTTP_UNAUTHORIZED)


def test_composite_uds_rejects_empty_token() raises:
    var socket = join(
        getenv("TMPDIR", "/tmp"),
        String("mx_http_composite_empty_token_test.sock"),
    )
    var url = String("unix:") + socket
    var handler = PeerEchoInbound()
    var handler_ptr = Pointer[PeerEchoInbound, MutUntrackedOrigin](
        unsafe_from_address=Int(Pointer(to=handler))
    )
    var server = spawn_uds_once(
        socket,
        handler_ptr,
        UdsAuth(String(), String("local")),
    )
    server.wait_ready(2000)
    var nodes = NodeTable()
    nodes.add(String("local"), url.copy(), String())
    var http = CompositeHttp(nodes^)
    var result = http.send(String("local"), make_request(), 1000)
    server.join()
    assert_equal(result.kind, NET_OK)
    assert_equal(result.resp.status, HTTP_UNAUTHORIZED)
    assert_equal(result.resp.body, String("unauthorized"))


def test_same_host_denies_unknown_node() raises:
    var http = SameHostHttp(NodeTable())
    var result = http.send(String("missing"), make_request(), 1000)
    assert_equal(result.kind, NET_DENIED)


def test_same_host_denies_non_unix_node() raises:
    var http = SameHostHttp(make_nodes(String("http://127.0.0.1:1")))
    var result = http.send(String("local"), make_request(), 1000)
    assert_equal(result.kind, NET_DENIED)


def test_composite_unknown_node() raises:
    var http = CompositeHttp(NodeTable())
    var result = http.send(String("missing"), make_request(), 1000)
    assert_equal(result.kind, NET_DENIED)


def main() raises:
    test_uds_round_trip()
    print("  ok   uds frame round trip")
    test_codec_round_trip()
    print("  ok   codec round trip")
    test_uds_path()
    print("  ok   uds path parsing")
    test_node_table_token()
    print("  ok   node table token lookup")
    test_composite_uds_round_trip()
    print("  ok   composite uds round trip")
    test_composite_uds_rejects_wrong_token()
    print("  ok   composite uds rejects wrong token")
    test_composite_uds_rejects_empty_token()
    print("  ok   composite uds rejects empty token")
    test_same_host_denies_unknown_node()
    print("  ok   same host unknown node")
    test_same_host_denies_non_unix_node()
    print("  ok   same host non-unix node")
    test_composite_unknown_node()
    print("  ok   composite unknown node")
    print("same host: uds transport passed")
