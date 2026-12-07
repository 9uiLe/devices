#import <UIKit/UIKit.h>

@interface AnimationApp : UIResponder <UIApplicationDelegate>
@end

@implementation AnimationApp
@end

@interface AnimationScene : UIResponder <UIWindowSceneDelegate>
@property(nonatomic) UIWindow *window;
@property(nonatomic) UIView *marker;
@end

@implementation AnimationScene

- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session
    options:(UISceneConnectionOptions *)connectionOptions
{
    self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
    UIViewController *controller = [UIViewController new];
    self.window.rootViewController = controller;
    controller.view.backgroundColor = UIColor.blackColor;
    self.marker = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 96, 280)];
    self.marker.backgroundColor = UIColor.systemMintColor;
    [controller.view addSubview:self.marker];
    [self.window makeKeyAndVisible];

    CADisplayLink *link = [CADisplayLink displayLinkWithTarget:self selector:@selector(draw:)];
    link.preferredFrameRateRange = CAFrameRateRangeMake(60, 60, 60);
    [link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

- (void)draw:(CADisplayLink *)link
{
    CGRect bounds = self.window.bounds;
    CGFloat progress = fmod(link.targetTimestamp, 2) / 2;
    self.marker.center = CGPointMake(48 + progress * (bounds.size.width - 96), CGRectGetMidY(bounds));
    self.marker.backgroundColor = [UIColor colorWithHue:progress saturation:0.72 brightness:0.98 alpha:1];
}

@end

int main(int argc, char *argv[])
{
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, NSStringFromClass(AnimationApp.class));
    }
}
