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
@property(nonatomic, strong) UIButton *toggleLogButton;
@property(nonatomic) BOOL logExpanded;
@property(nonatomic, strong) UITextView *logView;
@property(nonatomic, strong) UILabel *bridgeStatusLabel;
@property(nonatomic) BOOL pendingFinalRuleRestore;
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
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(handleFullRestoreReady:)
                                               name:WLOCFullRestoreReadyForRuleNotification
                                             object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(handleAppDidBecomeActiveForRestore)
                                               name:UIApplicationDidBecomeActiveNotification
                                             object:nil];
    [self buildUI];
    [self runRulesCommand:@"check" presentDecision:NO];
    [self testBridge];
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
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
                                 action:@selector(showMoreRuleActions:)];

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

    self.toggleLogButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.toggleLogButton.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
    self.toggleLogButton.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    self.toggleLogButton.tintColor = UIColor.secondaryLabelColor;
    [self.toggleLogButton setTitle:sl("Show Raw Log ▾", "展开原始日志 ▾") forState:UIControlStateNormal];
    [self.toggleLogButton addTarget:self action:@selector(toggleRawLog) forControlEvents:UIControlEventTouchUpInside];

    self.logView = [UITextView new];
    self.logView.editable = NO;
    self.logView.font = [UIFont monospacedSystemFontOfSize:11.5 weight:UIFontWeightRegular];
    self.logView.backgroundColor = UIColor.tertiarySystemGroupedBackgroundColor;
    self.logView.layer.cornerRadius = 10;
    self.logView.text = sl("Checking rule status (read-only)…", "正在只读检查规则状态…");
    self.logView.hidden = YES;
    self.logExpanded = NO;
    [self.logView.heightAnchor constraintEqualToConstant:165].active = YES;

    UIView *trustdCard = [self makeCard:sl("1. trustd Pinning Rule (v131 / TrollStore)", "1. trustd 证书锁定规则（v131 / 巨魔）")
                                  views:@[self.verdictBox, secondaryRuleRow, self.toggleLogButton, self.logView]];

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
    UIView *chinaRow = [self makeToggleRowWithTitle:sl("China Map Auto-Convert (GCJ-02)", "大陆地图坐标自动纠偏")
                                           subtitle:sl("Convert Apple Maps taps in mainland China to WGS-84 (HK/MO/TW & overseas unaffected).",
                                                       "在苹果地图点选中国大陆坐标时自动纠偏为 WGS-84（港澳台与海外零偏移）。")
                                          initialOn:WLOCStorage.shared.autoConvertChinaMapTap
                                             action:@selector(autoConvertSwitchChanged:)];
    UIView *pipRow = [self makeToggleRowWithTitle:sl("Auto PiP Guide on Apply/Restore", "写入/清除后自动弹小窗")
                                         subtitle:sl("Automatically launch the Location Services refresh PiP guide after saving or clearing.",
                                                     "写入新坐标或恢复真实定位后自动启动定位服务刷新小窗指引。")
                                        initialOn:WLOCStorage.shared.autoShowPiPOnApply
                                           action:@selector(autoPiPSwitchChanged:)];
    UIView *prefsCard = [self makeCard:sl("3. Preferences", "3. 偏好设置")
                                 views:@[chinaRow, pipRow]];

    /* 4. Setup checklist card (updated to merged wloc.module & real Shadowrocket path) */
    UILabel *checklist = [UILabel new];
    checklist.font = [UIFont systemFontOfSize:13];
    checklist.textColor = UIColor.secondaryLabelColor;
    checklist.numberOfLines = 0;
    checklist.text = sl(
        "1) Remove trustd rule above and fully REBOOT iPhone.\n"
        "2) In Shadowrocket: Config → Module → + → paste wloc.module (anti-update rules are already included).\n"
        "3) Config → default.conf (ⓘ) → HTTPS Decryption ON → install CA in Settings → General → VPN & Device Management, then trust it in About → Certificate Trust Settings.",
        "1）先在上方移除 trustd 规则并「完整重启」手机。\n"
        "2）在 Shadowrocket：Config → Module → + → 粘贴订阅 wloc.module（已内置防热更规则）。\n"
        "3）Config → default.conf (ⓘ) → 开启 HTTPS Decryption → 在「VPN 与设备管理」安装 CA，并在「关于本机 → 证书信任设置」完全信任。");

    UIView *guideCard = [self makeCard:sl("Setup Checklist", "使用步骤") views:@[checklist]];

    /* 4. Bottom full restore to stock card (keeps wloc installed) */
    UILabel *restoreDesc = [UILabel new];
    restoreDesc.font = [UIFont systemFontOfSize:13];
    restoreDesc.textColor = UIColor.secondaryLabelColor;
    restoreDesc.numberOfLines = 0;
    restoreDesc.text = sl(
        "Guides you step-by-step with PiP to clear spoofed coordinates, remove the Shadowrocket CA profile, disable Apple WLOC & HTTPS Decryption, then auto-returns here to restore the 1014 rule & reboot. wloc stays installed.",
        "通过画中画小窗逐步引导：清除虚拟坐标 → 删除 CA 描述文件 → 关闭 Apple WLOC 与 HTTPS 解密 → 自动返回这里恢复 1014 规则并重启（不会卸载 wloc）。");

    UIButton *fullRestoreBtn = [self tintedBtn:sl("Guided Restore to Stock (PiP)", "一键恢复原样（小窗指引）")
                                         color:UIColor.systemRedColor
                                        action:@selector(startFullStockRestoreFlow)];

    UIView *restoreCard = [self makeCard:sl("Restore to Stock (Keep wloc)", "恢复原厂配置（保留 wloc）")
                                   views:@[restoreDesc, fullRestoreBtn]];

    UIStackView *content = [[UIStackView alloc] initWithArrangedSubviews:@[trustdCard, rocketCard, prefsCard, guideCard, restoreCard]];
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

- (UIView *)makeToggleRowWithTitle:(NSString *)title
                          subtitle:(NSString *)subtitle
                         initialOn:(BOOL)initialOn
                            action:(SEL)action {
    UILabel *titleLabel = [UILabel new];
    titleLabel.text = title;
    titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
    titleLabel.textColor = UIColor.labelColor;
    titleLabel.numberOfLines = 0;

    UILabel *subLabel = [UILabel new];
    subLabel.text = subtitle;
    subLabel.font = [UIFont systemFontOfSize:12];
    subLabel.textColor = UIColor.secondaryLabelColor;
    subLabel.numberOfLines = 0;

    UIStackView *textCol = [[UIStackView alloc] initWithArrangedSubviews:@[titleLabel, subLabel]];
    textCol.axis = UILayoutConstraintAxisVertical;
    textCol.spacing = 2;

    UISwitch *toggle = [UISwitch new];
    toggle.on = initialOn;
    [toggle addTarget:self action:action forControlEvents:UIControlEventValueChanged];
    [toggle setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [toggle setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[textCol, toggle]];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.alignment = UIStackViewAlignmentCenter;
    row.spacing = 12;
    return row;
}

- (void)autoConvertSwitchChanged:(UISwitch *)sender {
    WLOCStorage.shared.autoConvertChinaMapTap = sender.isOn;
    [NSNotificationCenter.defaultCenter postNotificationName:WLOCPreferencesDidChangeNotification object:self];
}

- (void)autoPiPSwitchChanged:(UISwitch *)sender {
    WLOCStorage.shared.autoShowPiPOnApply = sender.isOn;
}

- (void)showAlert:(NSString *)title message:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:sl("OK", "知道了") style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)setLogExpanded:(BOOL)expanded animated:(BOOL)animated {
    self.logExpanded = expanded;
    NSString *title = expanded ? sl("Hide Raw Log ▴", "收起原始日志 ▴") : sl("Show Raw Log ▾", "展开原始日志 ▾");
    [self.toggleLogButton setTitle:title forState:UIControlStateNormal];
    dispatch_block_t apply = ^{
        self.logView.hidden = !expanded;
        [self.view layoutIfNeeded];
    };
    if (animated) {
        [UIView animateWithDuration:0.22 animations:apply];
    } else {
        apply();
    }
}

- (void)toggleRawLog {
    [self setLogExpanded:!self.logExpanded animated:YES];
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
    if (diag.status == WLOCRuleStatusError) {
        [self setLogExpanded:YES animated:NO];
    }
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
                                                handler:^(UIAlertAction *action) {
            (void)action;
            __strong typeof(weakSelf) s = weakSelf;
            if (s) [s setLogExpanded:YES animated:YES];
        }]];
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
        [alert addAction:[UIAlertAction actionWithTitle:sl("Got It", "知道了")
                                                  style:UIAlertActionStyleDefault
                                                handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
        return;
    }

    UIAlertController *alert = [UIAlertController alertControllerWithTitle:diag.summaryTitle
                                                                   message:diag.summaryDetail
                                                            preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:sl("View Log", "查看日志")
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        (void)action;
        __strong typeof(weakSelf) s = weakSelf;
        if (s) [s setLogExpanded:YES animated:YES];
    }]];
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

- (void)showMoreRuleActions:(id)sender {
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
    if (sheet.popoverPresentationController) {
        UIView *anchor = [sender isKindOfClass:UIView.class] ? (UIView *)sender : self.view;
        sheet.popoverPresentationController.sourceView = anchor;
        sheet.popoverPresentationController.sourceRect = (anchor == self.view)
            ? CGRectMake(CGRectGetMidX(anchor.bounds), CGRectGetMidY(anchor.bounds), 1, 1)
            : anchor.bounds;
    }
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

#pragma mark - Guided Full Restore to Stock (Keep wloc)

- (void)startFullStockRestoreFlow {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:sl("Restore to Stock (Keep wloc)?", "恢复原厂配置（保留 wloc）？")
                                                                   message:sl(
        "1) Clears any active spoofed location.\n"
        "2) Opens PiP guide for VPN & Device Management (remove Shadowrocket CA) and Shadowrocket (disable Apple WLOC & HTTPS Decryption).\n"
        "3) Auto-returns to wloc to restore the original 1014 rule & reboot.\n\n"
        "wloc itself will NOT be uninstalled.",
        "1）先自动清除当前生效的虚拟坐标。\n"
        "2）弹出小窗依次跳转「VPN 与设备管理」（删 CA 描述文件）和 Shadowrocket（关 Apple WLOC 与解密）。\n"
        "3）完成后自动返回 wloc，恢复原始 1014 规则并提示重启。\n\n"
        "不会卸载 wloc。")
                                                            preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:sl("Start Guided Restore (PiP)", "开始恢复指引（小窗）")
                                              style:UIAlertActionStyleDestructive
                                            handler:^(UIAlertAction *action) {
        (void)action;
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        [WLOCBridgeClient.shared clearLocationWithCompletion:^(BOOL success, NSString *err) {
            (void)success;
            (void)err;
        }];
        [WLOCPiPGuideManager.shared startFullRestoreGuide];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:sl("Restore 1014 Rule Only", "仅恢复 1014 规则")
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        (void)action;
        __strong typeof(weakSelf) s = weakSelf;
        if (s) [s runRulesCommand:@"restore" presentDecision:YES];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:sl("Cancel", "取消")
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)handleFullRestoreReady:(NSNotification *)note {
    (void)note;
    self.pendingFinalRuleRestore = YES;
    if (UIApplication.sharedApplication.applicationState == UIApplicationStateActive) {
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) s = weakSelf;
            if (s) [s presentPendingFinalRestoreIfNeeded];
        });
    }
}

- (void)handleAppDidBecomeActiveForRestore {
    if (!self.pendingFinalRuleRestore) return;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (s) [s presentPendingFinalRestoreIfNeeded];
    });
}

- (void)presentPendingFinalRestoreIfNeeded {
    if (!self.pendingFinalRuleRestore || !self.view.window || self.presentedViewController) return;
    self.pendingFinalRuleRestore = NO;

    if (self.lastDiagnosis && self.lastDiagnosis.status == WLOCRuleStatusLocked) {
        [self showAlert:sl("✓ Restored to Stock", "✓ 已全部恢复原样")
                message:sl("CA profile & module steps are done, and the original 1014 rule is already present. wloc remains installed.",
                           "CA 描述文件与模块已引导清理完毕，原始 1014 规则已在数据库中（wloc 已保留）。")];
        return;
    }

    UIAlertController *alert = [UIAlertController alertControllerWithTitle:sl("Final Step: Restore 1014 Rule", "最后一步：恢复 1014 规则并重启")
                                                                   message:sl("Shadowrocket CA and module steps are done. Restore the original trustd 1014 pinning rule from backup now and reboot to finish (wloc stays installed).",
                                                                              "小火箭证书和模块已清理完毕。现在从备份恢复原始 1014 证书固定规则，并重启手机完成还原（wloc 会保留）。")
                                                            preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:sl("Restore Rule Now", "立即恢复规则")
                                              style:UIAlertActionStyleDestructive
                                            handler:^(UIAlertAction *action) {
        (void)action;
        __strong typeof(weakSelf) s = weakSelf;
        if (s) [s runRulesCommand:@"restore" presentDecision:YES];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:sl("Later", "稍后")
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end
