#import <Foundation/Foundation.h>
#import <CoreLocation/CoreLocation.h>

@interface GSLocationFactory : NSObject

+ (instancetype)shared;

- (BOOL)active;

- (CLLocation *)spoofedLocationFromReal:(CLLocation *)real;

- (void)noteRealLocation:(CLLocation *)real;

- (NSString *)sourceInfoStrategyDescription;

@end
