#import "WLOCSetupViewController.h"
#import "WLOCBridgeClient.h"
#import "WLOCPiPGuideManager.h"
#import "WLOCRootRunner.h"
#import "WLOCStorage.h"
#include "localization.h"

static NSString *const kWLOCModuleURL = @"https://raw.githubusercontent.com/odddouglas/wloc-location/refs/heads/main/modules/wloc.module";

static NSString *sl(const char *en, const char *zh) {
    return [NSString stringWithUTF8String:wloc_text(en, zh)];
}

@interface WLOCSetupViewController ()
@property(nonatomic, strong) NSArray<UIButton *> *ruleButtons;
@property(nonatomic, strong) UIView *verdictBox;
@property(nonatomic, strong) UILabel *verdictTitleLabel;
@property(nonatomic, strong) UILabel *verdictDetailLabel;
@property(nonatomic, strong) UIButton *verdictActionButton;
@property(nonatomic, strong, nullable) WLOCRuleDiagnosis *lastDiagnosis;
@property(nonatomic, strong) UITextView *logView;
@property(nonatomic, strong) UILabel *bridgeStatusLabel;
@property(nonatomic, strong) UISwitch *chinaConvertSwitch;
@property(nonatomic, strong) UISwitch *autoPiPSwitch;
@end

@implementation WLOCSetupViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = sl("Setup & Diagnostics", "配置与诊断");
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    if (self.presentingViewController) {
        self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
            initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                 target:self
                                 action:@selector(dismissSheet)];
    }
    [self buildUI];
    [self runRulesCommand:@"check" presentDecision:NO];
    [self testBridge];
}

- (void)dismissSheet {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (UIButton *)tintedBtn:(NSString *)title color:(UIColor *)color action:(SEL)action {
    UIButtonConfiguration *cfg = [UIButtonConfiguration tintedButtonConfiguration];
    cfg.title = title;
    cfg.baseBackgroundColor = color;
    cfg.baseForegroundColor = color;
    cfg.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    UIButton *btn = [UIButton buttonWithConfiguration:cfg primaryAction:nil];
    [btn addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    [btn.heightAnchor constraintGreaterThanOrEqualToConstant:42].active = YES;
    return btn;
}

- (UIView *)makeCard:(NSString *)heading views:(NSArray<UIView *> *)views {
    UIView *card = [UIView new];
    card.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
    card.layer.cornerRadius = 16;

    UILabel *title = [UILabel new];
    title.text = heading;
    title.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    title.numberOfLines = 0;

    NSMutableArray<UIView *> *all = [NSMutableArray arrayWithObject:title];
    [all addObjectsFromArray:views];
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:all];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 10;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:stack];

    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:card.topAnchor constant:14],
        [stack.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-14],
        [stack.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:14],
        [stack.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-14]
    ]];
    return card;
}

- (void)buildUI {
    UIScrollView *scroll = [UIScrollView new];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:scroll];

    /* 1. trustd pinning rule card (clean: Verdict Box + 2 compact buttons + raw log) */
    UIButton *checkBtn = [self tintedBtn:sl("Re-check", "重新检查")
                                   color:UIColor.systemBlueColor
                                  action:@selector(checkRules)];
    UIButton *moreBtn = [self tintedBtn:sl("More…", "更多操作…")
                                  color:UIColor.systemGrayColor
                                 action:@selector(showMoreRuleActions)];

    UIStackView *secondaryRuleRow = [[UIStackView alloc] initWithArrangedSubviews:@[checkBtn, moreBtn]];
    secondaryRuleRow.axis = UILayoutConstraintAxisHorizontal;
    secondaryRuleRow.distribution = UIStackViewDistributionFillEqually;
    secondaryRuleRow.spacing = 8;

    self.verdictBox = [UIView new];
    self.verdictBox.backgroundColor = [UIColor.systemGrayColor colorWithAlphaComponent:0.12];
    self.verdictBox.layer.cornerRadius = 12;
    self.verdictBox.layer.borderWidth = 1.0;
    self.verdictBox.layer.borderColor = [UIColor.systemGrayColor colorWithAlphaComponent:0.28].CGColor;

    self.verdictTitleLabel = [UILabel new];
    self.verdictTitleLabel.font = [UIFont systemFontOfSize:14.5 weight:UIFontWeightBold];
    self.verdictTitleLabel.textColor = UIColor.labelColor;
    self.verdictTitleLabel.numberOfLines = 0;
    self.verdictTitleLabel.text = sl("Analyzing rule status…", "正在自动分析规则状态…");

    self.verdictDetailLabel = [UILabel new];
    self.verdictDetailLabel.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightRegular];
    self.verdictDetailLabel.textColor = UIColor.secondaryLabelColor;
    self.verdictDetailLabel.numberOfLines = 0;
    self.verdictDetailLabel.text = sl("Wait a moment — wloc will read the log and tell you whether to remove or reboot.",
                                      "稍等片刻，wloc 会自动分析日志并告诉你是否需要移除或重启。");

    self.verdictActionButton = [self tintedBtn:sl("Checking…", "检测中…")
                                         color:UIColor.systemGrayColor
                                        action:@selector(verdictActionTapped)];
    self.verdictActionButton.enabled = NO;

    UIStackView *verdictStack = [[UIStackView alloc] initWithArrangedSubviews:@[
        self.verdictTitleLabel,
        self.verdictDetailLabel,
        self.verdictActionButton
    ]];
    verdictStack.axis = UILayoutConstraintAxisVertical;
    verdictStack.spacing = 6;
    verdictStack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.verdictBox addSubview:verdictStack];
    [NSLayoutConstraint activateConstraints:@[
        [verdictStack.topAnchor constraintEqualToAnchor:self.verdictBox.topAnchor constant:10],
        [verdictStack.bottomAnchor constraintEqualToAnchor:self.verdictBox.bottomAnchor constant:-10],
        [verdictStack.leadingAnchor constraintEqualToAnchor:self.verdictBox.leadingAnchor constant:12],
        [verdictStack.trailingAnchor constraintEqualToAnchor:self.verdictBox.trailingAnchor constant:-12]
    ]];

    self.ruleButtons = @[checkBtn, moreBtn, self.verdictActionButton];

    self.logView = [UITextView new];
    self.logView.editable = NO;
    self.logView.font = [UIFont monospacedSystemFontOfSize:11.5 weight:UIFontWeightRegular];
    self.logView.backgroundColor = UIColor.tertiarySystemGroupedBackgroundColor;
    self.logView.layer.cornerRadius = 10;
    self.logView.text = sl("Checking rule status (read-only)…", "正在只读检查规则状态…");
    [self.logView.heightAnchor constraintEqualToConstant:165].active = YES;

    UIView *trustdCard = [self makeCard:sl("1. trustd Pinning Rule (v131 / TrollStore)", "1. trustd 证书锁定规则（v131 / 巨魔）")
                                  views:@[self.verdictBox, secondaryRuleRow, self.logView]];

    /* 2. Shadowrocket pairing card (streamlined: 1 hero guided flow + 2 utilities) */
    self.bridgeStatusLabel = [UILabel new];
    self.bridgeStatusLabel.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];
    self.bridgeStatusLabel.textColor = UIColor.secondaryLabelColor;
    self.bridgeStatusLabel.numberOfLines = 0;
    self.bridgeStatusLabel.text = sl("Bridge not tested yet.", "尚未测试小火箭桥接状态。");

    UIButton *setupPipBtn = [self tintedBtn:sl("Guided Shadowrocket Setup (PiP)", "一键配置小火箭（小窗指引）")
                                      color:UIColor.systemIndigoColor
                                     action:@selector(launchRocketSetupPiP)];
    UIButton *testBridgeBtn = [self tintedBtn:sl("Test Bridge", "测试桥接")
                                        color:UIColor.systemGreenColor
                                       action:@selector(testBridge)];
    UIButton *copyModuleBtn = [self tintedBtn:sl("Copy Module URL", "复制模块地址")
                                        color:UIColor.systemBlueColor
                                       action:@selector(copyWLOCModule)];

    UIStackView *utilRow = [[UIStackView alloc] initWithArrangedSubviews:@[testBridgeBtn, copyModuleBtn]];
    utilRow.axis = UILayoutConstraintAxisHorizontal;
    utilRow.distribution = UIStackViewDistributionFillEqually;
    utilRow.spacing = 8;

    UIView *rocketCard = [self makeCard:sl("2. Shadowrocket Pairing", "2. 小火箭联动配置")
                                  views:@[setupPipBtn, self.bridgeStatusLabel, utilRow]];

    /* 3. Preferences card */
    UILabel *gcjLabel = [UILabel new];
    gcjLabel.text = sl("China MapKit GCJ-02 → WGS-84", "大陆 Apple 地图自动 GCJ-02 → WGS-84");
    gcjLabel.font = [UIFont systemFontOfSize:14];
    gcjLabel.numberOfLines = 0;

    self.chinaConvertSwitch = [UISwitch new];
    self.chinaConvertSwitch.on = WLOCStorage.shared.autoConvertChinaMapTap;
    [self.chinaConvertSwitch addTarget:self action:@selector(chinaToggleChanged) forControlEvents:UIControlEventValueChanged];

    UIStackView *gcjRow = [[UIStackView alloc] initWithArrangedSubviews:@[gcjLabel, self.chinaConvertSwitch]];
    gcjRow.axis = UILayoutConstraintAxisHorizontal;
    gcjRow.alignment = UIStackViewAlignmentCenter;
    gcjRow.spacing = 8;

    UILabel *pipLabel = [UILabel new];
    pipLabel.text = sl("Auto-launch PiP guide on Save/Clear", "写入或清除后自动弹出小窗指引");
    pipLabel.font = [UIFont systemFontOfSize:14];
    pipLabel.numberOfLines = 0;

    self.autoPiPSwitch = [UISwitch new];
    self.autoPiPSwitch.on = WLOCStorage.shared.autoShowPiPOnApply;
    [self.autoPiPSwitch addTarget:self action:@selector(autoPiPToggleChanged) forControlEvents:UIControlEventValueChanged];

    UIStackView *pipRow = [[UIStackView alloc] initWithArrangedSubviews:@[pipLabel, self.autoPiPSwitch]];
    pipRow.axis = UILayoutConstraintAxisHorizontal;
    pipRow.alignment = UIStackViewAlignmentCenter;
    pipRow.spacing = 8;

    UIButton *locSettingsBtn = [self tintedBtn:sl("PiP Guide & Location Services", "小窗指引并打开「定位服务」")
                                         color:UIColor.systemBlueColor
                                        action:@selector(openLocationSettings)];

    UIView *prefCard = [self makeCard:sl("3. Preferences", "3. 偏好与快捷入口")
                                views:@[gcjRow, pipRow, locSettingsBtn]];

    /* 4. Checklist card */
    UILabel *checklist = [UILabel new];
    checklist.font = [UIFont systemFontOfSize:13];
    checklist.textColor = UIColor.secondaryLabelColor;
    checklist.numberOfLines = 0;
    checklist.text = sl(
        "1) Remove trustd rule above and fully REBOOT iPhone.\n"
        "2) In Shadowrocket, subscribe to wloc.module.\n"
        "3) Enable HTTPS Decryption (MITM) and trust Shadowrocket CA in Settings -> General -> About -> Certificate Trust Settings.\n"
        "4) Subscribe to wloc-anti-update.module (or paste the 3 REJECT rules) to block silent asset updates.",
        "1）先在上方移除 trustd 规则并「完整重启」手机。\n"
        "2）在小火箭中订阅 wloc.module。\n"
        "3）开启 HTTPS 解密（MITM），并在 设置 -> 通用 -> 关于本机 -> 证书信任设置 中信任小火箭 CA。\n"
        "4）订阅 wloc-anti-update.module（或粘贴 3 条 REJECT 规则），防止信任资产静默热更。");

    UIView *guideCard = [self makeCard:sl("Setup Checklist", "使用步骤") views:@[checklist]];

    UIStackView *content = [[UIStackView alloc] initWithArrangedSubviews:@[trustdCard, rocketCard, prefCard, guideCard]];
    content.axis = UILayoutConstraintAxisVertical;
    content.spacing = 12;
    content.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:content];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],

        [content.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:12],
        [content.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-20],
        [content.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor constant:12],
        [content.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor constant:-12],
        [content.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor constant:-24]
    ]];
}

- (void)chinaToggleChanged {
    WLOCStorage.shared.autoConvertChinaMapTap = self.chinaConvertSwitch.isOn;
}

- (void)autoPiPToggleChanged {
    WLOCStorage.shared.autoShowPiPOnApply = self.autoPiPSwitch.isOn;
}

- (void)openLocationSettings {
    WLOCPiPGuideMode mode = WLOCBridgeClient.shared.lastActive ? WLOCPiPGuideModeApply : WLOCPiPGuideModeRestore;
    [WLOCPiPGuideManager.shared startGuideWithMode:mode targetName:nil openLocationSettings:YES];
}

- (void)showAlert:(NSString *)title message:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:sl("OK", "知道了") style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)applyVerdictUI:(WLOCRuleDiagnosis *)diag {
    UIColor *accent = UIColor.systemGrayColor;
    switch (diag.status) {
        case WLOCRuleStatusUnlockedReady:
            accent = UIColor.systemGreenColor;
            break;
        case WLOCRuleStatusLocked:
        case WLOCRuleStatusUnlockedNeedReboot:
        case WLOCRuleStatusRestoredNeedReboot:
            accent = UIColor.systemOrangeColor;
            break;
        case WLOCRuleStatusError:
            accent = UIColor.systemRedColor;
            break;
        case WLOCRuleStatusChecking:
        default:
            accent = UIColor.systemGrayColor;
            break;
    }
    self.verdictBox.backgroundColor = [accent colorWithAlphaComponent:0.12];
    self.verdictBox.layer.borderColor = [accent colorWithAlphaComponent:0.35].CGColor;
    self.verdictTitleLabel.text = diag.summaryTitle;
    self.verdictTitleLabel.textColor = (diag.status == WLOCRuleStatusChecking) ? UIColor.labelColor : accent;
    self.verdictDetailLabel.text = diag.summaryDetail;

    UIButtonConfiguration *cfg = self.verdictActionButton.configuration;
    cfg.title = diag.actionTitle;
    cfg.baseBackgroundColor = accent;
    cfg.baseForegroundColor = accent;
    self.verdictActionButton.configuration = cfg;
    self.verdictActionButton.enabled = (diag.status != WLOCRuleStatusChecking);
}

- (void)presentDecisionForDiagnosis:(WLOCRuleDiagnosis *)diag {
    if (diag.status == WLOCRuleStatusLocked) {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:diag.summaryTitle
                                                                       message:diag.summaryDetail
                                                                preferredStyle:UIAlertControllerStyleAlert];
        __weak typeof(self) weakSelf = self;
        [alert addAction:[UIAlertAction actionWithTitle:sl("Remove Now", "立即移除")
                                                  style:UIAlertActionStyleDestructive
                                                handler:^(UIAlertAction *action) {
            (void)action;
            __strong typeof(weakSelf) s = weakSelf;
            if (s) [s runRulesCommand:@"apply" presentDecision:YES];
        }]];
        [alert addAction:[UIAlertAction actionWithTitle:sl("Just View Log", "仅看日志")
                                                  style:UIAlertActionStyleCancel
                                                handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
        return;
    }

    if (diag.needsReboot) {
        [self presentPowerPromptWithTitle:diag.summaryTitle message:diag.summaryDetail];
        return;
    }

    if (diag.status == WLOCRuleStatusUnlockedReady) {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:diag.summaryTitle
                                                                       message:diag.summaryDetail
                                                                preferredStyle:UIAlertControllerStyleAlert];
        __weak typeof(self) weakSelf = self;
        [alert addAction:[UIAlertAction actionWithTitle:sl("Got It", "知道了")
                                                  style:UIAlertActionStyleDefault
                                                handler:nil]];
        [alert addAction:[UIAlertAction actionWithTitle:sl("Reboot Anyway", "仍要重启")
                                                  style:UIAlertActionStyleDestructive
                                                handler:^(UIAlertAction *action) {
            (void)action;
            __strong typeof(weakSelf) s = weakSelf;
            if (s) [s promptRebootNow];
        }]];
        [self presentViewController:alert animated:YES completion:nil];
        return;
    }

    UIAlertController *alert = [UIAlertController alertControllerWithTitle:diag.summaryTitle
                                                                   message:diag.summaryDetail
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:sl("View Log", "查看日志")
                                              style:UIAlertActionStyleDefault
                                            handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)verdictActionTapped {
    WLOCRuleDiagnosis *diag = self.lastDiagnosis;
    if (!diag) {
        [self checkRules];
        return;
    }
    if (diag.status == WLOCRuleStatusLocked) {
        [self applyRules];
    } else if (diag.needsReboot) {
        [self presentPowerPromptWithTitle:diag.summaryTitle message:diag.summaryDetail];
    } else if (diag.status == WLOCRuleStatusUnlockedReady) {
        [self presentDecisionForDiagnosis:diag];
    } else {
        [self checkRules];
    }
}

- (void)runRulesCommand:(NSString *)command presentDecision:(BOOL)presentDecision {
    for (UIButton *btn in self.ruleButtons) btn.enabled = NO;
    self.verdictBox.backgroundColor = [UIColor.systemGrayColor colorWithAlphaComponent:0.12];
    self.verdictBox.layer.borderColor = [UIColor.systemGrayColor colorWithAlphaComponent:0.28].CGColor;
    self.verdictTitleLabel.text = sl("Checking rule status…", "正在分析规则状态…");
    self.verdictTitleLabel.textColor = UIColor.labelColor;
    self.verdictDetailLabel.text = sl("Reading helper output automatically…", "正在读取辅助进程日志并自动判断…");
    UIButtonConfiguration *pendingCfg = self.verdictActionButton.configuration;
    pendingCfg.title = sl("Checking…", "检测中…");
    pendingCfg.baseBackgroundColor = UIColor.systemGrayColor;
    pendingCfg.baseForegroundColor = UIColor.systemGrayColor;
    self.verdictActionButton.configuration = pendingCfg;
    self.logView.text = sl("Processing database…", "正在处理数据库…");

    NSString *version = NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"] ?: @"1.0.0";
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL ok = NO;
        NSString *log = wloc_run_root_helper(command, &ok);
        WLOCRuleDiagnosis *diag = wloc_diagnose_rules_log(command, ok, log);
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) s = weakSelf;
            if (!s) return;
            s.lastDiagnosis = diag;
            s.logView.text = [NSString stringWithFormat:sl("App: wloc %@ · %s\n%@\n\n%@",
                                                           "应用：wloc %@ · %s\n%@\n\n%@"),
                              version, wloc_language(),
                              ok ? sl("Operation completed", "操作完成") : sl("Operation failed", "操作失败"),
                              log];
            for (UIButton *btn in s.ruleButtons) btn.enabled = YES;
            [s applyVerdictUI:diag];
            wloc_post_rule_diagnosis(diag);
            if (presentDecision || (ok && diag.needsReboot &&
                ([command isEqualToString:@"apply"] || [command isEqualToString:@"restore"]))) {
                [s presentDecisionForDiagnosis:diag];
            }
        });
    });
}

- (void)promptRebootNow {
    [self presentPowerPromptWithTitle:sl("Reboot or Shut Down?", "重启或关机？")
                              message:sl("TrollStore and your saved rules will remain intact.",
                                         "巨魔与已保存的规则在重启后会完整保留。")];
}

- (void)presentPowerPromptWithTitle:(NSString *)title message:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:sl("Reboot Now", "立即重启")
                                              style:UIAlertActionStyleDestructive
                                            handler:^(UIAlertAction *action) {
        (void)action;
        if (!wloc_trigger_device_power(NO)) {
            [self showAlert:sl("Reboot Failed", "自动重启失败")
                    message:sl("Please reboot manually via Settings -> General -> Shut Down.",
                               "请手动前往 设置 -> 通用 -> 关机 后再开机。")];
        }
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:sl("Shut Down", "立即关机")
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        (void)action;
        if (!wloc_trigger_device_power(YES)) {
            [self showAlert:sl("Shut Down Failed", "自动关机失败")
                    message:sl("Please shut down manually via Settings -> General -> Shut Down.",
                               "请手动前往 设置 -> 通用 -> 关机。")];
        }
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:sl("Later", "稍后手动") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)launchRocketSetupPiP {
    UIPasteboard.generalPasteboard.string = kWLOCModuleURL;
    [WLOCPiPGuideManager.shared startRocketSetupGuideAndOpenShadowrocket:YES];
}

- (void)checkRules {
    [self runRulesCommand:@"check" presentDecision:YES];
}

- (void)showMoreRuleActions {
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:sl("Rule Actions", "规则更多操作")
                                                                   message:nil
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    __weak typeof(self) weakSelf = self;
    [sheet addAction:[UIAlertAction actionWithTitle:sl("Reboot / Shut Down", "重启 / 关机")
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        (void)action;
        __strong typeof(weakSelf) s = weakSelf;
        if (s) [s promptRebootNow];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:sl("Restore Original Rule", "恢复原始规则")
                                              style:UIAlertActionStyleDestructive
                                            handler:^(UIAlertAction *action) {
        (void)action;
        __strong typeof(weakSelf) s = weakSelf;
        if (s) [s restoreRules];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:sl("Cancel", "取消")
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)confirm:(NSString *)command title:(NSString *)title message:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:sl("Cancel", "取消") style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:sl("Continue", "继续") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        (void)action;
        [self runRulesCommand:command presentDecision:YES];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)applyRules {
    [self confirm:@"apply"
            title:sl("Remove pinning rule?", "移除证书固定规则？")
          message:sl("Backs up pinningrules.sqlite3 to /private/var/root/wloc-pinning-v131.sqlite3 and removes the gs-loc rule. Fully reboot iPhone afterward.",
                     "先将 pinningrules.sqlite3 备份到 /private/var/root/wloc-pinning-v131.sqlite3，再移除 gs-loc 规则。完成后请完整重启手机。")];
}

- (void)restoreRules {
    [self confirm:@"restore"
            title:sl("Restore original rule?", "恢复原始规则？")
          message:sl("Restores the original gs-loc pinning rule from backup. Fully reboot iPhone afterward.",
                     "从备份补回原来的 gs-loc 证书固定规则。完成后请完整重启手机。")];
}

- (void)testBridge {
    self.bridgeStatusLabel.textColor = UIColor.secondaryLabelColor;
    self.bridgeStatusLabel.text = sl("Testing https://gs-loc.apple.com/wloc-settings/save?action=query …",
                                     "正在测试小火箭桥接请求…");
    [WLOCBridgeClient.shared queryActiveWithCompletion:^(WLOCActiveLocation *active, BOOL hasSaved, NSString *err) {
        if (err) {
            self.bridgeStatusLabel.textColor = UIColor.systemRedColor;
            self.bridgeStatusLabel.text = err;
            return;
        }
        self.bridgeStatusLabel.textColor = UIColor.systemGreenColor;
        if (hasSaved && active) {
            self.bridgeStatusLabel.text = [NSString stringWithFormat:sl("Bridge OK · Active: %.6f, %.6f",
                                                                        "桥接正常 · 当前坐标：%.6f, %.6f"),
                                           active.latitude, active.longitude];
        } else {
            self.bridgeStatusLabel.text = sl("Bridge OK · Pass-through (no saved coordinate).",
                                             "桥接正常 · 当前为透传模式（无已保存坐标）。");
        }
    }];
}

- (void)copyText:(NSString *)text title:(NSString *)title {
    UIPasteboard.generalPasteboard.string = text;
    [self showAlert:title message:text];
}

- (void)copyWLOCModule {
    [self copyText:kWLOCModuleURL title:sl("WLOC Module URL Copied", "已复制 WLOC 模块地址")];
}

@end
