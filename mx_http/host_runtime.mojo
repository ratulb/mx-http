from std.atomic import Atomic, Ordering
from std.collections import Dict
from std.memory import Layout, Pointer, alloc
from std.time import perf_counter_ns

from flare.runtime import libc_usleep
from flare.runtime._thread import (
    ThreadHandle,
    _OpaquePtr,
    _null_ptr,
)

from mojobox.host_runtime import Driver, HostWork, IdSource, ReplySink, WorkQueue
from mojobox.http import (
    HTTP_SERVICE_UNAVAILABLE,
    HttpIn,
    HttpInReq,
    HttpResp,
)


struct SharedSpinLock:
    var counter: Atomic[Int64]

    def __init__(out self):
        self.counter = Atomic[Int64](Int64(-1))

    def lock(mut self, owner: Int):
        while True:
            var expected = Int64(-1)
            if self.counter.compare_exchange(expected, Int64(owner)):
                return
            _ = libc_usleep(100)

    def unlock(mut self, owner: Int):
        var expected = Int64(owner)
        while not self.counter.compare_exchange(expected, Int64(-1)):
            expected = Int64(owner)


struct QueueIds(IdSource, Movable):
    var lock: SharedSpinLock
    var counter: Int

    def __init__(out self):
        self.lock = SharedSpinLock()
        self.counter = 0

    def next_id(mut self, node: String) raises -> String:
        var owner = Int(Pointer(to=self.lock))
        self.lock.lock(owner)
        var value = self.counter + 1
        self.counter = value
        _ = self.lock.unlock(owner)
        return node + String(":") + String(value)


@fieldwise_init
struct DriverContext[
    D: Driver & Movable & Deinitable,
    Q: WorkQueue & ReplySink & Movable & Deinitable,
]:
    var driver: Pointer[Self.D, MutUntrackedOrigin]
    var queue: Pointer[Self.Q, MutUntrackedOrigin]
    var running: Int64


struct SharedWorkQueue(WorkQueue, ReplySink, Movable):
    var lock: SharedSpinLock
    var work: List[HostWork]
    var replies: Dict[String, HttpResp]

    def __init__(out self):
        self.lock = SharedSpinLock()
        self.work = List[HostWork]()
        self.replies = Dict[String, HttpResp]()

    def enqueue(mut self, var item: HostWork) raises:
        var owner = Int(Pointer(to=self.lock))
        self.lock.lock(owner)
        try:
            self.work.append(item^)
        finally:
            _ = self.lock.unlock(owner)

    def dequeue(mut self, timeout_ms: Int) raises -> Optional[HostWork]:
        var deadline = perf_counter_ns() + timeout_ms * 1_000_000
        while True:
            var found = Optional[HostWork]()
            var owner = Int(Pointer(to=self.lock))
            self.lock.lock(owner)
            try:
                if len(self.work) > 0:
                    found = Optional[HostWork](self.work.pop(0))
            finally:
                _ = self.lock.unlock(owner)
            if found:
                return found^
            if perf_counter_ns() >= deadline:
                return Optional[HostWork]()
            _ = libc_usleep(1000)

    def publish(mut self, corr: String, var resp: HttpResp) raises:
        var owner = Int(Pointer(to=self.lock))
        self.lock.lock(owner)
        try:
            self.replies[corr] = resp.copy()
        finally:
            _ = self.lock.unlock(owner)

    def wait(mut self, corr: String, timeout_ms: Int) raises -> HttpResp:
        var deadline = perf_counter_ns() + timeout_ms * 1_000_000
        while True:
            var owner = Int(Pointer(to=self.lock))
            self.lock.lock(owner)
            var ready = corr in self.replies
            if ready:
                var resp = self.replies.pop(corr)
                _ = self.lock.unlock(owner)
                return resp^
            _ = self.lock.unlock(owner)
            if perf_counter_ns() >= deadline:
                var headers = Dict[String, String]()
                return HttpResp(
                    HTTP_SERVICE_UNAVAILABLE, headers^, String("driver busy")
                )
            _ = libc_usleep(1000)


def _driver_loop[
    D: Driver & Movable & Deinitable,
    Q: WorkQueue & ReplySink & Movable & Deinitable,
](arg: _OpaquePtr) -> _OpaquePtr:
    var ctx = Pointer[DriverContext[D, Q], MutUntrackedOrigin](
        unsafe_from_address=Int(arg)
    )
    var running = Pointer(to=ctx[].running).unsafe_bitcast[Scalar[DType.int64]]()
    while Atomic[Int64].load[ordering=Ordering.ACQUIRE](running) != 0:
        try:
            var item = ctx[].queue[].dequeue(10)
            if item:
                var work = item.take()
                var corr = work.corr.copy()
                var resp = ctx[].driver[].consume(work^)
                ctx[].queue[].publish(corr, resp^)
            ctx[].driver[].drive_outbox()
        except:
            pass
        _ = libc_usleep(1000)
    try:
        ctx[].driver[].stop()
    except:
        pass
    return _null_ptr()


struct DriverThread[
    D: Driver & Movable & Deinitable,
    Q: WorkQueue & ReplySink & Movable & Deinitable,
](Movable):
    var handle: Optional[ThreadHandle]
    var context: Pointer[DriverContext[Self.D, Self.Q], MutUntrackedOrigin]

    def __init__(
        out self,
        var handle: ThreadHandle,
        context: Pointer[DriverContext[Self.D, Self.Q], MutUntrackedOrigin],
    ):
        self.handle = Optional[ThreadHandle](handle^)
        self.context = context

    def stop(mut self) raises:
        var running = Pointer(to=self.context[].running).unsafe_bitcast[
            Scalar[DType.int64]
        ]()
        Atomic[Int64].store[ordering=Ordering.RELEASE](running, 0)
        if self.handle:
            var handle = self.handle.take()
            handle.join()
        self.context.unsafe_free()


def spawn_driver[
    D: Driver & Movable & Deinitable,
    Q: WorkQueue & ReplySink & Movable & Deinitable,
](
    driver: Pointer[D, MutUntrackedOrigin],
    queue: Pointer[Q, MutUntrackedOrigin],
) raises -> DriverThread[D, Q]:
    var context = alloc(Layout[DriverContext[D, Q]](count=1)).unsafe_leak()
    context.unsafe_write(DriverContext[D, Q](driver, queue, Int64(0)))
    var running = Pointer(to=context[].running).unsafe_bitcast[Scalar[DType.int64]]()
    Atomic[Int64].store[ordering=Ordering.RELEASE](running, Int64(1))
    var handle = ThreadHandle.spawn_os[_driver_loop[D, Q]](
        _OpaquePtr(unsafe_from_address=Int(context))
    )
    return DriverThread[D, Q](handle^, context)


struct QueueInbound[
    I: IdSource & Movable & Deinitable,
    Q: WorkQueue & ReplySink & Movable & Deinitable,
](HttpIn, Movable):
    var ids: Pointer[Self.I, MutUntrackedOrigin]
    var queue: Pointer[Self.Q, MutUntrackedOrigin]
    var timeout_ms: Int

    def __init__(
        out self,
        ids: Pointer[Self.I, MutUntrackedOrigin],
        queue: Pointer[Self.Q, MutUntrackedOrigin],
        timeout_ms: Int = 5000,
    ):
        self.ids = ids
        self.queue = queue
        self.timeout_ms = timeout_ms

    def serve(self, req: HttpInReq) raises -> HttpResp:
        var corr = self.ids[].next_id(String("inbound"))
        self.queue[].enqueue(HostWork(req.copy(), corr.copy()))
        return self.queue[].wait(corr, self.timeout_ms)
