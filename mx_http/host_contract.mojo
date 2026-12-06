from .http import HttpInReq, HttpResp

@fieldwise_init
struct HostWork(Copyable, Movable):
    var req: HttpInReq
    var corr: String

trait Driver:
    def consume(mut self, var work: HostWork) raises -> HttpResp:
        ...

    def drive_outbox(mut self) raises:
        ...

    def stop(mut self) raises:
        ...

trait WorkQueue:
    def enqueue(mut self, var work: HostWork) raises:
        ...

    def dequeue(mut self, timeout_ms: Int) raises -> Optional[HostWork]:
        ...

trait ReplySink:
    def publish(mut self, corr: String, var resp: HttpResp) raises:
        ...

    def wait(mut self, corr: String, timeout_ms: Int) raises -> HttpResp:
        ...

trait IdSource:
    def next_id(mut self, node: String) raises -> String:
        ...


from std.collections import Dict

from .http import HTTP_ACCEPTED, HttpInReq, HttpResp


def _check(cond: Bool, what: String) raises:
    if not cond:
        raise Error("host runtime contract failure: " + what)


def _case(name: String):
    print("  ok  ", name)


def run_driver_contract[
    D: Driver & Movable & Deinitable,
    Q: WorkQueue & ReplySink & Movable & Deinitable,
](mut driver: D, mut queue: Q) raises:
    var headers = Dict[String, String]()
    var req = HttpInReq(
        String("POST"),
        String("/v1/actors/a/messages"),
        headers^,
        String("<message/>"),
        String("trusted"),
    )
    queue.enqueue(HostWork(req^, String("c1")))
    var popped = queue.dequeue(1000)
    var work = popped.take()
    _check(work.req.peer_node == String("trusted"), "peer carried through queue")
    var resp = driver.consume(work^)
    _check(resp.status == HTTP_ACCEPTED, "driver accepted work")
    _case("queue to driver")
    queue.publish(String("c1"), resp^)
    var reply = queue.wait(String("c1"), 1000)
    _check(reply.status == HTTP_ACCEPTED, "reply published by correlation")
    _case("reply correlation")
    driver.drive_outbox()
    driver.stop()
    _case("driver lifecycle")
