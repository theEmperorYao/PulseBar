// Build standalone using scripts/test-fan-bridge.sh. No hardware connection.
#include <IOKit/IOKitLib.h>
#include <assert.h>
static kern_return_t simulate(io_connect_t, uint32_t, const void *, size_t, void *, size_t *);
#define IOConnectCallStructMethod simulate
#include "../../Sources/FanControlBridge/FanControlBridge.c"
#undef IOConnectCallStructMethod

static int mode, modeWrites, targetWrites, lag, busy;
static int32_t denial;
static float target;
static kern_return_t simulate(io_connect_t port, uint32_t selector, const void *input, size_t n,
                              void *output, size_t *size) {
    assert(port == 42 && selector == 2 && n == sizeof(Message) && *size == n);
    const Message *in = input;
    Message *out = output;
    uint32_t k = in->key;
    if (in->command == 9) {
        int byte = k == code("FNum") || k == code("F0Md");
        out->info = (Info){byte ? 1 : 4, code(byte ? "ui8 " : "flt "), 0};
    } else if (in->command == 5) {
        if (k == code("FNum")) out->bytes[0] = 1;
        else if (k == code("F0Md")) out->bytes[0] = mode;
        else {
            float f = 1522;
            if (k == code("F0Mn")) f = 1499;
            else if (k == code("F0Mx")) f = 4296;
            else if (k == code("F0Tg")) {
                if (targetWrites && lag > 0) lag--;
                else f = target;
            } else assert(k == code("F0Ac"));
            memcpy(out->bytes, &f, 4);
        }
    } else {
        assert(in->command == 6);
        if (k == code("F0Md")) { modeWrites++; mode = in->bytes[0]; }
        else {
            assert(k == code("F0Tg") && mode == 1);
            targetWrites++;
            if (denial) return denial;
            if (busy) { busy--; return kIOReturnBusy; }
            memcpy(&target, in->bytes, 4);
        }
    }
    return 0;
}

int main(void) {
    PBFCConnection c = {.port = 42};
    double effective = 0;
    target = 1522; mode = 1; lag = 3;
    assert(pb_fc_set_target(&c, 0, 4140, &effective) == 0);
    assert(effective == 4140 && modeWrites == 0 && targetWrites == 1);
    targetWrites = 0; target = 1522; lag = 20;
    assert(pb_fc_set_target(&c, 0, 4140, &effective) == kIOReturnError);
    assert(c.report.step == 4 && c.report.mismatch && c.report.observed == 1522 && targetWrites == 1);
    lag = 0; targetWrites = 0; denial = kIOReturnNotPermitted;
    assert(pb_fc_set_target(&c, 0, 4150, &effective) == kIOReturnNotPermitted);
    assert(c.report.step == 3 && !c.report.mismatch && targetWrites == 1);
    mode = 3; targetWrites = 0; denial = 0; busy = 1;
    assert(pb_fc_set_target(&c, 0, 2217, &effective) == 0);
    assert(effective == 2217 && modeWrites == 1 && targetWrites == 2);
    assert(pb_fc_set_automatic(&c, 0) == 0 && mode == 0);
    puts("Simulated fan bridge passed: delayed readback, mismatch, denial, busy, auto.");
}
