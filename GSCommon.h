#import <Foundation/Foundation.h>
#import <math.h>
#import <stdint.h>

#import <roothide.h>

#ifndef GS_IDENTIFIER
#define GS_IDENTIFIER @"xyz.regulad.geoshim"
#endif

#define GS_PREFS_PATH   jbroot(@"/var/mobile/Library/Preferences/xyz.regulad.geoshim.plist")

#define GS_NOTIFY_NAME "xyz.regulad.geoshim/prefsChanged"

#define GS_NOTIFY_STATUS_REQ   "xyz.regulad.geoshim/statusRequest"
#define GS_NOTIFY_STATUS_REPLY "xyz.regulad.geoshim/statusReply"

#define GS_STATUS_ALIVE      (1ULL << 0)   // the daemon hook is loaded and answering
#define GS_STATUS_ENABLED    (1ULL << 1)   // config.enabled as the daemon sees it
#define GS_STATUS_CL_HOOK    (1ULL << 2)   // CLLocation encodeWithCoder: hook installed
#define GS_STATUS_VISIT_HOOK (1ULL << 3)   // CLVisit encodeWithCoder: hook installed
#define GS_STATUS_FP_SHIFT   16
#define GS_STATUS_FP_MASK    0xFFFFFFFFULL

static inline uint32_t gs_coord_fingerprint(double lat, double lon) {
    int32_t qlat = (int32_t)llround(lat * 100000.0);
    int32_t qlon = (int32_t)llround(lon * 100000.0);
    uint64_t v = ((uint64_t)(uint32_t)qlat << 32) | (uint32_t)(uint32_t)qlon;
    uint64_t h = 1469598103934665603ULL;          // FNV-1a 64-bit
    for (int i = 0; i < 8; i++) {
        h ^= (v >> (i * 8)) & 0xffULL;
        h *= 1099511628211ULL;
    }
    return (uint32_t)(h ^ (h >> 32));
}

#ifdef GEOSHIM_DEBUG
#define GSLog(fmt, ...) NSLog(@"[GeoShim] " fmt, ##__VA_ARGS__)
#define GEOSHIM_DEBUG_BUILD 1
#else
#define GSLog(fmt, ...) do { if (0) NSLog(@"[GeoShim] " fmt, ##__VA_ARGS__); } while (0)
#define GEOSHIM_DEBUG_BUILD 0
#endif
