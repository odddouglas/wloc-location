#import <UIKit/UIKit.h>
#import "WLOCMapViewController.h"
#include "localization.h"

@interface WLOCAppDelegate : UIResponder <UIApplicationDelegate>
@property(nonatomic, strong) UIWindow *window;
@end

@implementation WLOCAppDelegate

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)options {
    (void)application;
    (void)options;

    self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    self.window.rootViewController = [WLOCMapViewController new];
    [self.window makeKeyAndVisible];
    return YES;
}

@end

int main(int argc, char *argv[]) {
    @autoreleasepool {
        NSString *language = NSLocale.preferredLanguages.firstObject ?: @"en";
        NSDictionary *parts = [NSLocale componentsFromLocaleIdentifier:language];
        NSString *script = parts[NSLocaleScriptCode];
        NSString *region = parts[NSLocaleCountryCode];
        BOOL chinese = [parts[NSLocaleLanguageCode] isEqualToString:@"zh"] &&
            ([script isEqualToString:@"Hans"] || (!script &&
                ([region isEqualToString:@"CN"] || [region isEqualToString:@"SG"])));
        wloc_set_language(chinese ? "zh-Hans" : "en");
        return UIApplicationMain(argc, argv, nil, NSStringFromClass(WLOCAppDelegate.class));
    }
}
