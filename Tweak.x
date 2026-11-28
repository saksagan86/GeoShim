
#import <CoreLocation/CoreLocation.h>
#import <objc/runtime.h>
#import <notify.h>
#import <os/lock.h>
#import <stdlib.h>
#import <string.h>
#import <signal.h>
#import <unistd.h>
#import <dlfcn.h>
#import <substrate.h>

#import "GSCommon.h"
#import "GSConfig.h"
#import "GSLocationFactory.h"

extern int libSandy_applyProfile(const char *profileName);

#pragma mark - Process guard

static BOOL gs_isLocationd(void) {
    const char *name = getprogname();
    return name && strcmp(name, "locationd") == 0;
}


#pragma mark - CheapShot IOSSecuritySuite diagnostic

typedef bool (*GSISSCheck)(void);
static GSISSCheck gISSJailbrokenOrig = NULL;
static GSISSCheck gISSReverseOrig = NULL;

static bool gs_issJailbrokenCheck(void) {
    bool original = gISSJailbrokenOrig ? gISSJailbrokenOrig() : false;
    NSLog(@"[GeoShimISS] amIJailbroken original=%d overridden=0", (int)original);
    return false;
}

static bool gs_issReverseCheck(void) {
    bool original = gISSReverseOrig ? gISSReverseOrig() : false;
    NSLog(@"[GeoShimISS] amIReverseEngineered original=%d overridden=0", (int)original);
    return false;
}

static void gs_installCheapshotISSHooks(void) {
    void *jb = dlsym(RTLD_DEFAULT, "$s16IOSSecuritySuiteAAC13amIJailbrokenSbyFZ");
    void *rev = dlsym(RTLD_DEFAULT, "$s16IOSSecuritySuiteAAC20amIReverseEngineeredSbyFZ");
    NSLog(@"[GeoShimISS] targets jailbreak=%p reverse=%p", jb, rev);
    if (jb) {
        MSHookFunction(jb, (void *)gs_issJailbrokenCheck, (void **)&gISSJailbrokenOrig);
        NSLog(@"[GeoShimISS] jailbreak hook installed (orig=%p)", (void *)gISSJailbrokenOrig);
    }
    if (rev) {
        MSHookFunction(rev, (void *)gs_issReverseCheck, (void **)&gISSReverseOrig);
        NSLog(@"[GeoShimISS] reverse hook installed (orig=%p)", (void *)gISSReverseOrig);
    }
}

#pragma mark - Daemon hook (locationd): CLLocation

static IMP gEncodeWithCoderOrig = NULL;

static void gs_encodeWithCoder(id self, SEL _cmd, NSCoder *coder) {
    @try {
        GSLocationFactory *factory = [GSLocationFactory shared];
        if (factory.active && [self isKindOfClass:[CLLocation class]]) {
            CLLocation *real = (CLLocation *)self;

            if (CLLocationCoordinate2DIsValid(real.coordinate)) {
                [factory noteRealLocation:real];
                CLLocation *fake = [factory spoofedLocationFromReal:real];
                if (fake && gEncodeWithCoderOrig) {
                    if (GEOSHIM_DEBUG_BUILD) {
                        GSLog(@"locationd: encode %f,%f -> %f,%f",
                              real.coordinate.latitude, real.coordinate.longitude,
                              fake.coordinate.latitude, fake.coordinate.longitude);
                    }
                    ((void (*)(id, SEL, NSCoder *))gEncodeWithCoderOrig)(fake, _cmd, coder);
                    return;
                }
            }
        }
    } @catch (NSException *e) {
        GSLog(@"locationd: encodeWithCoder substitution failed: %@", e);
    }

    if (gEncodeWithCoderOrig) {
        ((void (*)(id, SEL, NSCoder *))gEncodeWithCoderOrig)(self, _cmd, coder);
    }
}

static void gs_installDaemonHook(void) {
    SEL sel = @selector(encodeWithCoder:);
    Method m = class_getInstanceMethod([CLLocation class], sel);
    if (!m) {
        GSLog(@"locationd: CLLocation has no encodeWithCoder:; daemon hook not installed");
        return;
    }
    gEncodeWithCoderOrig = method_getImplementation(m);
    method_setImplementation(m, (IMP)gs_encodeWithCoder);
    GSLog(@"locationd: CLLocation encodeWithCoder: hook installed");
}

#pragma mark - Daemon hook (locationd): CLVisit

static IMP gVisitEncodeOrig = NULL;
static ptrdiff_t gVisitCoordOffset = -1;              // CLLocationCoordinate2D
static ptrdiff_t gVisitLatOffset = -1, gVisitLonOffset = -1;  // fallback: 2 doubles

static void gs_visitEncodeWithCoder(id self, SEL _cmd, NSCoder *coder) {
    @try {
        GSLocationFactory *factory = [GSLocationFactory shared];
        if (factory.active && [self isKindOfClass:[CLVisit class]]) {
            CLLocation *fake = [factory spoofedLocationFromReal:nil];
            if (fake && CLLocationCoordinate2DIsValid(fake.coordinate)) {
                CLVisit *copy = [(CLVisit *)self copy];
                if (copy) {
                    uint8_t *base = (uint8_t *)(__bridge void *)copy;
                    BOOL wrote = NO;
                    if (gVisitCoordOffset >= 0) {
                        *(CLLocationCoordinate2D *)(base + gVisitCoordOffset) = fake.coordinate;
                        wrote = YES;
                    } else if (gVisitLatOffset >= 0 && gVisitLonOffset >= 0) {
                        *(double *)(base + gVisitLatOffset) = fake.coordinate.latitude;
                        *(double *)(base + gVisitLonOffset) = fake.coordinate.longitude;
                        wrote = YES;
                    }
                    if (wrote && gVisitEncodeOrig) {
                        if (GEOSHIM_DEBUG_BUILD) {
                            GSLog(@"locationd: visit -> %f,%f",
                                  fake.coordinate.latitude, fake.coordinate.longitude);
                        }
                        ((void (*)(id, SEL, NSCoder *))gVisitEncodeOrig)(copy, _cmd, coder);
                        return;
                    }
                }
            }
        }
    } @catch (NSException *e) {
        GSLog(@"locationd: CLVisit encode substitution failed: %@", e);
    }

    if (gVisitEncodeOrig) {
        ((void (*)(id, SEL, NSCoder *))gVisitEncodeOrig)(self, _cmd, coder);
    }
}

static void gs_installVisitHook(void) {
    Class c = [CLVisit class];
    if (!c) return;

    Ivar coord = class_getInstanceVariable(c, "_coordinate");
    if (coord) {
        gVisitCoordOffset = ivar_getOffset(coord);
    } else {
        Ivar la = class_getInstanceVariable(c, "_latitude");
        Ivar lo = class_getInstanceVariable(c, "_longitude");
        if (la && lo) {
            gVisitLatOffset = ivar_getOffset(la);
            gVisitLonOffset = ivar_getOffset(lo);
        }
    }

    if (gVisitCoordOffset < 0 && (gVisitLatOffset < 0 || gVisitLonOffset < 0)) {
        GSLog(@"locationd: CLVisit coordinate ivar not found; visits left unspoofed");
        return;
    }

    Method m = class_getInstanceMethod(c, @selector(encodeWithCoder:));
    if (!m) {
        GSLog(@"locationd: CLVisit has no encodeWithCoder:; visit hook not installed");
        return;
    }
    gVisitEncodeOrig = method_getImplementation(m);
    method_setImplementation(m, (IMP)gs_visitEncodeWithCoder);
    GSLog(@"locationd: CLVisit encodeWithCoder: hook installed (coordOffset=%ld latOffset=%ld)",
          (long)gVisitCoordOffset, (long)gVisitLatOffset);
}

#pragma mark - Daemon hook (locationd): status responder

static int gStatusReplyToken = -1;

static void gs_answerStatusRequest(CFNotificationCenterRef center, void *observer,
                                   CFStringRef name, const void *object,
                                   CFDictionaryRef userInfo) {
    @try {
        GSConfig *cfg = [GSConfig current];
        uint64_t state = GS_STATUS_ALIVE;
        if (cfg.enabled)              state |= GS_STATUS_ENABLED;
        if (gEncodeWithCoderOrig)     state |= GS_STATUS_CL_HOOK;
        if (gVisitEncodeOrig)         state |= GS_STATUS_VISIT_HOOK;
        if (cfg.enabled && CLLocationCoordinate2DIsValid(cfg.coordinate)) {
            uint32_t fp = gs_coord_fingerprint(cfg.coordinate.latitude, cfg.coordinate.longitude);
            state |= ((uint64_t)fp << GS_STATUS_FP_SHIFT);
        }
        if (gStatusReplyToken != -1) notify_set_state(gStatusReplyToken, state);
    } @catch (NSException *e) {
        GSLog(@"locationd: status request handler threw %@", e);
    }
    notify_post(GS_NOTIFY_STATUS_REPLY);
}

static void gs_installStatusResponder(void) {
    uint32_t r = notify_register_check(GS_NOTIFY_STATUS_REPLY, &gStatusReplyToken);
    if (r != NOTIFY_STATUS_OK) {
        gStatusReplyToken = -1;
        GSLog(@"locationd: could not register status reply (%u)", r);
    }
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
                                    NULL, gs_answerStatusRequest,
                                    CFSTR(GS_NOTIFY_STATUS_REQ),
                                    NULL, CFNotificationSuspensionBehaviorCoalesce);
}

#pragma mark - App-side fallback: shared state

static dispatch_queue_t gClientQueue = NULL;
static os_unfair_lock gClientLock = OS_UNFAIR_LOCK_INIT;
static NSMutableDictionary<NSValue *, NSValue *> *gModernOrig = nil;  // Class* -> IMP for didUpdateLocations:
static NSMutableDictionary<NSValue *, NSValue *> *gLegacyOrig = nil;  // Class* -> IMP for didUpdateToLocation:fromLocation:
static NSHashTable<CLLocationManager *> *gManagers = nil;            // every manager seen (weak)

static const void *kGSTimerKey = &kGSTimerKey;      // dispatch_source_t
static const void *kGSLastRealKey = &kGSLastRealKey; // NSNumber (CFAbsoluteTime)
static const void *kGSWantsKey = &kGSWantsKey;      // NSNumber (BOOL): startUpdatingLocation is active

static IMP gs_lookupOrig(NSMutableDictionary *map, Class cls) {
    IMP found = NULL;
    os_unfair_lock_lock(&gClientLock);
    for (Class k = cls; k; k = class_getSuperclass(k)) {
        NSValue *v = map[[NSValue valueWithPointer:(__bridge void *)k]];
        if (v) { found = (IMP)[v pointerValue]; break; }
    }
    os_unfair_lock_unlock(&gClientLock);
    return found;
}

static void gs_registerManager(CLLocationManager *m) {
    if (!m) return;
    os_unfair_lock_lock(&gClientLock);
    [gManagers addObject:m];
    os_unfair_lock_unlock(&gClientLock);
}

static void gs_noteRealForManager(CLLocationManager *m) {
    if (!m) return;
    objc_setAssociatedObject(m, kGSLastRealKey, @(CFAbsoluteTimeGetCurrent()),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static CFAbsoluteTime gs_lastReal(CLLocationManager *m) {
    NSNumber *n = objc_getAssociatedObject(m, kGSLastRealKey);
    return n ? n.doubleValue : 0.0;
}

static void gs_setWantsUpdates(CLLocationManager *m, BOOL v) {
    objc_setAssociatedObject(m, kGSWantsKey, @(v), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static BOOL gs_wantsUpdates(CLLocationManager *m) {
    NSNumber *n = objc_getAssociatedObject(m, kGSWantsKey);
    return n.boolValue;
}

#pragma mark - App-side fallback: delegate swizzles

static void gs_didUpdateLocations(id self, SEL _cmd, CLLocationManager *manager, NSArray *locations) {
    IMP orig = gs_lookupOrig(gModernOrig, object_getClass(self));
    @try {
        GSLocationFactory *factory = [GSLocationFactory shared];
        if (factory.active && [locations isKindOfClass:[NSArray class]] && locations.count) {
            gs_noteRealForManager(manager);
            NSMutableArray *out = [NSMutableArray arrayWithCapacity:locations.count];
            for (CLLocation *loc in locations) {
                if ([loc isKindOfClass:[CLLocation class]] &&
                    CLLocationCoordinate2DIsValid(loc.coordinate)) {
                    [factory noteRealLocation:loc];
                    CLLocation *fake = [factory spoofedLocationFromReal:loc];
                    [out addObject:fake ?: loc];
                } else {
                    [out addObject:loc];
                }
            }
            if (orig) {
                ((void (*)(id, SEL, CLLocationManager *, NSArray *))orig)(self, _cmd, manager, out);
                return;
            }
        }
    } @catch (NSException *e) {
        GSLog(@"app: didUpdateLocations substitution failed: %@", e);
    }
    if (orig) ((void (*)(id, SEL, CLLocationManager *, NSArray *))orig)(self, _cmd, manager, locations);
}

static void gs_didUpdateToLocation(id self, SEL _cmd, CLLocationManager *manager,
                                   CLLocation *newLoc, CLLocation *oldLoc) {
    IMP orig = gs_lookupOrig(gLegacyOrig, object_getClass(self));
    @try {
        GSLocationFactory *factory = [GSLocationFactory shared];
        if (factory.active && [newLoc isKindOfClass:[CLLocation class]] &&
            CLLocationCoordinate2DIsValid(newLoc.coordinate)) {
            gs_noteRealForManager(manager);
            [factory noteRealLocation:newLoc];
            CLLocation *fake = [factory spoofedLocationFromReal:newLoc];
            if (orig) {
                ((void (*)(id, SEL, CLLocationManager *, CLLocation *, CLLocation *))orig)
                    (self, _cmd, manager, fake ?: newLoc, oldLoc);
                return;
            }
        }
    } @catch (NSException *e) {
        GSLog(@"app: didUpdateToLocation substitution failed: %@", e);
    }
    if (orig) ((void (*)(id, SEL, CLLocationManager *, CLLocation *, CLLocation *))orig)
                  (self, _cmd, manager, newLoc, oldLoc);
}

static void gs_swizzleSelector(Class cls, SEL sel, IMP replacement, NSMutableDictionary *map) {
    if (!cls) return;
    NSValue *key = [NSValue valueWithPointer:(__bridge void *)cls];

    os_unfair_lock_lock(&gClientLock);
    BOOL already = map[key] != nil;
    os_unfair_lock_unlock(&gClientLock);
    if (already) return;

    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return;   // the delegate does not implement this callback at all
    const char *types = method_getTypeEncoding(m);
    IMP inherited = class_getMethodImplementation(cls, sel);
    IMP prev = class_replaceMethod(cls, sel, replacement, types);
    IMP orig = prev ? prev : inherited;

    os_unfair_lock_lock(&gClientLock);
    if (!map[key]) map[key] = [NSValue valueWithPointer:(void *)orig];
    os_unfair_lock_unlock(&gClientLock);
    GSLog(@"app: swizzled %s on %s", sel_getName(sel), class_getName(cls));
}

static void gs_swizzleDelegateClass(Class cls) {
    gs_swizzleSelector(cls, @selector(locationManager:didUpdateLocations:),
                       (IMP)gs_didUpdateLocations, gModernOrig);
    gs_swizzleSelector(cls, @selector(locationManager:didUpdateToLocation:fromLocation:),
                       (IMP)gs_didUpdateToLocation, gLegacyOrig);
}

#pragma mark - CheapShot Trace2 latency observer (passive)

static IMP gGameObserverOriginal = NULL;
static BOOL gGameObserverInstalled = NO;
static CFAbsoluteTime gGamePrefsChangedAt = 0;

static double gs_metresFromTarget(CLLocation *loc) {
    if (!loc || !CLLocationCoordinate2DIsValid(loc.coordinate)) return -1;
    CLLocationCoordinate2D target = [GSConfig current].coordinate;
    if (!CLLocationCoordinate2DIsValid(target)) return -1;
    CLLocation *targetLoc = [[CLLocation alloc] initWithLatitude:target.latitude
                                                       longitude:target.longitude];
    return [loc distanceFromLocation:targetLoc];
}

static id gs_objectIvarNamed(id owner, const char *name) {
    if (!owner) return nil;
    Class cls = object_getClass(owner);
    Ivar ivar = class_getInstanceVariable(cls, name);
    if (!ivar) {
        char underscored[128];
        snprintf(underscored, sizeof(underscored), "_%s", name);
        ivar = class_getInstanceVariable(cls, underscored);
    }
    if (ivar) {
        const char *type = ivar_getTypeEncoding(ivar);
        if (type && type[0] == '@') {
            id val = object_getIvar(owner, ivar);
            if (val) return val;
        }
        ptrdiff_t offset = ivar_getOffset(ivar);
        BOOL knownReference = type && type[0] == '\0' &&
            ((cls == NSClassFromString(@"Cheapshot.LocationManager") &&
              strcmp(name, "settingsManager") == 0 && offset == 8) ||
             (cls == NSClassFromString(@"Cheapshot.SettingsManager") &&
              strcmp(name, "remoteConfig") == 0 && offset == 24));
        if (knownReference && offset >= 0 &&
            (size_t)offset + sizeof(void *) <= class_getInstanceSize(cls)) {
            void *raw = NULL;
            memcpy(&raw, (const uint8_t *)(__bridge void *)owner + offset, sizeof(raw));
            if (raw && (((uintptr_t)raw & 7u) == 0)) return (__bridge id)raw;
        }
    }
    if (class_getInstanceMethod(cls, @selector(valueForKey:))) {
        @try {
            return [owner valueForKey:[NSString stringWithUTF8String:name]];
        } @catch (NSException *ignored) {}
    }
    return nil;
}

static void gs_inspectJumpChainClasses(void) {
    static BOOL ran = NO;
    if (ran) return;
    ran = YES;
    NSArray<NSString *> *names = @[
        @"Cheapshot.LocationManager", @"Cheapshot.SettingsManager",
        @"Cheapshot.RemoteConfigManager", @"Cheapshot.LocationCheckingService",
        @"Cheapshot.BigJumpsLocationsChecker"
    ];
    for (NSString *name in names) {
        Class cls = NSClassFromString(name);
        if (!cls) continue;
        unsigned int count = 0;
        Ivar *ivars = class_copyIvarList(cls, &count);
        NSLog(@"[GeoShimJumpLayout] class=%@ superclass=%s instanceBytes=%zu ivars=%u",
              name, class_getSuperclass(cls) ? class_getName(class_getSuperclass(cls)) : "nil",
              class_getInstanceSize(cls), count);
        for (unsigned int i = 0; ivars && i < count && i < 45; i++) {
            const char *type = ivar_getTypeEncoding(ivars[i]);
            NSLog(@"[GeoShimJumpLayout] %@ ivar=%s type=%s offset=%td",
                  name, ivar_getName(ivars[i]), type ? type : "?",
                  ivar_getOffset(ivars[i]));
        }
        if (ivars) free(ivars);
    }
}

static void gs_tryDisableBigJumpsCheck(id locationManager) {
    static unsigned int reportCount = 0;
    static BOOL reportedSuccess = NO;
    @try {
        gs_inspectJumpChainClasses();
        Class settingsClass = NSClassFromString(@"Cheapshot.SettingsManager");
        Class configClass = NSClassFromString(@"Cheapshot.RemoteConfigManager");
        id settings = gs_objectIvarNamed(locationManager, "settingsManager");
        id remoteConfig = gs_objectIvarNamed(settings, "remoteConfig");
        if (!settingsClass || !configClass ||
            !settings || object_getClass(settings) != settingsClass ||
            !remoteConfig || object_getClass(remoteConfig) != configClass) {
            if (reportCount++ < 2)
                NSLog(@"[GeoShimBigJumps] inaccessible chain settings=%@ remote=%@",
                      settings ? NSStringFromClass([settings class]) : @"nil",
                      remoteConfig ? NSStringFromClass([remoteConfig class]) : @"nil");
            return;
        }
        Ivar flag = class_getInstanceVariable(configClass, "shouldCheckForBigJumps");
        const char *type = flag ? ivar_getTypeEncoding(flag) : NULL;
        BOOL objcBool = type && (strcmp(type, "B") == 0 || strcmp(type, "c") == 0);
        BOOL swiftBool = flag && type && type[0] == '\0' &&
            ivar_getOffset(flag) == 88 &&
            class_getInstanceSize(configClass) >= 89;
        if (!flag || (!objcBool && !swiftBool)) {
            if (class_getInstanceMethod(configClass, @selector(valueForKey:)) &&
                class_getInstanceMethod(configClass, @selector(setValue:forKey:))) {
                @try {
                    id before = [remoteConfig valueForKey:@"shouldCheckForBigJumps"];
                    if ([before isKindOfClass:[NSNumber class]]) {
                        [remoteConfig setValue:@NO forKey:@"shouldCheckForBigJumps"];
                        id after = [remoteConfig valueForKey:@"shouldCheckForBigJumps"];
                        if ([after isKindOfClass:[NSNumber class]] && ![after boolValue]) {
                            if (!reportedSuccess || [before boolValue]) {
                                reportedSuccess = YES;
                                NSLog(@"[GeoShimBigJumps] KVC patched shouldCheckForBigJumps %d -> 0",
                                      [before boolValue]);
                            }
                            return;
                        }
                    }
                } @catch (NSException *e) {
                    if (reportCount++ < 2)
                        NSLog(@"[GeoShimBigJumps] KVC flag access failed: %@", e);
                }
            }
            if (reportCount++ < 2)
                NSLog(@"[GeoShimBigJumps] safe BOOL ivar/KVC not available (type=%s)",
                      type ? type : "missing");
            return;
        }
        uint8_t *p = (uint8_t *)(__bridge void *)remoteConfig + ivar_getOffset(flag);
        uint8_t before = *p;
        if (before != 0 && before != 1) {
            if (reportCount++ < 2)
                NSLog(@"[GeoShimBigJumps] unexpected BOOL storage value=%u", before);
            return;
        }
        *p = 0;
        if (!reportedSuccess || before != 0) {
            reportedSuccess = YES;
            NSLog(@"[GeoShimBigJumps] patched shouldCheckForBigJumps %u -> 0", before);
        }
    } @catch (NSException *e) {
        if (reportCount++ < 2)
            NSLog(@"[GeoShimBigJumps] guarded patch failed: %@", e);
    }
}

static void gs_gameLocationObserved(id self, SEL _cmd,
                                    CLLocationManager *manager, NSArray *locations) {
    gs_tryDisableBigJumpsCheck(self);
    @try {
        CLLocation *loc = [locations isKindOfClass:[NSArray class]] ? locations.lastObject : nil;
        if ([loc isKindOfClass:[CLLocation class]]) {
            static CFAbsoluteTime lastLog = 0;
            static unsigned int logs = 0;
            static CLLocation *previous = nil;
            static BOOL prevNear = NO;
            CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
            double dist = gs_metresFromTarget(loc);
            BOOL near = dist >= 0 && dist < 250.0;
            double movement = -1, elapsed = -1;

            @synchronized([GSConfig class]) {
                if (previous && CLLocationCoordinate2DIsValid(previous.coordinate)) {
                    movement = [loc distanceFromLocation:previous];
                    elapsed = [loc.timestamp timeIntervalSinceDate:previous.timestamp];
                }
                previous = loc;
            }

            if (logs < 200 && (logs < 8 || now - lastLog > 5.0 || prevNear != near)) {
                logs++;
                lastLog = now;
                prevNear = near;
                NSLog(@"[GeoShimLatency] GAME callback targetDistanceM=%.0f match=%d "
                      @"hAcc=%.1f vAcc=%.1f gpsSpeedMS=%.2f ageS=%.1f "
                      @"prevMoveM=%.0f prevElapsedS=%.1f secsAfterChange=%.1f "
                      @"preciseAuth=%ld",
                      dist, near, loc.horizontalAccuracy, loc.verticalAccuracy,
                      loc.speed, -[loc.timestamp timeIntervalSinceNow],
                      movement, elapsed,
                      gGamePrefsChangedAt > 0 ? now - gGamePrefsChangedAt : -1,
                      manager ? (long)manager.accuracyAuthorization : -1L);
            }
        }
    } @catch (NSException *e) {
        NSLog(@"[GeoShimLatency] passive callback logger exception: %@", e);
    }
    if (gGameObserverOriginal) {
        ((void (*)(id, SEL, CLLocationManager *, NSArray *))gGameObserverOriginal)
            (self, _cmd, manager, locations);
    }
}

static void gs_installGameObserver(void) {
    if (gGameObserverInstalled) return;
    Class cls = NSClassFromString(@"Cheapshot.LocationManager");
    if (!cls) cls = objc_getClass("_TtC9Cheapshot15LocationManager");
    SEL sel = @selector(locationManager:didUpdateLocations:);
    Method m = cls ? class_getInstanceMethod(cls, sel) : NULL;
    NSLog(@"[GeoShimLatency] game delegate=%p callback=%p", cls, m);
    if (!m) return;
    IMP old = class_getMethodImplementation(cls, sel);
    gGameObserverOriginal = old;  // never leave a brief window without a forward target
    IMP own = class_replaceMethod(cls, sel, (IMP)gs_gameLocationObserved,
                                  method_getTypeEncoding(m));
    if (own) gGameObserverOriginal = own;
    gGameObserverInstalled = YES;
    NSLog(@"[GeoShimLatency] passive game observer installed original=%p",
          (void *)gGameObserverOriginal);
}

static void gs_inspectGameChecks(void) {
    NSArray<NSString *> *names = @[
        @"Cheapshot.AccuracyLocationChecker",
        @"Cheapshot.RemoteConfigManager",
        @"Cheapshot.ReducedLocationAccuracyBlockerViewModel"
    ];
    for (NSString *name in names) {
        Class cls = NSClassFromString(name);
        NSLog(@"[GeoShimLatency] inspect class=%@ found=%d", name, cls != Nil);
        if (!cls) continue;
        unsigned int methodsCount = 0;
        Method *methods = class_copyMethodList(cls, &methodsCount);
        NSLog(@"[GeoShimLatency] inspect %@ objcMethods=%u", name, methodsCount);
        for (unsigned int i = 0; methods && i < methodsCount && i < 50; i++) {
            NSLog(@"[GeoShimLatency] inspect %@ method=%s",
                  name, sel_getName(method_getName(methods[i])));
        }
        if (methods) free(methods);
        unsigned int ivarsCount = 0;
        Ivar *ivars = class_copyIvarList(cls, &ivarsCount);
        NSLog(@"[GeoShimLatency] inspect %@ ivars=%u", name, ivarsCount);
        for (unsigned int i = 0; ivars && i < ivarsCount && i < 50; i++) {
            NSLog(@"[GeoShimLatency] inspect %@ ivar=%s",
                  name, ivar_getName(ivars[i]));
        }
        if (ivars) free(ivars);
    }
}

#pragma mark - App-side fallback: synthetic update timer

static void gs_deliverSynthetic(CLLocationManager *manager) {
    GSLocationFactory *factory = [GSLocationFactory shared];
    if (!factory.active) return;
    GSConfig *cfg = [GSConfig current];
    if (!cfg.synthesizeUpdates) return;

    double interval = cfg.updateInterval > 0 ? cfg.updateInterval : 1.0;
    if (CFAbsoluteTimeGetCurrent() - gs_lastReal(manager) < 1.5 * interval) return;

    CLLocation *fake = [factory spoofedLocationFromReal:nil];
    if (!fake || !CLLocationCoordinate2DIsValid(fake.coordinate)) return;

    id delegate = manager.delegate;
    if (!delegate) return;
    NSArray *locs = @[fake];

    dispatch_async(dispatch_get_main_queue(), ^{
        @try {
            Class dc = object_getClass(delegate);
            IMP orig = gs_lookupOrig(gModernOrig, dc);
            if (orig && [delegate respondsToSelector:@selector(locationManager:didUpdateLocations:)]) {
                ((void (*)(id, SEL, CLLocationManager *, NSArray *))orig)
                    (delegate, @selector(locationManager:didUpdateLocations:), manager, locs);
                return;
            }
            IMP lorig = gs_lookupOrig(gLegacyOrig, dc);
            if (lorig && [delegate respondsToSelector:@selector(locationManager:didUpdateToLocation:fromLocation:)]) {
                ((void (*)(id, SEL, CLLocationManager *, CLLocation *, CLLocation *))lorig)
                    (delegate, @selector(locationManager:didUpdateToLocation:fromLocation:), manager, fake, fake);
            }
        } @catch (NSException *e) {
            GSLog(@"app: synthetic delivery failed: %@", e);
        }
    });
}

static void gs_startTimer(CLLocationManager *manager) {
    GSConfig *cfg = [GSConfig current];
    if (!cfg.synthesizeUpdates) return;
    if (objc_getAssociatedObject(manager, kGSTimerKey)) return;   // already running

    dispatch_source_t t = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, gClientQueue);
    if (!t) return;
    double interval = cfg.updateInterval > 0 ? cfg.updateInterval : 1.0;
    dispatch_source_set_timer(t,
                              dispatch_time(DISPATCH_TIME_NOW, (int64_t)(interval * NSEC_PER_SEC)),
                              (uint64_t)(interval * NSEC_PER_SEC),
                              (uint64_t)(0.1 * NSEC_PER_SEC));
    __weak CLLocationManager *weakManager = manager;
    dispatch_source_set_event_handler(t, ^{
        @autoreleasepool {
            CLLocationManager *strong = weakManager;
            if (strong) gs_deliverSynthetic(strong);
        }
    });
    objc_setAssociatedObject(manager, kGSTimerKey, t, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    dispatch_resume(t);
}

static void gs_stopTimer(CLLocationManager *manager) {
    dispatch_source_t t = objc_getAssociatedObject(manager, kGSTimerKey);
    if (t) {
        dispatch_source_cancel(t);
        objc_setAssociatedObject(manager, kGSTimerKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static void gs_reconcileManagers(void) {
    BOOL active = [GSLocationFactory shared].active;
    NSArray<CLLocationManager *> *snapshot;
    os_unfair_lock_lock(&gClientLock);
    snapshot = gManagers.allObjects;
    os_unfair_lock_unlock(&gClientLock);
    for (CLLocationManager *m in snapshot) {
        if (active && gs_wantsUpdates(m)) gs_startTimer(m);
        else gs_stopTimer(m);
    }
}

#pragma mark - App-side fallback: CLLocationManager hooks

%group GSClientHooks

%hook CLLocationManager

- (void)setDelegate:(id<CLLocationManagerDelegate>)delegate {
    %orig(delegate);
    @try {
        gs_registerManager(self);
        if (delegate) gs_swizzleDelegateClass(object_getClass(delegate));
    } @catch (NSException *e) {
        GSLog(@"app: setDelegate hook failed: %@", e);
    }
}

- (CLLocation *)location {
    CLLocation *real = %orig;
    @try {
        GSLocationFactory *factory = [GSLocationFactory shared];
        if (!factory.active) return real;
        if (real) [factory noteRealLocation:real];
        CLLocation *fake = [factory spoofedLocationFromReal:real];
        if ([NSBundle.mainBundle.bundleIdentifier isEqualToString:@"co.cheapshot.new"]) {
            static unsigned int polled = 0;
            if (__sync_fetch_and_add(&polled, 1) < 35) {
                NSLog(@"[GeoShimLatency] GAME polled location targetDistanceM=%.0f "
                      @"realH=%.1f sentH=%.1f",
                      gs_metresFromTarget(fake ?: real),
                      real ? real.horizontalAccuracy : -1.0,
                      fake ? fake.horizontalAccuracy : -1.0);
            }
        }
        return fake ?: real;
    } @catch (NSException *e) {
        GSLog(@"app: -location hook failed: %@", e);
        return real;
    }
}

- (void)startUpdatingLocation {
    %orig;
    @try {
        gs_registerManager(self);
        gs_setWantsUpdates(self, YES);
        if ([GSLocationFactory shared].active) gs_startTimer(self);
    } @catch (NSException *e) {
        GSLog(@"app: startUpdatingLocation hook failed: %@", e);
    }
}

- (void)stopUpdatingLocation {
    %orig;
    @try {
        gs_setWantsUpdates(self, NO);
        gs_stopTimer(self);
    } @catch (NSException *e) {
        GSLog(@"app: stopUpdatingLocation hook failed: %@", e);
    }
}

- (void)requestLocation {
    %orig;
    @try {
        gs_registerManager(self);
        if ([GSLocationFactory shared].active) {
            double interval = [GSConfig current].updateInterval;
            CLLocationManager *manager = self;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                         (int64_t)((interval > 0 ? interval : 1.0) * NSEC_PER_SEC)),
                           gClientQueue, ^{ gs_deliverSynthetic(manager); });
        }
    } @catch (NSException *e) {
        GSLog(@"app: requestLocation hook failed: %@", e);
    }
}

%end   // %hook CLLocationManager

%end   // %group GSClientHooks

#pragma mark - Diagnostic: passive normal-exit trace

static void gs_diagNormalExit(void) {
    @autoreleasepool {
        NSArray<NSString *> *frames = [NSThread callStackSymbols];
        NSLog(@"[GeoShimExitTrace] atexit pid=%d thread=%@ stack:\n%@",
              (int)getpid(), [NSThread isMainThread] ? @"main" : @"background",
              [frames componentsJoinedByString:@"\n"]);
    }
}

#pragma mark - Preferences reload

static int gDaemonPrevEnabled = -1;
static double gDaemonPrevLat = 1e9, gDaemonPrevLon = 1e9;

static void gs_restartLocationdIfCoordinateChanged(void) {
    GSConfig *c = [GSConfig current];
    int previousEnabled = gDaemonPrevEnabled;
    BOOL changed = (gDaemonPrevEnabled != (int)c.enabled) ||
                   (c.enabled && CLLocationCoordinate2DIsValid(c.coordinate) &&
                    (gDaemonPrevLat != c.coordinate.latitude ||
                     gDaemonPrevLon != c.coordinate.longitude));
    gDaemonPrevEnabled = (int)c.enabled;
    gDaemonPrevLat = c.coordinate.latitude;
    gDaemonPrevLon = c.coordinate.longitude;
    if (!changed) return;
    if (c.enabled && c.continuousMode && previousEnabled == 1) {
        GSLog(@"[GeoShimLive] coordinate reloaded without locationd restart");
        return;
    }

    GSLog(@"locationd: config changed - SIGKILL self now (launchd relaunches with the new fix)");
    kill(getpid(), SIGKILL);
}

static void gs_prefsChanged(CFNotificationCenterRef center, void *observer,
                            CFStringRef name, const void *object,
                            CFDictionaryRef userInfo) {
    @try {
        [GSConfig reload];
        if (!gs_isLocationd() &&
            [NSBundle.mainBundle.bundleIdentifier isEqualToString:@"co.cheapshot.new"]) {
            gGamePrefsChangedAt = CFAbsoluteTimeGetCurrent();
            NSLog(@"[GeoShimLatency] GAME preference update enabled=%d generation=%llu",
                  [GSConfig current].enabled,
                  (unsigned long long)[GSConfig current].generation);
        }
        gs_reconcileManagers();
        if (gs_isLocationd()) gs_restartLocationdIfCoordinateChanged();
    } @catch (NSException *e) {
        GSLog(@"prefs: reload threw %@", e);
    }
}

#pragma mark - Constructor

%ctor {
    @autoreleasepool {
        BOOL isDaemon = gs_isLocationd();

        if (!isDaemon && NSBundle.mainBundle.bundleIdentifier.length == 0) return;

        if (!isDaemon &&
            [NSBundle.mainBundle.bundleIdentifier isEqualToString:@"co.cheapshot.new"]) {
            int rc = atexit(gs_diagNormalExit);
            NSLog(@"[GeoShimExitTrace] armed pid=%d registration=%d", (int)getpid(), rc);
        }

        if (!isDaemon &&
            [NSBundle.mainBundle.bundleIdentifier isEqualToString:@"co.cheapshot.new"]) {
            gs_installCheapshotISSHooks();
        }

        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
                                        NULL, gs_prefsChanged,
                                        CFSTR(GS_NOTIFY_NAME),
                                        NULL, CFNotificationSuspensionBehaviorCoalesce);

        if (isDaemon) {
            gs_installDaemonHook();
            gs_installVisitHook();
            gs_installStatusResponder();

            GSConfig *config = [GSConfig current];
            gDaemonPrevEnabled = (int)config.enabled;
            gDaemonPrevLat = config.coordinate.latitude;
            gDaemonPrevLon = config.coordinate.longitude;
            GSLog(@"loaded in locationd (enabled=%d srcinfo=%ld strategy=%@)",
                  config.enabled, (long)config.sourceInfoMode,
                  [[GSLocationFactory shared] sourceInfoStrategyDescription]);
            return;
        }

        int sandy = libSandy_applyProfile("GeoShim");
        GSLog(@"app: libSandy_applyProfile(GeoShim) = %d in %@",
              sandy, NSProcessInfo.processInfo.processName);

        GSConfig *config = [GSConfig current];
        NSString *bundleID = NSBundle.mainBundle.bundleIdentifier;
        if (![config appFallbackEnabledForBundle:bundleID]) {
            GSLog(@"app fallback excluded for %@ (master=%d, %lu app(s) excluded)",
                  bundleID, config.appFallback, (unsigned long)config.disabledBundles.count);
            return;
        }

        gClientQueue = dispatch_queue_create("xyz.regulad.geoshim.client", DISPATCH_QUEUE_SERIAL);
        gModernOrig = [NSMutableDictionary dictionary];
        gLegacyOrig = [NSMutableDictionary dictionary];
        gManagers = [NSHashTable weakObjectsHashTable];

        %init(GSClientHooks);
        if ([bundleID isEqualToString:@"co.cheapshot.new"]) {
            gs_installGameObserver();
            gs_inspectGameChecks();
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                               gs_installGameObserver();
                           });
        }
        GSLog(@"app fallback installed for %@ (enabled=%d)", bundleID, config.enabled);
    }
}
