#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <os/os_sync_wait_on_address.h>
#include <stdatomic.h>
#include <time.h>

// The submitting thread owns the queue. Workers only touch released slots.
enum { slots = 4, forceBuffers = 2, flightBuffers = 5 };
// Both ticks share the grid and resident agents. Forces, updates and
// samples have distinct rows so both ticks can be verified after completion.
static bool pairedBuffer(unsigned index) {
    return index == 1 || index == 3 || index == 4;
}

static id<MTLCommandQueue> queue;
static id<MTLSharedEvent> event;
static id<MTLComputePipelineState> clear, count, scan, scatter, pairs;
static id<MTLBuffer> buffers[slots][flightBuffers], geometry;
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

// The single-world profile needs the completed command's execution interval.
double batchProfileFinish(void) {
    id<MTLCommandBuffer> cmd = commands[0];
    if (!cmd || !retire(0)) return -1;
    return (cmd.GPUEndTime - cmd.GPUStartTime) * 1e6;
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
        for (unsigned j = 0; j < flightBuffers; ++j) buffers[i][j] = nil;
        markers[i] = 0;
    }
    clear = count = scan = scatter = pairs = nil;
    geometry = nil;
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

bool batchInit(const char *source, const size_t *sizes, const void *map, size_t mapBytes) {
    @autoreleasepool {
        batchDeinit();
        const unsigned n = map ? flightBuffers : forceBuffers;
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        if (![device supportsFamily:MTLGPUFamilyApple7] || mapBytes > device.maxBufferLength) return false;
        for (unsigned j = 0; j < n; ++j) if (!sizes[j] || sizes[j] > device.maxBufferLength) return false;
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
        if (map) {
            geometry = [device newBufferWithBytes:map length:mapBytes options:MTLResourceStorageModeShared];
        }
        queue = [device newCommandQueue];
        event = [device newSharedEvent];
        if (!clear || !count || !scan || !scatter || !pairs || !queue || !event ||
            (map && !geometry)) {
            batchDeinit();
            return false;
        }
        for (unsigned i = 0; i < slots; ++i) {
            for (unsigned j = 0; j < n; ++j) {
                // With resident movement the GPU alone builds and reads the force input.
                MTLResourceOptions storage = map && j == 0 ? MTLResourceStorageModePrivate : MTLResourceStorageModeShared;
                buffers[i][j] = [device newBufferWithLength:sizes[j] * (map && pairedBuffer(j) ? 2 : 1) options:storage];
                if (!buffers[i][j]) {
                    batchDeinit();
                    return false;
                }
            }
            // Only CPU movement reads the metadata after the force array.
            if (!map) memset(buffers[i][1].contents, 0, buffers[i][1].length);
        }
        return true;
    }
}

void *batchBuffer(unsigned slot, unsigned index) {
    return slot < slots && index < flightBuffers ? buffers[slot][index].contents : NULL;
}

void *batchSecondBuffer(unsigned slot, unsigned index) {
    if (!geometry || slot >= slots || !pairedBuffer(index)) return NULL;
    id<MTLBuffer> b = buffers[slot][index];
    return (char *)b.contents + b.length / 2;
}

static void dispatch(id<MTLComputeCommandEncoder> encoder, id<MTLComputePipelineState> p,
                     unsigned width, unsigned worlds, unsigned threads) {
    [encoder setComputePipelineState:p];
    [encoder dispatchThreads:MTLSizeMake(width, worlds, 1) threadsPerThreadgroup:MTLSizeMake(threads, 1, 1)];
}

bool batchSubmit(unsigned slot, unsigned width, unsigned worlds, unsigned second, bool verify) {
    @autoreleasepool {
        if (slot >= slots || !width || width > 6000 || second > 6000 || (second && !geometry) || !worlds || worlds > 16 || !retire(slot)) return false;
        id<MTLCommandBuffer> cmd = [queue commandBuffer];
        id<MTLComputeCommandEncoder> encoder = [cmd computeCommandEncoder];
        if (!encoder) return false;
        const unsigned n = geometry ? flightBuffers : forceBuffers;
        for (unsigned i = 0; i < n; ++i) [encoder setBuffer:buffers[slot][i] offset:0 atIndex:i];
        if (geometry) {
            [encoder setBuffer:geometry offset:0 atIndex:flightBuffers];
            [encoder setBytes:&verify length:sizeof(verify) atIndex:6];
        }
        for (unsigned pass = 0; pass < (second ? 2 : 1); ++pass) {
            if (pass) {
                for (unsigned j = 1; j < n; ++j) {
                    if (pairedBuffer(j)) [encoder setBufferOffset:buffers[slot][j].length / 2 atIndex:j];
                }
                width = second;
            }
            dispatch(encoder, clear, 4096, worlds, 128);
            dispatch(encoder, count, width, worlds, 128);
            dispatch(encoder, scan, 256, worlds, 256);
            dispatch(encoder, scatter, width, worlds, 128);
            dispatch(encoder, pairs, width * 2, worlds, 128);
        }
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
