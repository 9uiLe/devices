#import "SimulatorDisplay.h"
#import <dlfcn.h>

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
- (id)deviceType;
- (CGSize)mainScreenSize;
- (float)mainScreenScale;
- (id)initWithDevice:(id)device error:(NSError **)error;
- (void)sendWithMessage:(void *)message freeWhenDone:(BOOL)freeWhenDone
        completionQueue:(dispatch_queue_t)queue completion:(void (^)(NSError *))completion;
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

+ (id)deviceWithDeveloperDirectory:(NSString *)developerDirectory identifier:(NSUUID *)identifier error:(NSError **)error
{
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
        if ([[device UDID] isEqual:identifier]) { return device; }
    }
    return [self failedWithMessage:@"Simulator not found." error:error];
}

+ (instancetype)openWithDeveloperDirectory:(NSString *)developerDirectory
                         deviceIdentifier:(NSUUID *)identifier
                                    frame:(SimulatorDisplayFrame)frame
                                    error:(NSError **)error
{
    @try {
        id device = [self deviceWithDeveloperDirectory:developerDirectory identifier:identifier error:error];
        if (!device) { return nil; }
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
            dispatch_async(queue, ^{
                if (currentSurface) { frame((__bridge IOSurfaceRef)currentSurface); }
            });
            return capture;
        }
        return [self failedWithMessage:@"No compatible simulator display was found." error:error];
    } @catch (NSException *exception) {
        return [self failedWithMessage:exception.reason ?: @"Cannot open the simulator display." error:error];
    }
}

+ (id)failedWithMessage:(NSString *)message error:(NSError **)error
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

// SimulatorKit takes a point in the supplied display bounds and encodes the touch itself.
typedef void *(*MouseMessage)(const CGPoint *, const CGPoint *, NSInteger, NSInteger, NSInteger, CGSize);

@implementation SimulatorTouch {
    id _client;
    MouseMessage _message;
}

+ (instancetype)openWithDeveloperDirectory:(NSString *)directory deviceIdentifier:(NSUUID *)identifier
                                    error:(NSError **)error
{
    @try {
        id device = [SimulatorDisplayCapture deviceWithDeveloperDirectory:directory identifier:identifier error:error];
        if (!device) { return nil; }
        NSString *kit = [[directory stringByDeletingLastPathComponent]
                         stringByAppendingPathComponent:@"SharedFrameworks/SimulatorKit.framework"];
        NSBundle *bundle = [NSBundle bundleWithPath:kit];
        if (!bundle) {
            return [SimulatorDisplayCapture failedWithMessage:@"SimulatorKit is missing from the selected Xcode." error:error];
        }
        if (![bundle loadAndReturnError:error]) { return nil; }
        Class clientClass = NSClassFromString(@"SimulatorKit.SimDeviceLegacyHIDClient");
        MouseMessage message = dlsym(RTLD_DEFAULT, "IndigoHIDMessageForMouseNSEvent");
        if (!message || ![clientClass instancesRespondToSelector:@selector(initWithDevice:error:)] ||
            ![clientClass instancesRespondToSelector:@selector(sendWithMessage:freeWhenDone:completionQueue:completion:)]) {
            return [SimulatorDisplayCapture failedWithMessage:@"Simulator touch input is unavailable." error:error];
        }
        SimulatorTouch *touch = [SimulatorTouch new];
        id type = [device deviceType];
        if ([type respondsToSelector:@selector(mainScreenSize)] && [type respondsToSelector:@selector(mainScreenScale)]) {
            CGSize pixels = [type mainScreenSize];
            float scale = [type mainScreenScale];
            if (scale > 0) { touch->_pointSize = CGSizeMake(pixels.width / scale, pixels.height / scale); }
        }
        touch->_message = message;
        touch->_client = [[clientClass alloc] initWithDevice:device error:error];
        return touch->_client ? touch : nil;
    } @catch (NSException *exception) {
        return [SimulatorDisplayCapture failedWithMessage:exception.reason ?: @"Cannot open simulator input." error:error];
    }
}

- (BOOL)sendPoint:(CGPoint)point size:(CGSize)size lifted:(BOOL)lifted error:(NSError **)error
{
    @try {
        // A held contact uses repeated left-button downs until the final up.
        return [self sendMessage:_message(&point, NULL, 0x32, lifted ? 2 : 1, 0, size) error:error];
    } @catch (NSException *exception) {
        [SimulatorDisplayCapture failedWithMessage:exception.reason ?: @"Simulator touch failed." error:error];
        return NO;
    }
}

- (BOOL)pressLockButtonWithError:(NSError **)error
{
    return [self pressButton:1 error:error];
}

- (BOOL)pressHomeButtonWithError:(NSError **)error
{
    return [self pressButton:0 error:error];
}

- (BOOL)pressButton:(int)code error:(NSError **)error
{
    @try {
        void *(*button)(int, int, int) = dlsym(RTLD_DEFAULT, "IndigoHIDMessageForButton");
        if (!button) {
            [SimulatorDisplayCapture failedWithMessage:@"Simulator button input is unavailable." error:error];
            return NO;
        }
        BOOL pressed = [self sendMessage:button(code, 1, 0x33) error:error];
        [NSThread sleepForTimeInterval:0.08];
        BOOL released = [self sendMessage:button(code, 2, 0x33) error:pressed ? error : NULL];
        return pressed && released;
    } @catch (NSException *exception) {
        [SimulatorDisplayCapture failedWithMessage:exception.reason ?: @"Simulator button input failed." error:error];
        return NO;
    }
}

- (BOOL)sendMessage:(void *)message error:(NSError **)error
{
    if (!message) { return NO; }
    dispatch_semaphore_t sent = dispatch_semaphore_create(0);
    __block NSError *failure;
    [_client sendWithMessage:message freeWhenDone:YES
             completionQueue:dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0)
                  completion:^(NSError *result) {
        failure = result;
        dispatch_semaphore_signal(sent);
    }];
    if (dispatch_semaphore_wait(sent, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC))) {
        [SimulatorDisplayCapture failedWithMessage:@"Simulator touch timed out." error:error];
        return NO;
    }
    if (failure && error) { *error = failure; }
    return failure == nil;
}
@end
