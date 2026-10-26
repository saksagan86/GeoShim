// Minimal load-only diagnostic. Does not hook methods or inspect network data.
#import <Foundation/Foundation.h>

__attribute__((constructor))
static void st_probe_load(void) {
    @autoreleasepool {
        NSString *executable = [NSBundle mainBundle].executablePath.lastPathComponent;
        NSString *bundle = [NSBundle mainBundle].bundleIdentifier;
        NSLog(@"[ShotTraceProbe] loaded executable=%@ bundle=%@", executable, bundle);
    }
}
