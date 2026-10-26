// ShotTrace: read-only and time-limited protocol metadata observer.
// Never records message contents, authentication data, identifiers,
// coordinates or values. Only top-level protobuf field numbers and lengths.
// This package is completely independent of GeoShim.
#import <Foundation/Foundation.h>
#import <dispatch/dispatch.h>
#import <objc/runtime.h>
#import <substrate.h>
#import <stdint.h>

static BOOL (*st_sendOriginal)(id, SEL, NSData *, NSError **) = NULL;
static void (*st_receiveOriginal)(id, SEL, id, NSData *) = NULL;
static BOOL st_outboundInstalled = NO;
static BOOL st_inboundInstalled = NO;
static CFAbsoluteTime st_started = 0;

static BOOL st_readVarint(const uint8_t *p, NSUInteger length,
                         NSUInteger *offset, uint64_t *result) {
    uint64_t value = 0;
    for (unsigned int shift = 0; shift <= 63; shift += 7) {
        if (*offset >= length) return NO;
        uint8_t byte = p[(*offset)++];
        if (shift == 63 && (byte & 0xFE) != 0) return NO;
        value |= (uint64_t)(byte & 0x7F) << shift;
        if ((byte & 0x80) == 0) {
            *result = value;
            return YES;
        }
    }
    return NO;
}

static NSString *st_fieldSummary(NSData *data) {
    const uint8_t *bytes = (const uint8_t *)data.bytes;
    NSUInteger length = data.length;
    NSUInteger offset = 0;
    NSMutableString *result = [NSMutableString string];
    NSUInteger fields = 0;

    while (offset < length && fields < 24) {
        uint64_t key = 0;
        if (!st_readVarint(bytes, length, &offset, &key)) break;
        uint64_t field = key >> 3;
        uint64_t wire = key & 7;
        if (field == 0 || field > 65535) break;
        if (fields > 0) [result appendString:@","];
        if (wire == 0) {
            uint64_t ignored = 0;
            if (!st_readVarint(bytes, length, &offset, &ignored)) break;
            [result appendFormat:@"%llu:v", (unsigned long long)field];
        } else if (wire == 1 || wire == 5) {
            NSUInteger count = wire == 1 ? 8 : 4;
            if (length - offset < count) break;
            offset += count;
            [result appendFormat:@"%llu:f%lu",
             (unsigned long long)field, (unsigned long)count];
        } else if (wire == 2) {
            uint64_t byteCount = 0;
            if (!st_readVarint(bytes, length, &offset, &byteCount)) break;
            if (byteCount > (uint64_t)(length - offset)) break;
            offset += (NSUInteger)byteCount;
            [result appendFormat:@"%llu:b(%llu)",
             (unsigned long long)field, (unsigned long long)byteCount];
        } else {
            break;
        }
        fields++;
    }

    if (fields == 0) return @"unrecognized";
    if (offset < length) [result appendString:@",..."];
    return result;
}

static void st_record(NSString *direction, NSData *data) {
    @try {
        if (![data isKindOfClass:[NSData class]]) return;
        CFAbsoluteTime elapsed = CFAbsoluteTimeGetCurrent() - st_started;
        if (elapsed > 600.0 || data.length == 0 || data.length > 65536) return;
        NSLog(@"[ShotTrace] %@ bytes=%lu fields=%@", direction,
              (unsigned long)data.length, st_fieldSummary(data));
    } @catch (NSException *exception) {
        (void)exception;
        // Diagnostic failure must never interrupt the game.
    }
}

// Always forward original arguments, return value and payload unchanged.
static BOOL st_sendData(id receiver, SEL command, NSData *data, NSError **error) {
    BOOL result = st_sendOriginal(receiver, command, data, error);
    if (result) st_record(@"OUT", data);
    return result;
}

static void st_receiveData(id receiver, SEL command, id socket, NSData *data) {
    st_receiveOriginal(receiver, command, socket, data);
    st_record(@"IN", data);
}

static void st_tryInstall(int remaining) {
    if (!st_outboundInstalled) {
        Class socketClass = objc_getClass("SRWebSocket");
        SEL selector = sel_registerName("sendData:error:");
        if (socketClass && class_getInstanceMethod(socketClass, selector)) {
            MSHookMessageEx(socketClass, selector, (IMP)st_sendData,
                            (IMP *)&st_sendOriginal);
            st_outboundInstalled = st_sendOriginal != NULL;
            NSLog(@"[ShotTrace] outbound installed=%d", st_outboundInstalled);
        }
    }

    if (!st_inboundInstalled) {
        Class managerClass = objc_getClass("_TtC9Cheapshot13SocketManager");
        SEL selector = sel_registerName("webSocket:didReceiveMessageWithData:");
        if (managerClass && class_getInstanceMethod(managerClass, selector)) {
            MSHookMessageEx(managerClass, selector, (IMP)st_receiveData,
                            (IMP *)&st_receiveOriginal);
            st_inboundInstalled = st_receiveOriginal != NULL;
            NSLog(@"[ShotTrace] inbound installed=%d", st_inboundInstalled);
        }
    }

    if ((!st_outboundInstalled || !st_inboundInstalled) && remaining > 0) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)NSEC_PER_SEC),
                       dispatch_get_main_queue(), ^{
            st_tryInstall(remaining - 1);
        });
    } else {
        NSLog(@"[ShotTrace] init done outbound=%d inbound=%d; 10-minute metadata-only window",
              st_outboundInstalled, st_inboundInstalled);
    }
}

__attribute__((constructor))
static void st_initialize(void) {
    @autoreleasepool {
        NSString *executable = [NSBundle mainBundle].executablePath.lastPathComponent;
        NSString *bundle = [NSBundle mainBundle].bundleIdentifier;
        NSLog(@"[ShotTrace] constructor executable=%@ bundle=%@", executable, bundle);
        if (![executable isEqualToString:@"Cheapshot"] &&
            ![bundle isEqualToString:@"co.cheapshot.new"]) return;
        st_started = CFAbsoluteTimeGetCurrent();
        st_tryInstall(15);
    }
}
