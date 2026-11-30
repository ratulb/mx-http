from std.collections import Dict
from std.memory import Layout, Pointer, alloc
from std.testing import assert_equal, assert_true

from mojobox.host_runtime import Driver, HostWork, IdSource
from mojobox.host_runtime_contract import run_driver_contract
from mojobox.http import HTTP_ACCEPTED, HttpInReq, HttpResp

from mx_http.host_runtime import QueueInbound, SharedWorkQueue, spawn_driver


struct FakeDriver(Driver, Movable):
    var consumed: Int
    var drives: Int
    var stopped: Bool

    def __init__(out self):
        self.consumed = 0
        self.drives = 0
        self.stopped = False

    def consume(mut self, var work: HostWork) raises -> HttpResp:
        _ = work
        self.consumed += 1
        return HttpResp(HTTP_ACCEPTED, Dict[String, String](), String())

    def drive_outbox(mut self) raises:
        self.drives += 1

    def stop(mut self) raises:
        self.stopped = True


struct FakeIds(IdSource, Movable):
    var count: Int

    def __init__(out self):
        self.count = 0

    def next_id(mut self, node: String) raises -> String:
        self.count += 1
        return node + String(":") + String(self.count)


def make_req() raises -> HttpInReq:
    return HttpInReq(
        String("POST"),
        String("/v1/actors/a/messages"),
        Dict[String, String](),
        String("<message/>"),
        String("node-a"),
    )


def test_shared_work_queue_contract() raises:
    var queue = SharedWorkQueue()
    var driver = FakeDriver()
    run_driver_contract(driver, queue)
    assert_true(driver.stopped)


def test_threaded_queue_inbound() raises:
    var queue_raw = alloc(Layout[SharedWorkQueue](count=1)).unsafe_leak()
    queue_raw.unsafe_write(SharedWorkQueue())
    var driver_raw = alloc(Layout[FakeDriver](count=1)).unsafe_leak()
    driver_raw.unsafe_write(FakeDriver())
    var ids_raw = alloc(Layout[FakeIds](count=1)).unsafe_leak()
    ids_raw.unsafe_write(FakeIds())
    var inbound = QueueInbound[FakeIds, SharedWorkQueue](ids_raw, queue_raw)
    var worker = spawn_driver[FakeDriver, SharedWorkQueue](driver_raw, queue_raw)
    var resp = inbound.serve(make_req())
    assert_equal(resp.status, HTTP_ACCEPTED)
    worker.stop()
    assert_true(driver_raw[].consumed > 0)
    assert_true(driver_raw[].drives > 0)
    assert_true(driver_raw[].stopped)
    driver_raw.unsafe_free()
    queue_raw.unsafe_free()
    ids_raw.unsafe_free()


def main() raises:
    test_shared_work_queue_contract()
    print("  ok   shared work queue contract")
    test_threaded_queue_inbound()
    print("  ok   threaded queue inbound")
    print("host runtime: driver thread passed")
