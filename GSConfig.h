#import <Foundation/Foundation.h>
#import <CoreLocation/CoreLocation.h>

typedef NS_ENUM(NSInteger, GSSourceInfoMode) {
    GSSourceInfoModeNil = 0,
    GSSourceInfoModeClean,
    GSSourceInfoModePassthrough,
};

@interface GSConfig : NSObject

@property (nonatomic, readonly) BOOL enabled;
@property (nonatomic, readonly) BOOL continuousMode;
@property (nonatomic, readonly) double motionSpeedMps;
@property (nonatomic, readonly) double motionCourseDeg;

@property (nonatomic, readonly) BOOL appFallback;

@property (nonatomic, readonly, copy) NSArray<NSString *> *disabledBundles;

@property (nonatomic, readonly) CLLocationCoordinate2D coordinate;
@property (nonatomic, readonly) CLLocationDistance altitude;
@property (nonatomic, readonly) GSSourceInfoMode sourceInfoMode;
@property (nonatomic, readonly) double jitterMetres;
@property (nonatomic, readonly) NSTimeInterval updateInterval;

@property (nonatomic, readonly) BOOL synthesizeUpdates;

@property (nonatomic, readonly) BOOL logRealFixes;

@property (nonatomic, readonly) uint64_t generation;

- (BOOL)appFallbackEnabledForBundle:(NSString *)bundleIdentifier;

+ (instancetype)current;

+ (void)reload;

@end
