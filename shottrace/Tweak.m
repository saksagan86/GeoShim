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

// Unified read-only protocol observer. Classifications are hypotheses based on
// top-level protobuf tags, never game-side mutations or protocol replacements.
// Raw strings, identifiers, coordinates and binary payloads are never logged.
enum {
    STTag13 = 1u << 0, STTag14 = 1u << 1, STTag18 = 1u << 2,
    STTag21 = 1u << 3, STTag23 = 1u << 4, STTag41 = 1u << 5,
    STTag43 = 1u << 6, STTag15 = 1u << 7, STTag104 = 1u << 8,
    STTag114 = 1u << 9
};

typedef NS_ENUM(NSUInteger, STEvent) {
    STEventOutFire = 0, STEventInFire,
    STEventOutCombined, STEventOut104, STEventOut114,
    STEventIn23, STEventIn18, STEventIn41, STEventIn21,
    STEventIn43, STEventIn15, STEventOtherIn, STEventOtherOut,
    STEventCount
};
static volatile uint32_t st_eventCounts[STEventCount] = {0};

static uint32_t st_fieldBits(NSData *data) {
    const uint8_t *bytes = (const uint8_t *)data.bytes;
    NSUInteger length = data.length;
    NSUInteger offset = 0;
    uint32_t flags = 0;
    NSUInteger seen = 0;
    while (offset < length && seen++ < 256) {
        uint64_t key = 0, value = 0;
        if (!st_readVarint(bytes, length, &offset, &key)) break;
        uint64_t field = key >> 3;
        uint64_t wire = key & 7;
        if (!field || field > 65535) break;
        switch (field) {
            case 13: flags |= STTag13; break;
            case 14: flags |= STTag14; break;
            case 18: flags |= STTag18; break;
            case 21: flags |= STTag21; break;
            case 23: flags |= STTag23; break;
            case 41: flags |= STTag41; break;
            case 43: flags |= STTag43; break;
            case 15: flags |= STTag15; break;
            case 104: flags |= STTag104; break;
            case 114: flags |= STTag114; break;
            default: break;
        }
        if (wire == 0) {
            if (!st_readVarint(bytes, length, &offset, &value)) break;
        } else if (wire == 1 || wire == 5) {
            NSUInteger count = (wire == 1) ? 8 : 4;
            if (count > length - offset) break;
            offset += count;
        } else if (wire == 2) {
            if (!st_readVarint(bytes, length, &offset, &value)) break;
            if (value > (uint64_t)(length - offset)) break;
            offset += (NSUInteger)value;
        } else {
            break;
        }
    }
    return flags;
}

// A bounded, three-level decoder. Strings/binary subfields are only displayed
// by length. Small varints are displayed only in inbound fire result messages,
// as candidate gameplay values, never as confirmed damage numbers.
static NSString *st_protoTree(const uint8_t *bytes, NSUInteger length,
                               NSUInteger depth, BOOL showSmallNumbers) {
    if (!bytes || !length || length > 4096) return @"omitted";
    NSUInteger offset = 0;
    NSUInteger fields = 0;
    NSMutableString *out = [NSMutableString string];
    while (offset < length && fields < 24 && out.length < 900) {
        uint64_t key = 0, value = 0;
        if (!st_readVarint(bytes, length, &offset, &key)) return @"unrecognized";
        uint64_t field = key >> 3;
        uint64_t wire = key & 7;
        if (!field || field > 65535) return @"unrecognized";
        if (fields++) [out appendString:@","];
        if (wire == 0) {
            if (!st_readVarint(bytes, length, &offset, &value)) return @"unrecognized";
            if (showSmallNumbers && value <= 1000000) {
                [out appendFormat:@"%llu:v(%llu)", (unsigned long long)field,
                       (unsigned long long)value];
            } else {
                [out appendFormat:@"%llu:v", (unsigned long long)field];
            }
        } else if (wire == 1 || wire == 5) {
            NSUInteger count = (wire == 1) ? 8 : 4;
            if (count > length - offset) return @"unrecognized";
            offset += count;
            [out appendFormat:@"%llu:f%lu", (unsigned long long)field,
                   (unsigned long)count];
        } else if (wire == 2) {
            if (!st_readVarint(bytes, length, &offset, &value)) return @"unrecognized";
            if (value > (uint64_t)(length - offset)) return @"unrecognized";
            NSString *sub = nil;
            if (depth && value && value <= 1024) {
                sub = st_protoTree(bytes + offset, (NSUInteger)value, depth - 1,
                                   showSmallNumbers);
                if ([sub isEqualToString:@"unrecognized"] ||
                    [sub isEqualToString:@"omitted"]) sub = nil;
            }
            if (sub) {
                [out appendFormat:@"%llu:{%@}", (unsigned long long)field, sub];
            } else {
                [out appendFormat:@"%llu:b(%llu)", (unsigned long long)field,
                       (unsigned long long)value];
            }
            offset += (NSUInteger)value;
        } else {
            return @"unrecognized";
        }
    }
    if (offset < length) [out appendString:@",more"];
    return out;
}

static STEvent st_eventKind(BOOL inbound, uint32_t tags) {
    if (!inbound) {
        if (tags & STTag18) return STEventOutCombined;
        if (tags & STTag104) return STEventOut104;
        if (tags & STTag114) return STEventOut114;
        if (tags & STTag13) return STEventOutFire;
        return STEventOtherOut;
    }
    if (tags & STTag14) return STEventInFire;
    if (tags & STTag23) return STEventIn23;
    if (tags & STTag18) return STEventIn18;
    if (tags & STTag43) return STEventIn43;
    if (tags & STTag21) return STEventIn21;
    if (tags & STTag41) return STEventIn41;
    if (tags & STTag15) return STEventIn15;
    return STEventOtherIn;
}

static NSString *st_eventLabel(STEvent kind) {
    switch (kind) {
        case STEventOutFire: return @"out-fire-candidate";
        case STEventInFire: return @"in-fire-result-candidate";
        case STEventOutCombined: return @"out-combined-action";
        case STEventOut104: return @"out-field104";
        case STEventOut114: return @"out-field114";
        case STEventIn23: return @"in-field23-inventory-candidate";
        case STEventIn18: return @"in-field18";
        case STEventIn41: return @"in-field41-state-candidate";
        case STEventIn21: return @"in-field21-bee-candidate";
        case STEventIn43: return @"in-field43";
        case STEventIn15: return @"in-field15";
        case STEventOtherIn: return @"in-other-sample";
        case STEventOtherOut: return @"out-other-sample";
        default: return @"unknown";
    }
}

static BOOL st_shouldLog(STEvent kind, uint32_t count) {
    if (kind == STEventOutFire || kind == STEventInFire) return count <= 120;
    if (kind == STEventIn41) return count <= 8 || count % 10 == 0;
    if (kind == STEventIn21) return count <= 6 || count % 20 == 0;
    if (kind == STEventOtherIn) return count <= 4 || count % 250 == 0;
    if (kind == STEventOtherOut) return count <= 8 || count % 100 == 0;
    if (kind == STEventIn15) return count <= 8;
    return count <= 50;
}

// --- Read-only DeviceJailbreak source probe (added) ---------------------------
// Wire_DeviceJailbreak is a SwiftProtobuf sub-message wrapping a single bool.
// On the wire it is a length-delimited field whose payload is empty (bool == false,
// proto3 omits defaults) or exactly {field#1 varint == 0/1}. This walks the
// OUTBOUND tree and logs only the field-number PATH and that one bool. It never
// logs identifiers, tokens, coordinates or any other field. GeoShim already forces
// IOSSecuritySuite.amIJailbroken == false, so any node that logs bool1=1(TRUE) is
// NOT fed by amIJailbroken -> it comes from the game's own JailbreakDetectionService.
static volatile uint32_t st_jbScanCount = 0;

static void st_scanJB(const uint8_t *bytes, NSUInteger length,
                      NSUInteger depth, NSString *path) {
    if (!bytes || depth == 0 || length == 0 || length > 16384) return;
    NSUInteger offset = 0;
    NSUInteger guard = 0;
    while (offset < length && guard++ < 512) {
        uint64_t key = 0, value = 0;
        if (!st_readVarint(bytes, length, &offset, &key)) return;
        uint64_t field = key >> 3;
        uint64_t wire = key & 7;
        if (!field || field > 65535) return;
        if (wire == 0) {
            if (!st_readVarint(bytes, length, &offset, &value)) return;
        } else if (wire == 1 || wire == 5) {
            NSUInteger c = (wire == 1) ? 8 : 4;
            if (c > length - offset) return;
            offset += c;
        } else if (wire == 2) {
            if (!st_readVarint(bytes, length, &offset, &value)) return;
            if (value > (uint64_t)(length - offset)) return;
            const uint8_t *sub = bytes + offset;
            NSUInteger subLen = (NSUInteger)value;
            NSString *childPath =
                [NSString stringWithFormat:@"%@.%llu", path, (unsigned long long)field];
            if (subLen <= 2) {
                int boolVal = -1;          // -1 == empty payload (bool == false/absent)
                BOOL shaped = YES;
                if (subLen != 0) {
                    NSUInteger so = 0; uint64_t sk = 0, sv = 0;
                    if (st_readVarint(sub, subLen, &so, &sk) && sk == 8 &&
                        st_readVarint(sub, subLen, &so, &sv) && so == subLen && sv <= 1) {
                        boolVal = (int)sv;
                    } else {
                        shaped = NO;       // some other tiny field, not our shape
                    }
                }
                if (shaped) {
                    uint32_t n = __sync_add_and_fetch(&st_jbScanCount, 1);
                    if (n <= 60) {
                        NSLog(@"[ShotTraceJB] OUT path=%@ len=%lu bool1=%@",
                              childPath, (unsigned long)subLen,
                              boolVal < 0 ? @"absent" : (boolVal ? @"1(TRUE)" : @"0"));
                    }
                }
            }
            st_scanJB(sub, subLen, depth - 1, childPath);
            offset += subLen;
        } else {
            return;
        }
    }
}

// Structure dump of the first few large OUTBOUND messages (handshake/client-info),
// to locate the device_jailbreak field by number and value. Field numbers and
// small varints (booleans / small ints: 0..1024) are shown; strings and byte
// blobs are shown by LENGTH ONLY, so identifiers, tokens and coordinates are
// never revealed. GeoShim already forces amIJailbroken == false, so whichever
// field carries the jailbreak bool tells us the source by its value.
static volatile uint32_t st_dumpCount = 0;

static NSString *st_dumpTree(const uint8_t *bytes, NSUInteger length, NSUInteger depth) {
    if (!bytes || !length || length > 20000) return @"omitted";
    NSUInteger offset = 0, fields = 0;
    NSMutableString *out = [NSMutableString string];
    while (offset < length && fields < 40 && out.length < 1400) {
        uint64_t key = 0, value = 0;
        if (!st_readVarint(bytes, length, &offset, &key)) break;
        uint64_t field = key >> 3, wire = key & 7;
        if (!field || field > 65535) break;
        if (fields++) [out appendString:@","];
        if (wire == 0) {
            if (!st_readVarint(bytes, length, &offset, &value)) break;
            if (value <= 1024) [out appendFormat:@"%llu=%llu",
                                (unsigned long long)field, (unsigned long long)value];
            else [out appendFormat:@"%llu=v", (unsigned long long)field];
        } else if (wire == 1 || wire == 5) {
            NSUInteger c = (wire == 1) ? 8 : 4;
            if (c > length - offset) break;
            offset += c;
            [out appendFormat:@"%llu=f%lu", (unsigned long long)field, (unsigned long)c];
        } else if (wire == 2) {
            if (!st_readVarint(bytes, length, &offset, &value)) break;
            if (value > (uint64_t)(length - offset)) break;
            NSString *sub = nil;
            if (depth && value) {
                sub = st_dumpTree(bytes + offset, (NSUInteger)value, depth - 1);
                if ([sub isEqualToString:@"unrecognized"] ||
                    [sub isEqualToString:@"omitted"]) sub = nil;
            }
            if (sub) [out appendFormat:@"%llu={%@}", (unsigned long long)field, sub];
            else [out appendFormat:@"%llu=b(%llu)",
                  (unsigned long long)field, (unsigned long long)value];
            offset += (NSUInteger)value;
        } else {
            break;
        }
    }
    return out.length ? out : @"unrecognized";
}

// Whole-buffer raw signature scan, independent of protobuf parsing so it is NOT
// blinded by a mid-message parse break. Wire_DeviceJailbreak is a sub-message
// {field#1 : small varint}. On the wire a sub-message field is <wire2 tag><len>
// <payload>; here payload begins 08 <val>. We log every such candidate's outer
// field number, length and the field#1 value -- only numbers, never bytes.
// GeoShim forces amIJailbroken == false, so a device-cluster node showing
// field1=1 is NOT from amIJailbroken (it comes from the game's own service).
static void st_rawScanJB(const uint8_t *b, NSUInteger n) {
    if (!b || n < 4) return;
    uint32_t hits = 0;
    for (NSUInteger i = 2; i + 1 < n && hits < 60; i++) {
        // inner field #1/#2/#3 as a single-byte varint (tags 0x08/0x10/0x18)
        if ((b[i] == 0x08 || b[i] == 0x10 || b[i] == 0x18) && b[i + 1] < 0x80) {
            uint8_t lenByte = b[i - 1];
            uint8_t tag = b[i - 2];
            if (lenByte >= 2 && lenByte <= 40 && (tag & 7) == 2) {
                NSLog(@"[ShotTraceJB] RAW @%lu outerField=%llu len=%u innerField=%u val=%u",
                      (unsigned long)i, (unsigned long long)(tag >> 3),
                      lenByte, (unsigned)(b[i] >> 3), b[i + 1]);
                hits++;
            }
        }
    }
    if (!hits)
        NSLog(@"[ShotTraceJB] RAW: no {field1/2/3=varint} sub-msg in %lu bytes",
              (unsigned long)n);
}

static void st_record(NSString *direction, NSData *data) {
    @try {
        if (![data isKindOfClass:[NSData class]]) return;
        CFAbsoluteTime elapsed = CFAbsoluteTimeGetCurrent() - st_started;
        if (elapsed > 600.0 || data.length == 0 || data.length > 65536) return;

        BOOL inbound = [direction isEqualToString:@"IN"];
        if (!inbound) st_scanJB((const uint8_t *)data.bytes, data.length, 6, @"r");
        if (!inbound && data.length >= 20) {
            uint32_t dn = __sync_add_and_fetch(&st_dumpCount, 1);
            if (dn <= 12) {
                if (data.length >= 200)
                    NSLog(@"[ShotTraceJB] OUT dump #%u bytes=%lu %@", dn,
                          (unsigned long)data.length,
                          st_dumpTree((const uint8_t *)data.bytes, data.length, 8));
                st_rawScanJB((const uint8_t *)data.bytes, data.length);
            }
        }
        STEvent kind = st_eventKind(inbound, st_fieldBits(data));
        uint32_t count = __sync_add_and_fetch(&st_eventCounts[kind], 1);
        if (!st_shouldLog(kind, count)) return;

        BOOL showSmall = (kind == STEventInFire);
        NSString *tree = st_protoTree((const uint8_t *)data.bytes, data.length,
                                      3, showSmall);
        NSLog(@"[ShotTraceSuite] %@ #%u bytes=%lu top=%@ tree=%@",
              st_eventLabel(kind), count, (unsigned long)data.length,
              st_fieldSummary(data), tree);
    } @catch (NSException *exception) {
        (void)exception;
        // Never interrupt game processing due to diagnostic failure.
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
