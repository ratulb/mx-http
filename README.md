# mx-http

HTTP and Unix-domain-socket transport for the mx stack: transport contracts,
an HTTP client/server, same-host UDS transport, a composite router, a
cross-thread driver runtime, and deterministic simulations.

It is a private repository while it evolves, consumed as a pinned pixi
dependency. This repo must stay standalone, composable, performant, safe,
fault-tolerant and reproducible.

## Contents

- [Install](#install)
- [Quick start](#quick-start)
- [Core contracts](#core-contracts)
- [Transports](#transports)
- [Node table](#node-table)
- [Host runtime](#host-runtime)
- [Testing](#testing)
- [Layout](#layout)
- [Boundaries and conventions](#boundaries-and-conventions)
- [Limits](#limits)
- [Further reading](#further-reading)

## Install

Requires Mojo `1.3.0` and pixi:

```toml
[dependencies]
mojo = "==1.3.0"
mx-http = { git = "https://github.com/ratulb/mx-http", rev = "<pinned-rev>" }
```

`mxtree` arrives through the package's run dependencies. Most public types
are re-exported from the package root:

```mojo
from mx_http import CompositeHttp, HttpReq, NodeTable
```

## Quick start

Outbound - send an HTTP request to a node in the table:

```mojo
from std.collections import Dict

from mx_http import CompositeHttp, HttpReq, NET_OK, NodeTable


def main() raises:
    var nodes = NodeTable()
    nodes.add(
        String("node-a"), String("http://127.0.0.1:8080"), String("token-a")
    )
    var http = CompositeHttp(nodes^)
    var headers = Dict[String, String]()
    headers[String("content-type")] = String("application/xml")
    var result = http.send(
        String("node-a"),
        HttpReq(
            String("POST"),
            String("/v1/actors/a/messages"),
            headers^,
            String("<message/>"),
        ),
        5000,
    )
    if result.kind == NET_OK:
        print(result.resp.status)
        if result.retryable():
            print("retry later")
```

Inbound - implement `HttpIn` and serve it:

```mojo
from std.collections import Dict

from mx_http import (
    HTTP_ACCEPTED,
    HTTP_UNAUTHORIZED,
    HttpIn,
    HttpInReq,
    HttpResp,
    NodeTable,
    serve_port,
)


struct EchoInbound(HttpIn, Movable):
    def __init__(out self):
        pass

    def serve(self, req: HttpInReq) raises -> HttpResp:
        if req.peer_node.byte_length() == 0:
            return HttpResp(HTTP_UNAUTHORIZED, Dict[String, String](), String())
        return HttpResp(HTTP_ACCEPTED, Dict[String, String](), String())


def main() raises:
    var nodes = NodeTable()
    nodes.add(
        String("node-a"), String("http://127.0.0.1:8080"), String("token-a")
    )
    serve_port(8080, EchoInbound(), nodes^)   # blocks, serving HTTP
```

## Core contracts

Everything in the stack is written against two traits in
`mx_http/http.mojo`:

| Contract | Method | Meaning |
|---|---|---|
| `Http` | `send(node, HttpReq, timeout_ms) -> HttpResult` | outbound request to a named node |
| `Http` | `send_url(url, HttpReq, timeout_ms) -> HttpResult` | outbound request to a full URL (transports without a generic-URL client refuse with `NET_DENIED`) |
| `Http` | `open_stream(node, HttpReq, timeout_ms) -> HttpReader` | streaming request |
| `HttpIn` | `serve(HttpInReq) -> HttpResp` | inbound request handling |

The data types:

- `HttpReq{method, path, headers, body}` - what a caller asks for.
- `HttpInReq{method, path, headers, body, peer_node}` - what a handler
  receives; `peer_node` is the authenticated peer, never a caller header.
- `HttpResp{status, headers, body}` with `header(name)`, `responded()`
  (status 100..599) and `retryable()` (429/500/502/503/504).
- `HttpResult{kind, resp}` with `responded()` and `retryable()`; kinds are
  `NET_OK`, `NET_TIMEOUT`, `NET_REFUSED`, `NET_DENIED`. Timeouts and refusals
  are retryable, denials are terminal.
- `HttpReader` - an open response stream: `ok()`, `header(name)`,
  `read_chunk(max_bytes, timeout_ms) -> HttpChunk`, `close()`.
- `HttpChunk{kind, data}` - an empty `data` with `NET_OK` marks end of stream.

`valid_http_req` confines what a caller may send. A request is rejected when
its path does not start with `/` (a full URL such as `https://...`), or
contains `//`, CR, LF or a backslash, or when the caller tries to set a header
the transport owns: `Host`, `Authorization`, `Cookie`, `X-Forwarded-For`,
`X-Forwarded-Proto`, `X-Forwarded-Host`. The transport sets the bearer token
itself from the node table.

The same module also carries the HTTP status constants (`HTTP_OK`,
`HTTP_ACCEPTED`, `HTTP_UNAUTHORIZED`, `HTTP_CONFLICT`, `HTTP_TOO_MANY_REQUESTS`,
...).

## Transports

| Type | Direction | Use |
|---|---|---|
| `SimNet` / `SimInbound` | both | deterministic fakes for contract tests |
| `FlareHttp` | outbound | real HTTP with a node table |
| `SameHostHttp` | outbound | Unix-domain sockets (`unix:` base URLs) |
| `CompositeHttp` | outbound | routes each node to HTTP or UDS |
| `BridgeHandler[T]` + `serve*` | inbound | HTTP server bridged to `HttpIn` |
| `spawn_uds_once` + `UdsAuth` | inbound | one-shot UDS server for tests |

### HTTP client and server

`FlareHttp` (`mx_http/http_flare.mojo`) looks a node up in the `NodeTable`,
builds the URL from its `base_url` plus the request path, injects
`Authorization: Bearer <token>`, denies redirects, applies the timeout, and
maps transport errors to `NET_TIMEOUT`/`NET_REFUSED`.

`BridgeHandler` (`mx_http/inbound_flare.mojo`) adapts an `HttpIn` to the
server: it lowercases headers, resolves `peer_node` from the bearer token, and
converts the response back. `serve`, `serve_with_config` and `serve_port`
(`mx_http/server.mojo`) wire it to an HTTP listener.

### Same-host UDS

When two nodes share a machine they can skip the network stack. A UDS
connection carries length-prefixed frames: a 10-byte zero-padded decimal
header, then an XML envelope capped at 8 MiB:

```xml
<mx_request method="POST" path="/v1/actors/a/messages">
  <headers><header name="x-test" value="yes"/></headers>
  <body>&lt;message/&gt;</body>
</mx_request>
<mx_response status="202">
  <headers/>
  <body/>
</mx_response>
```

`SameHostHttp` (`mx_http/same_host.mojo`) parses `unix:` / `unix://` URLs
(`uds_path`), connects, injects the bearer token, and decodes the reply.
`CompositeHttp` chooses it whenever a node's `base_url` starts with `unix:`.
The codecs are public for reuse: `encode_request`, `decode_request`,
`encode_response`, `decode_response`, `read_frame`, `write_frame`.

Inbound UDS has two flavors:

- `serve_uds` / `serve_uds_once` resolve the peer from the `NodeTable` and
  leave authorization to the handler;
- `spawn_uds_once(path, handler_ptr, UdsAuth(token, node))` authenticates
  first and answers `401` when the token is missing or wrong.

The server rejects malformed or unsafe requests with `400` and handler
failures with `500`.

### Composite routing

`CompositeHttp(nodes)` keeps one HTTP transport and one UDS transport and
picks per node by base URL:

```mojo
var http = CompositeHttp(nodes^)          # unix: -> UDS, otherwise HTTP
var result = http.send(String("node-a"), req, 5000)
```

### Simulation

`SimNet` and `SimInbound` (`mx_http/simnet.mojo`) implement the contracts
deterministically, so code that depends on `Http`/`HttpIn` can be tested with
no sockets. The shared contract suites run against them:

```mojo
from mx_http.http_contract import run_http_contract, run_http_in_contract
from mx_http.simnet import SimInbound, SimNet

var net = SimNet()
run_http_contract(net)
var inbound = SimInbound()
run_http_in_contract(inbound)
```

## Node table

`NodeTable` (`mx_http/node_table.mojo`) is the directory every transport
uses:

```mojo
from mx_http import NodeTable

var nodes = NodeTable()
nodes.add(String("node-a"), String("http://127.0.0.1:8080"), String("token-a"))
var cfg = nodes.get(String("node-a"))          # Optional[NodeConfig]
var peer = nodes.node_for_token(String("token-a"))   # "node-a", or ""
```

`NodeConfig{base_url, token}`. A base URL starting with `unix:` selects the
UDS transport under `CompositeHttp`. The token -> node mapping is what turns
an inbound bearer token into `peer_node`.

## Host runtime

`mx_http/host_runtime.mojo` connects inbound handlers to one driver that owns
application state on its own thread. The pieces:

- `WorkQueue` / `ReplySink` / `IdSource` / `Driver` - the contracts
  (`mx_http/host_contract.mojo`), with `HostWork{req, corr}` as the unit.
- `SharedWorkQueue` - a spin-locked work list plus a correlation-keyed reply
  map.
- `QueueIds` - monotonic correlation ids.
- `spawn_driver(driver_ptr, queue_ptr) -> DriverThread` - starts the OS thread
  that dequeues work, calls `Driver.consume`, publishes the reply, and calls
  `drive_outbox`; `stop()` signals and joins.
- `QueueInbound` - an `HttpIn` that assigns a correlation id, enqueues the
  request, and waits for the reply (returning `503` "driver busy" on timeout).

In short: inbound request -> queue -> driver thread -> reply map -> inbound
response, with the driver struct never touched from the network thread
directly.

## Testing

```bash
pixi run test
```

| Task | Covers |
|---|---|
| `test-simnet` | `Http`/`HttpIn` contract suites against the simulations |
| `test-bridge` | inbound auth through the server bridge |
| `test-client` | `FlareHttp` against a forked loopback server |
| `test-host-runtime` | driver contract and the threaded queue inbound |
| `test-same-host` | UDS frames/codecs, composite routing, token rejection, unknown and non-UDS nodes |
| `fuzz-uds-http` | the UDS request/response codecs |

`pixi run fuzz-all` runs the fuzz harness.

## Layout

| Path | Contents |
|---|---|
| `mx_http/http.mojo` | transport contracts, request/response types, status and outcome constants |
| `mx_http/http_contract.mojo` | reusable `Http`/`HttpIn` conformance suites |
| `mx_http/host_contract.mojo` | driver/work-queue/reply contracts and suite |
| `mx_http/host_runtime.mojo` | shared queue, ids, driver thread, queue inbound |
| `mx_http/http_flare.mojo` | outbound HTTP client adapter |
| `mx_http/inbound_flare.mojo` | inbound HTTP server bridge |
| `mx_http/server.mojo` | `serve`, `serve_with_config`, `serve_port` |
| `mx_http/same_host.mojo` | UDS frames, XML envelopes, client and servers |
| `mx_http/composite_http.mojo` | per-node HTTP/UDS routing |
| `mx_http/node_table.mojo` | `NodeConfig`, `NodeTable` |
| `mx_http/simnet.mojo` | deterministic fake transports |
| `tests/` | contract, bridge, client, host-runtime and UDS tests |
| `fuzz/` | UDS HTTP codec fuzzing |

## Boundaries and conventions

- The transport owns identity and safety: it sets trusted headers and derives
  `peer_node` from the authenticated token. Handlers never trust caller
  headers.
- Requests are confined to relative paths; absolute URLs and caller-supplied
  trusted headers are rejected before any I/O.
- UDS frames are bounded (8 MiB) and parsed as XML with data limits, so a
  malformed or oversized frame fails closed.
- Network access is confined to the transport adapters and the driver
  runtime; contracts, codecs and simulations are testable without sockets.

## Limits

- Streaming (`open_stream`) is fully exercised only by `SimNet`. The real
  transports currently return a closed reader; streaming HTTP/UDS is not
  implemented yet.
- Each `send` opens its own HTTP client or UDS connection; this layer does not
  pool connections.
- The plain UDS server helpers authenticate by node table only; use the
  `UdsAuth` variants when the server itself must reject unknown tokens.

## Further reading

- `tests/test_same_host.mojo` - executable examples of UDS framing,
  composite routing, and authentication.
- `tests/test_host_runtime.mojo` - the driver thread and queue inbound.
