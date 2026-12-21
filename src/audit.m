#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

// One command queue for the duration of the headless audit. The producer
// fills the other shared buffer while Metal reads this one.
static id<MTLCommandQueue> queue;
static id<MTLComputePipelineState> pipeline;
static id<MTLBuffer> frames[2], conflicts;
static id<MTLCommandBuffer> running;

bool auditInit(const char *source, size_t bytes, size_t results) {
    @autoreleasepool {
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        if (!device) return false;
        NSError *error = nil;
        MTLCompileOptions *options = [MTLCompileOptions new];
        if (@available(macOS 15.0, *)) options.mathMode = MTLMathModeSafe;
        else options.fastMathEnabled = NO;
        id<MTLLibrary> lib = [device newLibraryWithSource:@(source) options:options error:&error];
        if (lib) pipeline = [device newComputePipelineStateWithFunction:[lib newFunctionWithName:@"checkPairs"] error:&error];
        if (!pipeline) { NSLog(@"%@", error); return false; }
        queue = [device newCommandQueue];
        for (int i = 0; i < 2; ++i)
            frames[i] = [device newBufferWithLength:bytes options:MTLResourceStorageModeShared];
        conflicts = [device newBufferWithLength:results options:MTLResourceStorageModeShared];
        return queue && frames[0] && frames[1] && conflicts;
    }
}

void *auditBuffer(unsigned slot) { return frames[slot].contents; }

bool auditSubmit(unsigned slot, unsigned width, unsigned count, unsigned stride) {
    @autoreleasepool {
        memset(conflicts.contents, 0xff, conflicts.length);
        running = [queue commandBuffer];
        id<MTLComputeCommandEncoder> encoder = [running computeCommandEncoder];
        if (!encoder) return false;
        [encoder setComputePipelineState:pipeline];
        [encoder setBuffer:frames[slot] offset:0 atIndex:0];
        [encoder setBuffer:conflicts offset:0 atIndex:1];
        [encoder setBytes:&stride length:sizeof(stride) atIndex:2];
        [encoder dispatchThreads:MTLSizeMake(width, count, 1) threadsPerThreadgroup:MTLSizeMake(128, 1, 1)];
        [encoder endEncoding];
        [running commit];
        return true;
    }
}

const unsigned *auditWait(void) {
    @autoreleasepool {
        [running waitUntilCompleted];
        if (running.status != MTLCommandBufferStatusCompleted) { NSLog(@"%@", running.error); return NULL; }
        running = nil;
        return conflicts.contents;
    }
}
