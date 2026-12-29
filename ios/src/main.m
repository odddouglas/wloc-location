#import <UIKit/UIKit.h>
#import "WLOCMapViewController.h"
#import "WLOCRootRunner.h"
#include "helper.h"
#include "localization.h"
#include "rules.h"
#include <stdio.h>
#include <unistd.h>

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
        const char *command = wloc_helper_command(argc, argv);
        if (command) {
            NSString *version = NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"] ?: @"unknown";
            fprintf(stderr, wloc_text("Helper: wloc %s · %s\n", "辅助进程：wloc %s · %s\n"),
                    version.UTF8String, wloc_language());
            if (geteuid() == 0) wloc_show_trustd_entitlements();
            return run_rules_command(command);
        }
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
