#import <Foundation/Foundation.h>
#import <CoreGraphics/CGGeometry.h>
#import <IOSurface/IOSurfaceRef.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^SimulatorDisplayFrame)(IOSurfaceRef surface);

@interface SimulatorDisplayCapture : NSObject

+ (nullable instancetype)openWithDeveloperDirectory:(NSString *)developerDirectory
                                   deviceIdentifier:(NSUUID *)identifier
                                              frame:(SimulatorDisplayFrame)frame
                                              error:(NSError **)error
    NS_SWIFT_NAME(open(developerDirectory:deviceIdentifier:frame:));

- (void)close;

@end

@interface SimulatorTouch : NSObject
@property (nonatomic, readonly) CGSize pointSize;
+ (nullable instancetype)openWithDeveloperDirectory:(NSString *)directory
                                  deviceIdentifier:(NSUUID *)identifier
                                             error:(NSError **)error
    NS_SWIFT_NAME(open(developerDirectory:deviceIdentifier:));
- (BOOL)pressLockButtonWithError:(NSError **)error;
- (BOOL)pressHomeButtonWithError:(NSError **)error;
- (BOOL)sendPoint:(CGPoint)point size:(CGSize)size lifted:(BOOL)lifted error:(NSError **)error;
@end

NS_ASSUME_NONNULL_END
