@import XCTest;
@import XCUIAutomation;
#import <objc/message.h>

@interface DevicesSimulatorRunner : XCTestCase
@end

@implementation DevicesSimulatorRunner

static NSDictionary *failure(NSString *error) {
    return @{@"error": error};
}

static NSArray<XCUIApplication *> *foregroundApplications(void) {
    // XCTest exposes XCUISystem publicly, but its list of foreground applications
    // is private. It lets us inspect apps launched outside the test session.
    XCUISystem *system = XCUIDevice.sharedDevice.system;
    SEL selector = NSSelectorFromString(@"activeForegroundApplications");
    if (![system respondsToSelector:selector]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(system, selector);
}

static BOOL isSpringBoard(XCUIApplication *application) {
    SEL selector = NSSelectorFromString(@"bundleID");
    if (![application respondsToSelector:selector]) return NO;
    NSString *bundleID = ((id (*)(id, SEL))objc_msgSend)(application, selector);
    return [bundleID isEqualToString:@"com.apple.springboard"];
}

static NSDictionary *encodeElement(id<XCUIElementSnapshot> element) {
    NSMutableArray *children = [NSMutableArray arrayWithCapacity:element.children.count];
    for (id<XCUIElementSnapshot> child in element.children) {
        [children addObject:encodeElement(child)];
    }
    CGRect frame = element.frame;
    if (CGRectIsNull(frame) || CGRectIsInfinite(frame)) frame = CGRectZero;
    return @{
        @"AXLabel": element.label ?: @"",
        @"AXUniqueId": element.identifier ?: @"",
        @"frame": @{@"x": @(frame.origin.x), @"y": @(frame.origin.y),
                    @"width": @(frame.size.width), @"height": @(frame.size.height)},
        @"children": children
    };
}

static XCUICoordinate *point(XCUIApplication *application, NSArray<NSNumber *> *points, NSUInteger offset) {
    CGRect frame = application.frame;
    return [[application coordinateWithNormalizedOffset:CGVectorMake(0, 0)]
        coordinateWithOffset:CGVectorMake(points[offset].doubleValue - frame.origin.x,
                                          points[offset + 1].doubleValue - frame.origin.y)];
}

static BOOL containsMirroredTitle(XCUIElement *button, XCUIElement *title) {
    NSPredicate *sameLabel = [NSPredicate predicateWithFormat:@"label == %@", title.label];
    XCUIElementQuery *titles = [[button descendantsMatchingType:XCUIElementTypeStaticText] matchingPredicate:sameLabel];
    for (XCUIElement *candidate in titles.allElementsBoundByIndex) {
        if (CGRectEqualToRect(candidate.frame, title.frame)) return YES;
    }
    return NO;
}

static NSDictionary *perform(NSDictionary *request) {
    NSString *command = request[@"command"];
    if ([command isEqualToString:@"home"]) {
        [XCUIDevice.sharedDevice pressButton:XCUIDeviceButtonHome];
        // The accessibility foreground changes after the Home button event completes.
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:4];
        while ([deadline timeIntervalSinceNow] > 0) {
            if (isSpringBoard(foregroundApplications().firstObject)) return @{};
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
        }
        return failure(@"The simulator Home screen did not become active.");
    }

    NSArray<XCUIApplication *> *applications = foregroundApplications();
    XCUIApplication *application = applications.firstObject;
    if (!application) return failure(@"XCTest could not find a foreground simulator application.");
    if ([command isEqualToString:@"describe"]) {
        id<XCUIElementSnapshot> snapshot = [application snapshotWithError:NULL];
        if (!snapshot) return failure(@"XCTest could not read the simulator UI tree.");
        return @{@"tree": @[encodeElement(snapshot)]};
    }

    if ([command isEqualToString:@"preview"]) {
        NSArray<NSNumber *> *points = request[@"points"];
        XCUICoordinate *start = [application coordinateWithNormalizedOffset:CGVectorMake(points[0].doubleValue, points[1].doubleValue)];
        double duration = points[4].doubleValue;
        if ([points[0] isEqual:points[2]] && [points[1] isEqual:points[3]]) {
            if (duration < 0.45) [start tap];
            else [start pressForDuration:duration];
        } else {
            XCUICoordinate *end = [application coordinateWithNormalizedOffset:CGVectorMake(points[2].doubleValue, points[3].doubleValue)];
            [start pressForDuration:0.01 thenDragToCoordinate:end withVelocity:XCUIGestureVelocityDefault thenHoldForDuration:0];
        }
        return @{};
    }

    if ([command isEqualToString:@"tap"] || [command isEqualToString:@"swipe"]) {
        NSArray<NSNumber *> *points = request[@"points"];
        XCUICoordinate *start = point(application, points, 0);
        if ([command isEqualToString:@"tap"]) {
            [start tap];
        } else {
            [start pressForDuration:0.01 thenDragToCoordinate:point(application, points, 2)
                          withVelocity:XCUIGestureVelocityDefault thenHoldForDuration:0];
        }
        return @{};
    }

    XCUIElementQuery *descendants = [application descendantsMatchingType:XCUIElementTypeAny];
    NSString *value = request[@"value"];
    if ([command isEqualToString:@"type"]) {
        SEL selector = NSSelectorFromString(@"hasKeyboardFocus");
        NSArray<XCUIElementQuery *> *editable = @[application.textFields, application.secureTextFields, application.textViews];
        for (XCUIElementQuery *query in editable) {
            for (XCUIElement *field in query.allElementsBoundByIndex) {
                if ([field respondsToSelector:selector] && ((BOOL (*)(id, SEL))objc_msgSend)(field, selector)) {
                    [field typeText:value];
                    return @{};
                }
            }
        }
        return failure(@"Focus a text field on the simulator before typing.");
    }

    NSString *attribute = [command isEqualToString:@"tapLabel"] ? @"label" : @"identifier";
    XCUIElementQuery *query = [descendants matchingPredicate:[NSPredicate predicateWithFormat:@"%K == %@", attribute, value]];
    NSMutableArray<XCUIElement *> *matches = [NSMutableArray array];
    for (XCUIElement *element in query.allElementsBoundByIndex) {
        if (element.hittable && element.enabled) [matches addObject:element];
    }
    if ([command isEqualToString:@"tapLabel"] && matches.count > 1) {
        // UIKit buttons can expose their title as a second hittable child.
        NSArray<XCUIElement *> *candidates = matches.copy;
        for (XCUIElement *title in candidates) {
            if (title.elementType != XCUIElementTypeStaticText) continue;
            for (XCUIElement *button in candidates) {
                if (button.elementType == XCUIElementTypeButton && containsMirroredTitle(button, title)) {
                    [matches removeObjectIdenticalTo:title];
                    break;
                }
            }
        }
    }
    if (matches.count > 1) return failure(@"More than one hittable simulator element matched.");
    XCUIElement *match = matches.firstObject;
    if (!match) return failure(@"No hittable simulator element matched.");
    [match tap];
    return @{};
}

- (void)testCommands {
    self.continueAfterFailure = NO;
    NSString *path = NSProcessInfo.processInfo.environment[@"DEVICES_SIMULATOR_MAILBOX"];
    XCTAssertNotNil(path);
    NSURL *mailbox = [NSURL fileURLWithPath:path isDirectory:YES];
    NSURL *ready = [mailbox URLByAppendingPathComponent:@"ready"];
    NSURL *next = [mailbox URLByAppendingPathComponent:@"next"];
    NSURL *stop = [mailbox URLByAppendingPathComponent:@"stop"];
    NSFileManager *files = NSFileManager.defaultManager;
    NSDate *lastCommand = NSDate.date;
    XCTAssertTrue([NSData.data writeToURL:ready options:NSDataWritingAtomic error:NULL]);
    while ([lastCommand timeIntervalSinceNow] > -45 &&
           ![files fileExistsAtPath:stop.path] && [files fileExistsAtPath:ready.path]) {
        NSString *identifier = [NSString stringWithContentsOfURL:next encoding:NSUTF8StringEncoding error:NULL];
        if (!identifier) {
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
            continue;
        }
        [files removeItemAtURL:next error:NULL];
        NSUUID *commandID = [[NSUUID alloc] initWithUUIDString:identifier];
        if (!commandID) continue;
        NSURL *requests = [mailbox URLByAppendingPathComponent:@"requests" isDirectory:YES];
        NSURL *directory = [requests URLByAppendingPathComponent:commandID.UUIDString isDirectory:YES];
        NSURL *requestFile = [directory URLByAppendingPathComponent:@"request.json"];
        NSData *data = [NSData dataWithContentsOfURL:requestFile];
        [files removeItemAtURL:requestFile error:NULL];
        if (!data || [files fileExistsAtPath:stop.path]) continue;
        NSDictionary *request = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
        NSDictionary *response = request ? perform(request) : failure(@"Invalid simulator automation request.");
        NSData *output = [NSJSONSerialization dataWithJSONObject:response options:0 error:NULL];
        lastCommand = NSDate.date;
        [NSData.data writeToURL:ready options:NSDataWritingAtomic error:NULL];
        [output writeToURL:[directory URLByAppendingPathComponent:@"response.json"] options:NSDataWritingAtomic error:NULL];
    }
    [files removeItemAtURL:ready error:NULL];
}
@end
