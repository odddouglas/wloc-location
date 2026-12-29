#import "WLOCRootRunner.h"
#include "localization.h"
#include <dlfcn.h>
#include <errno.h>
#include <objc/message.h>
#include <spawn.h>
#include <stdio.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

extern int posix_spawnattr_set_persona_np(const posix_spawnattr_t *, uid_t, uint32_t);
extern int posix_spawnattr_set_persona_uid_np(const posix_spawnattr_t *, uid_t);
extern int posix_spawnattr_set_persona_gid_np(const posix_spawnattr_t *, gid_t);

typedef struct __SecTask *WLOCSecTaskRef;
extern WLOCSecTaskRef SecTaskCreateFromSelf(CFAllocatorRef);
extern CFTypeRef SecTaskCopyValueForEntitlement(WLOCSecTaskRef, CFStringRef, CFErrorRef *);

static NSString *wloc_loc(const char *en, const char *zh) {
    return [NSString stringWithUTF8String:wloc_text(en, zh)];
}

void wloc_show_trustd_entitlements(void) {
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

int wloc_helper_power_command(const char *command) {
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

BOOL wloc_trigger_device_power(BOOL shutdownInsteadOfReboot) {
    /* Primary: FrontBoardServices FBSSystemService (requires com.apple.frontboard.shutdown) */
    dlopen("/System/Library/PrivateFrameworks/FrontBoardServices.framework/FrontBoardServices", RTLD_NOW);
    Class fbsClass = NSClassFromString(@"FBSSystemService");
    SEL sharedSel = NSSelectorFromString(@"sharedService");
    SEL powerSel = NSSelectorFromString(shutdownInsteadOfReboot ? @"shutdown" : @"reboot");
    if (fbsClass && [fbsClass respondsToSelector:sharedSel]) {
        id service = ((id (*)(id, SEL))objc_msgSend)(fbsClass, sharedSel);
        if (service && [service respondsToSelector:powerSel]) {
            ((void (*)(id, SEL))objc_msgSend)(service, powerSel);
            return YES;
        }
    }
    /* Fallback: root helper calling reboot3() */
    BOOL ok = NO;
    (void)wloc_run_root_helper(shutdownInsteadOfReboot ? @"shutdown" : @"reboot", &ok);
    return ok;
}

NSString *wloc_run_root_helper(NSString *command, BOOL *success) {
    if (success) *success = NO;
    int output[2];
    if (pipe(output) != 0) {
        return [NSString stringWithFormat:wloc_loc("Create output pipe: %s (%d)", "创建日志管道失败：%s（%d）"),
                wloc_system_error(errno), errno];
    }
    posix_spawnattr_t attributes;
    posix_spawn_file_actions_t actions;
    int error = posix_spawnattr_init(&attributes);
    BOOL haveAttributes = (error == 0);
    if (!error) error = posix_spawnattr_set_persona_np(&attributes, 99, 1);
    if (!error) error = posix_spawnattr_set_persona_uid_np(&attributes, 0);
    if (!error) error = posix_spawnattr_set_persona_gid_np(&attributes, 0);
    BOOL haveActions = NO;
    if (!error) {
        error = posix_spawn_file_actions_init(&actions);
        haveActions = (error == 0);
    }
    if (!error) error = posix_spawn_file_actions_adddup2(&actions, output[1], STDOUT_FILENO);
    if (!error) error = posix_spawn_file_actions_adddup2(&actions, output[1], STDERR_FILENO);
    if (!error) error = posix_spawn_file_actions_addclose(&actions, output[0]);
    if (!error) error = posix_spawn_file_actions_addclose(&actions, output[1]);

    NSString *path = NSBundle.mainBundle.executablePath;
    NSString *helperCommand = [NSString stringWithFormat:@"%@:%s", command, wloc_language()];
    char *arguments[] = {(char *)path.fileSystemRepresentation, (char *)helperCommand.UTF8String, NULL};
    char *environment[] = {NULL};
    pid_t child = 0;
    if (!error) error = posix_spawn(&child, arguments[0], &actions, &attributes, arguments, environment);
    if (haveActions) posix_spawn_file_actions_destroy(&actions);
    if (haveAttributes) posix_spawnattr_destroy(&attributes);
    close(output[1]);
    if (error) {
        close(output[0]);
        return [NSString stringWithFormat:wloc_loc("Cannot start root helper (%d)\n%s",
                                                   "无法启动 root 辅助进程（%d）\n%s"),
                error, wloc_system_error(error)];
    }

    const NSUInteger logLimit = 16 * 1024;
    NSMutableData *data = [NSMutableData data];
    BOOL truncated = NO;
    char buffer[1024];
    ssize_t length;
    do {
        length = read(output[0], buffer, sizeof(buffer));
        if (length > 0) {
            NSUInteger available = MIN((NSUInteger)length, logLimit - data.length);
            [data appendBytes:buffer length:available];
            truncated |= (available < (NSUInteger)length);
        }
    } while (length > 0 || (length == -1 && errno == EINTR));
    int readError = (length < 0) ? errno : 0;
    close(output[0]);

    int status = 0;
    pid_t waited;
    do {
        waited = waitpid(child, &status, 0);
    } while (waited == -1 && errno == EINTR);
    int waitError = (waited == -1) ? errno : 0;

    if (success) {
        *success = !readError && waited == child && WIFEXITED(status) && WEXITSTATUS(status) == 0;
    }

    NSString *log = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (!log && truncated) {
        for (NSUInteger removed = 1; removed <= 3 && !log; removed++) {
            if (data.length > removed) {
                log = [[NSString alloc] initWithBytes:data.bytes
                                               length:data.length - removed
                                             encoding:NSUTF8StringEncoding];
            }
        }
    }
    if (!log) log = wloc_loc("Helper output is not valid UTF-8.", "辅助进程日志不是有效的 UTF-8 文本。");
    if (truncated) log = [log stringByAppendingString:wloc_loc("\nHelper output truncated.", "\n辅助进程日志已截断。")];
    if (readError) {
        log = [log stringByAppendingFormat:wloc_loc("\nRead helper output: %s (%d)",
                                                    "\n读取辅助进程日志失败：%s（%d）"),
               wloc_system_error(readError), readError];
    }
    if (waitError) {
        log = [log stringByAppendingFormat:wloc_loc("\nWait for helper: %s (%d)",
                                                    "\n等待辅助进程失败：%s（%d）"),
               wloc_system_error(waitError), waitError];
    } else if (WIFSIGNALED(status)) {
        log = [log stringByAppendingFormat:wloc_loc("\nHelper exited on signal %d",
                                                    "\n辅助进程因信号 %d 退出"),
               WTERMSIG(status)];
    }
    return log;
}
