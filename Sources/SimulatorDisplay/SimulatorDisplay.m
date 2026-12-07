#import "SimulatorDisplay.h"

@protocol SimulatorDisplayDescriptor <NSObject>
- (id)state;
@end

@protocol SimulatorDisplayPort <NSObject>
- (NSObject<SimulatorDisplayDescriptor> *)descriptor;
@end

@interface NSObject (SimulatorDisplaySelectors)
+ (id)sharedServiceContextForDeveloperDir:(NSString *)directory error:(NSError **)error;
- (id)defaultDeviceSetWithError:(NSError **)error;
- (NSArray *)devices;
- (NSUUID *)UDID;
- (id)io;
- (NSArray *)ioPorts;
- (int)displayClass;
- (id)framebufferSurface;
- (void)registerScreenCallbacksWithUUID:(NSUUID *)token
                         callbackQueue:(dispatch_queue_t)queue
                         frameCallback:(void (^)(void))frame
               surfacesChangedCallback:(void (^)(id, id))surfaces
             propertiesChangedCallback:(void (^)(id))properties;
- (void)unregisterScreenCallbacksWithUUID:(NSUUID *)token;
@end

@implementation SimulatorDisplayCapture {
    id _descriptor;
    NSUUID *_token;
}

+ (instancetype)openWithDeveloperDirectory:(NSString *)developerDirectory
                         deviceIdentifier:(NSUUID *)identifier
                                    frame:(SimulatorDisplayFrame)frame
                                    error:(NSError **)error
{
    @try {
        NSBundle *bundle = [NSBundle bundleWithPath:@"/Library/Developer/PrivateFrameworks/CoreSimulator.framework"];
        if (![bundle loadAndReturnError:error]) {
            if (bundle && error && *error) { return nil; }
            return [self failedWithMessage:@"CoreSimulator is unavailable." error:error];
        }

        Class service = NSClassFromString(@"SimServiceContext");
        id context = [service sharedServiceContextForDeveloperDir:developerDirectory error:error];
        if (!context) { return [self failedWithMessage:@"Cannot connect to CoreSimulator." error:error]; }
        id deviceSet = [context defaultDeviceSetWithError:error];
        if (!deviceSet) { return [self failedWithMessage:@"Cannot open the default simulator set." error:error]; }

        for (id device in [deviceSet devices]) {
            if (![[device UDID] isEqual:identifier]) { continue; }
            for (id<SimulatorDisplayPort> port in [[device io] ioPorts]) {
                NSObject<SimulatorDisplayDescriptor> *candidate = [port descriptor];
                if (![candidate respondsToSelector:@selector(registerScreenCallbacksWithUUID:callbackQueue:frameCallback:surfacesChangedCallback:propertiesChangedCallback:)]) { continue; }
                id state = [candidate state];
                if (![state respondsToSelector:@selector(displayClass)] || [state displayClass] != 0) { continue; }

                SimulatorDisplayCapture *capture = [SimulatorDisplayCapture new];
                capture->_descriptor = candidate;
                capture->_token = [NSUUID UUID];
                dispatch_queue_attr_t attributes = dispatch_queue_attr_make_with_qos_class(
                    DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0);
                dispatch_queue_t queue = dispatch_queue_create("local.devices.simulator.display", attributes);
                __block id currentSurface = [candidate framebufferSurface];

                [candidate registerScreenCallbacksWithUUID:capture->_token callbackQueue:queue frameCallback:^{
                    if (currentSurface) { frame((__bridge IOSurfaceRef)currentSurface); }
                } surfacesChangedCallback:^(id surface, id masked) {
                    currentSurface = surface;
                    if (currentSurface) { frame((__bridge IOSurfaceRef)currentSurface); }
                } propertiesChangedCallback:^(id properties) {}];
                return capture;
            }
            break;
        }
        return [self failedWithMessage:@"No compatible simulator display was found." error:error];
    } @catch (NSException *exception) {
        return [self failedWithMessage:exception.reason ?: @"Cannot open the simulator display." error:error];
    }
}

+ (instancetype)failedWithMessage:(NSString *)message error:(NSError **)error
{
    if (error) {
        *error = [NSError errorWithDomain:@"Devices.SimulatorDisplay" code:1
                                userInfo:@{NSLocalizedDescriptionKey: message}];
    }
    return nil;
}

- (void)close
{
    id descriptor = _descriptor;
    _descriptor = nil;
    if (!descriptor) { return; }
    @try {
        [descriptor unregisterScreenCallbacksWithUUID:_token];
    } @catch (NSException *exception) {
        NSLog(@"Devices could not unregister the simulator display: %@", exception.reason);
    }
}

- (void)dealloc
{
    [self close];
#if !__has_feature(objc_arc)
    [super dealloc];
#endif
}

@end
