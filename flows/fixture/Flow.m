#import <UIKit/UIKit.h>
@interface AnimationApp : UIResponder <UIApplicationDelegate>
@end
@implementation AnimationApp
@end
@interface AnimationScene : UIResponder <UIWindowSceneDelegate>
@property(nonatomic) UIWindow *window;
@end
@implementation AnimationScene
- (void)next:(UIButton *)b {
    BOOL first = [b.currentTitle isEqualToString:@"Ready"];
    [b setTitle:first ? @"Done" : @"Finish" forState:UIControlStateNormal];
    b.backgroundColor = first ? UIColor.greenColor : UIColor.blueColor;
}
- (void)scene:(UIScene *)scene
    willConnectToSession:(UISceneSession *)session
                 options:(UISceneConnectionOptions *)options {
    self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
    UIViewController *c = [UIViewController new];
    self.window.rootViewController = c;
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.frame = c.view.bounds;
    b.accessibilityIdentifier = @"advance";
    b.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [b setTitle:@"Ready" forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont boldSystemFontOfSize:42];
    b.backgroundColor = UIColor.redColor;
    [b addTarget:self action:@selector(next:) forControlEvents:UIControlEventTouchUpInside];
    [c.view addSubview:b];
    [self.window makeKeyAndVisible];
}
@end
int main(int argc, char **argv) {
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, NSStringFromClass(AnimationApp.class));
    }
}
