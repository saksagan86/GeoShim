// ShotTrace: read-only and time-limited protocol metadata observer.
// Never records message contents, authentication data, identifiers,
// coordinates or values. Only top-level protobuf field numbers and lengths.
// This package is completely independent of GeoShim.
#import <Foundation/Foundation.h>
#import <dispatch/dispatch.h>
#import <objc/runtime.h>
#import <substrate.h>
#import <stdint.h>
#import <stdlib.h>
#import <string.h>

static BOOL (*st_sendOriginal)(id, SEL, NSData *, NSError **) = NULL;
static void (*st_frameOriginal)(id, SEL, NSData *, uint8_t) = NULL;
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

// Summarize one embedded protobuf field without logging its raw values.
// In Cheapshot's inbound fire response, the top-level field is 14.
static NSData *st_embeddedField(NSData *data, uint64_t wantedField) {
    const uint8_t *bytes = (const uint8_t *)data.bytes;
    NSUInteger length = data.length;
    NSUInteger offset = 0;
    NSUInteger fields = 0;
    while (offset < length && fields++ < 128) {
        uint64_t key = 0;
        if (!st_readVarint(bytes, length, &offset, &key)) break;
        uint64_t field = key >> 3;
        uint64_t wire = key & 7;
        if (field == 0 || field > 65535) break;
        if (wire == 0) {
            uint64_t ignored = 0;
            if (!st_readVarint(bytes, length, &offset, &ignored)) break;
        } else if (wire == 1 || wire == 5) {
            NSUInteger count = wire == 1 ? 8 : 4;
            if (length - offset < count) break;
            offset += count;
        } else if (wire == 2) {
            uint64_t byteCount = 0;
            if (!st_readVarint(bytes, length, &offset, &byteCount)) break;
            if (byteCount > (uint64_t)(length - offset)) break;
            if (field == wantedField && byteCount <= 4096) {
                return [data subdataWithRange:NSMakeRange(offset, (NSUInteger)byteCount)];
            }
            offset += (NSUInteger)byteCount;
        } else {
            break;
        }
    }
    return nil;
}

static NSString *st_childShapes(NSData *data) {
    const uint8_t *bytes = (const uint8_t *)data.bytes;
    NSUInteger length = data.length;
    NSUInteger offset = 0;
    NSUInteger examined = 0;
    NSUInteger children = 0;
    NSMutableString *output = [NSMutableString string];
    while (offset < length && examined++ < 32 && children < 8) {
        uint64_t key = 0;
        if (!st_readVarint(bytes, length, &offset, &key)) break;
        uint64_t field = key >> 3;
        uint64_t wire = key & 7;
        if (field == 0 || field > 65535) break;
        if (wire == 0) {
            uint64_t ignored = 0;
            if (!st_readVarint(bytes, length, &offset, &ignored)) break;
        } else if (wire == 1 || wire == 5) {
            NSUInteger count = wire == 1 ? 8 : 4;
            if (length - offset < count) break;
            offset += count;
        } else if (wire == 2) {
            uint64_t byteCount = 0;
            if (!st_readVarint(bytes, length, &offset, &byteCount)) break;
            if (byteCount > (uint64_t)(length - offset)) break;
            if (byteCount > 0 && byteCount <= 512) {
                NSData *candidate = [data subdataWithRange:
                       NSMakeRange(offset, (NSUInteger)byteCount)];
                NSString *shape = st_fieldSummary(candidate);
                if (![shape isEqualToString:@"unrecognized"]) {
                    if (children) [output appendString:@";"];
                    [output appendFormat:@"%llu:{%@}",
                           (unsigned long long)field, shape];
                    children++;
                }
            }
            offset += (NSUInteger)byteCount;
        } else {
            break;
        }
    }
    return children ? output : @"none";
}

static volatile uint32_t st_fireShapeCount = 0;

static void st_record(NSString *direction, NSData *data) {
    @try {
        if (![data isKindOfClass:[NSData class]]) return;
        CFAbsoluteTime elapsed = CFAbsoluteTimeGetCurrent() - st_started;
        if (elapsed > 600.0 || data.length == 0 || data.length > 65536) return;
        NSLog(@"[ShotTrace] %@ bytes=%lu fields=%@", direction,
              (unsigned long)data.length, st_fieldSummary(data));
        if ([direction isEqualToString:@"IN"]) {
            NSData *fire = st_embeddedField(data, 14);
            if (fire && __sync_fetch_and_add(&st_fireShapeCount, 1) < 24) {
                NSLog(@"[ShotTraceFire] IN14 bytes=%lu fields=%@ children=%@",
                      (unsigned long)fire.length, st_fieldSummary(fire),
                      st_childShapes(fire));
            }
        }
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

// Observe binary frames at the SocketRocket transport boundary, independent of
// the Swift delegate implementation. The original frame handler always runs first.
// Binary opcode=2 is defined by RFC 6455; control and text frames are ignored.
static void st_incomingFrame(id receiver, SEL command, NSData *data, uint8_t opcode) {
    st_frameOriginal(receiver, command, data, opcode);
    if (opcode == 2) st_record(@"IN", data);
}

// This private selector is version-dependent. Confirm its ABI at runtime and
// refuse to install rather than risk a mismatched hook or a game crash.
static BOOL st_frameSignatureMatches(Method method) {
    if (!method || method_getNumberOfArguments(method) != 4) return NO;
    char *result = method_copyReturnType(method);
    char *dataType = method_copyArgumentType(method, 2);
    char *opType = method_copyArgumentType(method, 3);
    BOOL valid = result && dataType && opType &&
                 strcmp(result, "v") == 0 &&
                 dataType[0] == '@' &&
                 strcmp(opType, "C") == 0;
    if (result) free(result);
    if (dataType) free(dataType);
    if (opType) free(opType);
    return valid;
}

static BOOL st_reportedInboundAvailability = NO;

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
        Class socketClass = objc_getClass("SRWebSocket");
        SEL selector = sel_registerName("_handleFrameWithData:opCode:");
        Method method = socketClass ? class_getInstanceMethod(socketClass, selector) : NULL;
        BOOL safe = st_frameSignatureMatches(method);
        if (!st_reportedInboundAvailability && socketClass) {
            st_reportedInboundAvailability = YES;
            NSLog(@"[ShotTrace] inbound candidate class=1 method=%d safeABI=%d signature=%s",
                  method != NULL, safe, method ? method_getTypeEncoding(method) : "missing");
        }
        if (safe) {
            MSHookMessageEx(socketClass, selector, (IMP)st_incomingFrame,
                            (IMP *)&st_frameOriginal);
            st_inboundInstalled = st_frameOriginal != NULL;
            NSLog(@"[ShotTrace] inbound installed=%d via SocketRocket binary frames",
                  st_inboundInstalled);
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
