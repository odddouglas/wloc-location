#import "WLOCRootRunner.h"
#import "WLOCStorage.h"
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

NSNotificationName const WLOCRuleDiagnosisDidChangeNotification = @"WLOCRuleDiagnosisDidChangeNotification";

@implementation WLOCRuleDiagnosis
@end

static NSString *wloc_explain_rule_error(NSString *log) {
    if ([log containsString:@"must run as root"] || [log containsString:@"必须以 root 身份运行"]) {
        return wloc_loc("Root permission missing. Make sure wloc is installed via TrollStore (not sideloaded).",
                        "缺少 root 权限，请确认 wloc 是通过 TrollStore 巨魔安装的。");
    }
    if ([log containsString:@"Expected content 131"] || [log containsString:@"要求内容版本为 131"]) {
        return wloc_loc("Trust DB version is not v131 (expected content 131, schema 3). Do not force-modify.",
                        "当前系统证书库不是预期的 v131（content 131 / schema 3），已自动中止以保护系统。");
    }
    if ([log containsString:@"refused a writable"] || [log containsString:@"Permission denied"] ||
        [log containsString:@"拒绝读写打开"] || [log containsString:@"Operation not permitted"]) {
        return wloc_loc("OS denied write access to trustd DB. Reinstall via TrollStore and inspect full log.",
                        "系统拒绝了 trustd 数据库写入权限，请确认巨魔权限后查看完整日志。");
    }
    if ([log containsString:@"integrity check failed"] || [log containsString:@"完整性检查失败"]) {
        return wloc_loc("SQLite integrity check failed. Do not modify; inspect the raw log below.",
                        "数据库完整性检查未通过，请勿继续写入，先查看下方日志。");
    }
    if ([log containsString:@"backup does not match"] || [log containsString:@"现有备份与当前目标规则不匹配"]) {
        return wloc_loc("Existing backup does not match the current target rule. Check raw log before retrying.",
                        "现有备份与当前目标规则不一致，请先查看日志再操作。");
    }
    if ([log containsString:@"Cannot access"] || [log containsString:@"无法访问"]) {
        return wloc_loc("Could not access pinningrules.sqlite3. Inspect the raw log below.",
                        "无法访问 pinningrules.sqlite3，请查看下方原始日志。");
    }
    return wloc_loc("Could not verify rule status from helper output. Tap View Log or Re-check.",
                    "未能从辅助进程日志中确认规则状态，请点击重检或查看日志。");
}

WLOCRuleDiagnosis *wloc_diagnose_rules_log(NSString *command, BOOL ok, NSString *log) {
    NSString *safeLog = log ?: @"";
    WLOCRuleDiagnosis *diag = [WLOCRuleDiagnosis new];
    diag.rawLog = safeLog;
    diag.commandSucceeded = ok;

    BOOL appliedNow = ok && [command isEqualToString:@"apply"] &&
        ([safeLog containsString:@"Applied."] || [safeLog containsString:@"修改完成"]);
    BOOL restoredNow = ok && [command isEqualToString:@"restore"] &&
        ([safeLog containsString:@"Restored."] || [safeLog containsString:@"恢复完成"]);

    if (appliedNow) {
        [WLOCStorage.shared markRuleModifiedWithAction:@"apply"];
    } else if (restoredNow) {
        [WLOCStorage.shared markRuleModifiedWithAction:@"restore"];
    }

    BOOL isAbsent = ok && (appliedNow ||
        [safeLog containsString:@"Target rule: absent"] ||
        [safeLog containsString:@"目标规则：已移除"] ||
        [safeLog containsString:@"already absent"] ||
        [safeLog containsString:@"已经移除"]);
    BOOL isPresent = ok && (restoredNow ||
        [safeLog containsString:@"Target rule: present"] ||
        [safeLog containsString:@"目标规则：存在"] ||
        [safeLog containsString:@"already present"] ||
        [safeLog containsString:@"已经存在"]);

    NSString *pending = [WLOCStorage.shared pendingRuleRebootAction];
    if (isAbsent && [pending isEqualToString:@"restore"]) {
        [WLOCStorage.shared clearPendingRuleReboot];
        pending = nil;
    } else if (isPresent && [pending isEqualToString:@"apply"]) {
        [WLOCStorage.shared clearPendingRuleReboot];
        pending = nil;
    }

    if (isAbsent && [pending isEqualToString:@"apply"]) {
        diag.status = WLOCRuleStatusUnlockedNeedReboot;
        diag.badgeTitle = wloc_loc("Removed · Reboot needed", "已移除 · 需重启生效");
        diag.summaryTitle = wloc_loc("Rule removed — reboot required", "规则已移除，请重启生效");
        diag.summaryDetail = wloc_loc(
            "Target rule is already removed (absent). You do NOT need to remove it again.\nReboot or shut down once so trustd reloads the database.",
            "已帮你确认：1014 锁定规则已经移除（absent），无需重复移除。\n但本次开机后尚未重启，请重启或关机一次让 trustd 重新加载。");
        diag.actionTitle = wloc_loc("Reboot Now", "立即重启");
        diag.needsRemove = NO;
        diag.needsReboot = YES;
        return diag;
    }

    if (isAbsent) {
        diag.status = WLOCRuleStatusUnlockedReady;
        diag.badgeTitle = wloc_loc("Unlocked · Ready", "已解锁 · 无需操作");
        diag.summaryTitle = wloc_loc("No action needed", "已解锁，无需移除或重启");
        diag.summaryDetail = wloc_loc(
            "Target rule is already removed (absent) and no pending reboot was recorded.\nYou can go straight to Shadowrocket setup. (Only reboot if you just edited the rule in another tool.)",
            "已帮你确认：1014 锁定规则已移除（absent），且未检测到待重启记录。\n无需再移除或重启，可以直接使用小火箭。（如果你刚用其他工具改过规则，仍请重启一次。）");
        diag.actionTitle = wloc_loc("View / Reboot", "确认状态");
        diag.needsRemove = NO;
        diag.needsReboot = NO;
        return diag;
    }

    if (isPresent && [pending isEqualToString:@"restore"]) {
        diag.status = WLOCRuleStatusRestoredNeedReboot;
        diag.badgeTitle = wloc_loc("Restored · Reboot needed", "已恢复 · 需重启生效");
        diag.summaryTitle = wloc_loc("Original rule restored — reboot required", "原始规则已恢复，请重启生效");
        diag.summaryDetail = wloc_loc(
            "The original gs-loc pinning rule is back in the database (present).\nReboot or shut down once so trustd reloads it.",
            "已帮你确认：原始 gs-loc 规则已恢复（present）。\n请重启或关机一次让 trustd 重新加载生效。");
        diag.actionTitle = wloc_loc("Reboot Now", "立即重启");
        diag.needsRemove = NO;
        diag.needsReboot = YES;
        return diag;
    }

    if (isPresent) {
        diag.status = WLOCRuleStatusLocked;
        diag.badgeTitle = wloc_loc("Locked · Need Remove", "未解锁 · 建议移除");
        diag.summaryTitle = wloc_loc("1014 pinning rule detected", "检测到 1014 锁定规则");
        diag.summaryDetail = wloc_loc(
            "The target rule is still active (present), so Shadowrocket MITM cannot take effect yet.\nTap Remove Now to auto-backup and remove it, then reboot.",
            "已帮你确认：目标锁定规则仍在数据库中（present），目前还无法拦截。\n建议点「立即移除」（会自动先备份，再删除规则并弹窗提示重启）。");
        diag.actionTitle = wloc_loc("Remove Now", "立即移除");
        diag.needsRemove = YES;
        diag.needsReboot = NO;
        return diag;
    }

    diag.status = WLOCRuleStatusError;
    diag.badgeTitle = wloc_loc("Check Error", "检查异常");
    diag.summaryTitle = wloc_loc("Rule check failed", "规则检测异常");
    diag.summaryDetail = wloc_explain_rule_error(safeLog);
    diag.actionTitle = wloc_loc("Re-check", "重新检查");
    diag.needsRemove = NO;
    diag.needsReboot = NO;
    return diag;
}

void wloc_post_rule_diagnosis(WLOCRuleDiagnosis *diagnosis) {
    if (!diagnosis) return;
    dispatch_block_t post = ^{
        [NSNotificationCenter.defaultCenter postNotificationName:WLOCRuleDiagnosisDidChangeNotification
                                                          object:diagnosis];
    };
    if (NSThread.isMainThread) {
        post();
    } else {
        dispatch_async(dispatch_get_main_queue(), post);
    }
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
