#import <CoreFoundation/CoreFoundation.h>
#import <Foundation/Foundation.h>
#include "helper.h"
#include "localization.h"
#include "rules.h"
#include <dlfcn.h>
#include <errno.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

typedef struct __SecTask *WLOCSecTaskRef;
extern WLOCSecTaskRef SecTaskCreateFromSelf(CFAllocatorRef);
extern CFTypeRef SecTaskCopyValueForEntitlement(WLOCSecTaskRef, CFStringRef, CFErrorRef *);

static void wloc_show_trustd_entitlements(void) {
    WLOCSecTaskRef task = SecTaskCreateFromSelf(kCFAllocatorDefault);
    CFTypeRef paths = task ? SecTaskCopyValueForEntitlement(
        task, CFSTR("com.apple.security.exception.files.absolute-path.read-write"), NULL) : NULL;
    int valid = paths && CFGetTypeID(paths) == CFArrayGetTypeID() &&
        CFArrayContainsValue((CFArrayRef)paths, CFRangeMake(0, CFArrayGetCount((CFArrayRef)paths)),
                             CFSTR("/private/var/protected/trustd/"));
    fprintf(stderr, wloc_text("Installed trustd path entitlement: %s\n", "已安装的 trustd 路径权限：%s\n"),
            valid ? wloc_text("present", "存在") : wloc_text("not reported", "未检测到"));
    if (paths) CFRelease(paths);
    CFTypeRef storage = task ? SecTaskCopyValueForEntitlement(
        task, CFSTR("com.apple.private.security.storage.trustd"), NULL) : NULL;
    fprintf(stderr, wloc_text("Installed trustd storage entitlement: %s\n", "已安装的 trustd 存储权限：%s\n"),
            storage && CFEqual(storage, kCFBooleanTrue)
                ? wloc_text("present", "存在") : wloc_text("not reported", "未检测到"));
    if (storage) CFRelease(storage);
    if (task) CFRelease(task);
}

static int wloc_helper_power_command(const char *command) {
    if (!command) return 64;
    int is_shutdown = (strcmp(command, "shutdown") == 0);
    int is_reboot = (strcmp(command, "reboot") == 0);
    if (!is_shutdown && !is_reboot) return 64;
    if (geteuid() != 0) {
        fprintf(stderr, "%s\n", wloc_text("Power action requires root.", "电源操作需要 root 权限。"));
        return 1;
    }
    sync();
    typedef int (*wloc_reboot3_fn)(uint64_t how);
    wloc_reboot3_fn fn = (wloc_reboot3_fn)dlsym(RTLD_DEFAULT, "reboot3");
    if (fn) {
        uint64_t how = is_shutdown ? 0x400ULL : 0ULL;
        int rc = fn(how);
        if (rc == 0) return 0;
        fprintf(stderr, "reboot3 failed: %d (errno %d)\n", rc, errno);
    }
    return 1;
}

static NSString *wloc_helper_version(void) {
    NSString *version = NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"];
    if (version.length > 0) return version;
    NSString *execPath = [NSProcessInfo.processInfo.arguments firstObject];
    if (execPath.length > 0) {
        NSString *plistPath = [[execPath stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"Info.plist"];
        NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:plistPath];
        if ([info[@"CFBundleShortVersionString"] isKindOfClass:NSString.class]) {
            return info[@"CFBundleShortVersionString"];
        }
    }
    return @"1.8.2";
}

int main(int argc, char *argv[]) {
    @autoreleasepool {
        const char *command = wloc_helper_command(argc, argv);
        if (!command) {
            fprintf(stderr, "Usage: wloc-helper <check|apply|restore|reboot|shutdown>[:en|:zh-Hans]\n");
            return 64;
        }
        if (strcmp(command, "reboot") == 0 || strcmp(command, "shutdown") == 0) {
            return wloc_helper_power_command(command);
        }
        NSString *version = wloc_helper_version();
        fprintf(stderr, wloc_text("Helper: wloc %s · %s\n", "辅助进程：wloc %s · %s\n"),
                version.UTF8String, wloc_language());
        if (geteuid() == 0) wloc_show_trustd_entitlements();
        return run_rules_command(command);
    }
}
