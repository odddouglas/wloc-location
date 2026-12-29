#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

extern NSNotificationName const WLOCRuleDiagnosisDidChangeNotification;

typedef NS_ENUM(NSInteger, WLOCRuleStatus) {
    WLOCRuleStatusChecking = 0,
    WLOCRuleStatusLocked,
    WLOCRuleStatusUnlockedNeedReboot,
    WLOCRuleStatusUnlockedReady,
    WLOCRuleStatusRestoredNeedReboot,
    WLOCRuleStatusError
};

@interface WLOCRuleDiagnosis : NSObject
@property(nonatomic) WLOCRuleStatus status;
@property(nonatomic, copy) NSString *badgeTitle;
@property(nonatomic, copy) NSString *summaryTitle;
@property(nonatomic, copy) NSString *summaryDetail;
@property(nonatomic, copy) NSString *actionTitle;
@property(nonatomic, copy) NSString *rawLog;
@property(nonatomic) BOOL commandSucceeded;
@property(nonatomic) BOOL needsRemove;
@property(nonatomic) BOOL needsReboot;
@end

void wloc_show_trustd_entitlements(void);
NSString *wloc_run_root_helper(NSString *command, BOOL *success);
int wloc_helper_power_command(const char *command);
BOOL wloc_trigger_device_power(BOOL shutdownInsteadOfReboot);
WLOCRuleDiagnosis *wloc_diagnose_rules_log(NSString *command, BOOL ok, NSString *log);
void wloc_post_rule_diagnosis(WLOCRuleDiagnosis *diagnosis);

NS_ASSUME_NONNULL_END
