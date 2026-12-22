#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <os/os_sync_wait_on_address.h>
#include <stdatomic.h>
#include <time.h>

// The submitting thread owns the queue. Workers only touch released slots.
enum { slots = 4 };
static id<MTLCommandQueue> queue;
static id<MTLSharedEvent> event;
static id<MTLComputePipelineState> clear, count, scan, scatter, pairs;
static id<MTLBuffer> inputs[slots], outputs[slots];
static id<MTLCommandBuffer> commands[slots];
static uint64_t sequence, markers[slots];

// A later signal can pass a failed command's marker. Always check the exact
// command before recycling its slot, and drain every outstanding slot at exit.
static bool retire(unsigned slot) {
    id<MTLCommandBuffer> cmd = commands[slot];
    if (!cmd) return true;
    if (cmd.status < MTLCommandBufferStatusCompleted) [cmd waitUntilCompleted];
    if (cmd.status != MTLCommandBufferStatusCompleted) return false;
    commands[slot] = nil;
    return true;
}

bool batchFinish(void) {
    bool ok = true;
    for (unsigned i = 0; i < slots; ++i) {
        if (!retire(i)) ok = false;
    }
    return ok;
}

void batchDeinit(void) {
    batchFinish();
    for (unsigned i = 0; i < slots; ++i) {
        commands[i] = nil;
        inputs[i] = outputs[i] = nil;
        markers[i] = 0;
    }
    clear = count = scan = scatter = pairs = nil;
    queue = nil;
    event = nil;
    sequence = 0;
}

static id<MTLComputePipelineState> kernel(id<MTLLibrary> lib, NSString *name, unsigned threads) {
    id<MTLFunction> function = [lib newFunctionWithName:name];
    if (!function) return nil;
    NSError *error = nil;
    id<MTLComputePipelineState> p = [lib.device newComputePipelineStateWithFunction:function error:&error];
    if (!p) NSLog(@"%@", error);
    if (p.threadExecutionWidth != 32 || p.maxTotalThreadsPerThreadgroup < threads) return nil;
    return p;
}

bool batchInit(const char *source, size_t inputBytesPerSlot, size_t outputBytesPerSlot) {
    @autoreleasepool {
        batchDeinit();
        if (!source || !inputBytesPerSlot || !outputBytesPerSlot) return false;
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        if (![device supportsFamily:MTLGPUFamilyApple7] || inputBytesPerSlot > device.maxBufferLength ||
            outputBytesPerSlot > device.maxBufferLength) return false;
        MTLCompileOptions *options = [MTLCompileOptions new];
        if (@available(macOS 15.0, *)) {
            options.mathMode = MTLMathModeSafe;
            options.mathFloatingPointFunctions = MTLMathFloatingPointFunctionsPrecise;
        } else return false;
        NSError *error = nil;
        id<MTLLibrary> lib = [device newLibraryWithSource:@(source) options:options error:&error];
        if (!lib) { NSLog(@"%@", error); return false; }
        clear = kernel(lib, @"clearHeads", 128);
        count = kernel(lib, @"countTracks", 128);
        scan = kernel(lib, @"scanHeads", 256);
        scatter = kernel(lib, @"scatter", 128);
        pairs = kernel(lib, @"checkPairs", 128);
        queue = [device newCommandQueue];
        event = [device newSharedEvent];
        if (!clear || !count || !scan || !scatter || !pairs || !queue || !event) {
            batchDeinit();
            return false;
        }
        for (unsigned i = 0; i < slots; ++i) {
            inputs[i] = [device newBufferWithLength:inputBytesPerSlot options:MTLResourceStorageModeShared];
            outputs[i] = [device newBufferWithLength:outputBytesPerSlot options:MTLResourceStorageModeShared];
            if (!inputs[i] || !outputs[i]) {
                batchDeinit();
                return false;
            }
            // The shader only writes active forces, never the host metadata tail.
            memset(outputs[i].contents, 0, outputBytesPerSlot);
        }
        return true;
    }
}

void *batchInput(unsigned slot) { return slot < slots ? inputs[slot].contents : NULL; }
void *batchOutput(unsigned slot) { return slot < slots ? outputs[slot].contents : NULL; }

static void dispatch(id<MTLComputeCommandEncoder> encoder, id<MTLComputePipelineState> p,
                     unsigned width, unsigned worlds, unsigned threads) {
    [encoder setComputePipelineState:p];
    [encoder dispatchThreads:MTLSizeMake(width, worlds, 1) threadsPerThreadgroup:MTLSizeMake(threads, 1, 1)];
}

bool batchSubmit(unsigned slot, unsigned width, unsigned worlds) {
    @autoreleasepool {
        if (slot >= slots || !width || width > 6000 || !worlds || worlds > 16 || !retire(slot)) return false;
        id<MTLCommandBuffer> cmd = [queue commandBuffer];
        id<MTLComputeCommandEncoder> encoder = [cmd computeCommandEncoder];
        if (!encoder) return false;
        [encoder setBuffer:inputs[slot] offset:0 atIndex:0];
        [encoder setBuffer:outputs[slot] offset:0 atIndex:1];
        dispatch(encoder, clear, 4096, worlds, 128);
        dispatch(encoder, count, width, worlds, 128);
        dispatch(encoder, scan, 256, worlds, 256);
        dispatch(encoder, scatter, width, worlds, 128);
        dispatch(encoder, pairs, width * 2, worlds, 128);
        [encoder endEncoding];
        commands[slot] = cmd;
        markers[slot] = ++sequence;
        [cmd encodeSignalEvent:event value:sequence];
        [cmd commit];
        return true;
    }
}

int batchReady(unsigned slot) {
    if (slot >= slots || !commands[slot] || commands[slot].status == MTLCommandBufferStatusError) return -1;
    return event.signaledValue >= markers[slot];
}

double now(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e3; }

void waitCpu(_Atomic unsigned long *addr, unsigned long expected) {
    unsigned long value;
    while ((value = atomic_load_explicit(addr, memory_order_acquire)) < expected)
        os_sync_wait_on_address(addr, value, sizeof(*addr), 0);
}

void wakeCpu(_Atomic unsigned long *addr) {
    os_sync_wake_by_address_all(addr, sizeof(*addr), 0);
}
