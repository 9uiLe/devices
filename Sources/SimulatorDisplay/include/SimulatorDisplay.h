#import <Foundation/Foundation.h>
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

NS_ASSUME_NONNULL_END
