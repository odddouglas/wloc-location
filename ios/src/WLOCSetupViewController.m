#import "WLOCSetupViewController.h"
#import "WLOCBridgeClient.h"
#import "WLOCPiPGuideManager.h"
#import "WLOCRootRunner.h"
#import "WLOCStorage.h"
#include "localization.h"

static NSString *const kWLOCModuleURL = @"https://raw.githubusercontent.com/odddouglas/wloc-location/refs/heads/main/modules/wloc.module";
static NSString *const kAntiUpdateModuleURL = @"https://raw.githubusercontent.com/odddouglas/wloc-location/refs/heads/main/modules/wloc-anti-update.module";
static NSString *const kRejectRules =
    @"DOMAIN-SUFFIX,gdmf.apple.com,REJECT\n"
    @"DOMAIN-SUFFIX,gdmf-ados.apple.com,REJECT\n"
    @"DOMAIN-SUFFIX,updates-http.cdn-apple.com,REJECT";

static NSString *sl(const char *en, const char *zh) {
    return [NSString stringWithUTF8String:wloc_text(en, zh)];
}

@interface WLOCSetupViewController ()
@property(nonatomic, strong) NSArray<UIButton *> *ruleButtons;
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

    /* 1. trustd pinning rule card */
    UIButton *checkBtn = [self tintedBtn:sl("Check (read-only)", "检查规则（只读）")
                                   color:UIColor.systemBlueColor
                                  action:@selector(checkRules)];
    UIButton *applyBtn = [self tintedBtn:sl("Apply (Remove)", "移除规则")
                                   color:UIColor.systemOrangeColor
                                  action:@selector(applyRules)];
    UIButton *restoreBtn = [self tintedBtn:sl("Restore Rule", "恢复原始规则")
                                     color:UIColor.systemGrayColor
                                    action:@selector(restoreRules)];
    UIButton *rebootBtn = [self tintedBtn:sl("Reboot iPhone", "重启手机")
                                    color:UIColor.systemRedColor
                                   action:@selector(promptRebootNow)];
    self.ruleButtons = @[checkBtn, applyBtn, restoreBtn];

    UIStackView *topRuleRow = [[UIStackView alloc] initWithArrangedSubviews:@[checkBtn, rebootBtn]];
    topRuleRow.axis = UILayoutConstraintAxisHorizontal;
    topRuleRow.distribution = UIStackViewDistributionFillEqually;
    topRuleRow.spacing = 8;

    UIStackView *applyRow = [[UIStackView alloc] initWithArrangedSubviews:@[applyBtn, restoreBtn]];
    applyRow.axis = UILayoutConstraintAxisHorizontal;
    applyRow.distribution = UIStackViewDistributionFillEqually;
    applyRow.spacing = 8;

    self.logView = [UITextView new];
    self.logView.editable = NO;
    self.logView.font = [UIFont monospacedSystemFontOfSize:11.5 weight:UIFontWeightRegular];
    self.logView.backgroundColor = UIColor.tertiarySystemGroupedBackgroundColor;
    self.logView.layer.cornerRadius = 10;
    self.logView.text = sl("Tap Check (read-only) first.", "请先点击「检查规则（只读）」。");
    [self.logView.heightAnchor constraintEqualToConstant:180].active = YES;

    UIView *trustdCard = [self makeCard:sl("1. trustd Pinning Rule (v131 / TrollStore)", "1. trustd 证书锁定规则（v131 / 巨魔）")
                                  views:@[topRuleRow, applyRow, self.logView]];

    /* 2. Shadowrocket pairing card */
    self.bridgeStatusLabel = [UILabel new];
    self.bridgeStatusLabel.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];
    self.bridgeStatusLabel.textColor = UIColor.secondaryLabelColor;
    self.bridgeStatusLabel.numberOfLines = 0;
    self.bridgeStatusLabel.text = sl("Bridge not tested yet.", "尚未测试小火箭桥接状态。");

    UIButton *testBridgeBtn = [self tintedBtn:sl("Test Shadowrocket Bridge", "测试小火箭桥接")
                                        color:UIColor.systemGreenColor
                                       action:@selector(testBridge)];
    UIButton *copyModuleBtn = [self tintedBtn:sl("WLOC Module", "复制 WLOC 模块")
                                        color:UIColor.systemBlueColor
                                       action:@selector(copyWLOCModule)];
    UIButton *copyAntiBtn = [self tintedBtn:sl("Anti-Update", "复制防热更模块")
                                      color:UIColor.systemBlueColor
                                     action:@selector(copyAntiUpdateModule)];
    UIButton *copyRulesBtn = [self tintedBtn:sl("Copy 3 Rules", "复制 3 条规则")
                                       color:UIColor.systemIndigoColor
                                      action:@selector(copyRejectRules)];
    UIButton *openRocketBtn = [self tintedBtn:sl("Open Shadowrocket", "打开小火箭")
                                        color:UIColor.systemTealColor
                                       action:@selector(openShadowrocket)];

    UIStackView *moduleRow = [[UIStackView alloc] initWithArrangedSubviews:@[copyModuleBtn, copyAntiBtn]];
    moduleRow.axis = UILayoutConstraintAxisHorizontal;
    moduleRow.distribution = UIStackViewDistributionFillEqually;
    moduleRow.spacing = 8;

    UIStackView *openRow = [[UIStackView alloc] initWithArrangedSubviews:@[copyRulesBtn, openRocketBtn]];
    openRow.axis = UILayoutConstraintAxisHorizontal;
    openRow.distribution = UIStackViewDistributionFillEqually;
    openRow.spacing = 8;

    UIButton *setupPipBtn = [self tintedBtn:sl("Setup PiP Guide (Open Shadowrocket)", "小火箭配置小窗指引（自动跳转）")
                                      color:UIColor.systemIndigoColor
                                     action:@selector(launchRocketSetupPiP)];

    UIView *rocketCard = [self makeCard:sl("2. Shadowrocket Pairing", "2. 小火箭联动配置")
                                  views:@[testBridgeBtn, self.bridgeStatusLabel, setupPipBtn, moduleRow, openRow]];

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

- (void)runRulesCommand:(NSString *)command {
    for (UIButton *btn in self.ruleButtons) btn.enabled = NO;
    self.logView.text = sl("Processing database…", "正在处理数据库…");
    NSString *version = NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"] ?: @"1.0.0";
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL ok = NO;
        NSString *log = wloc_run_root_helper(command, &ok);
        dispatch_async(dispatch_get_main_queue(), ^{
            self.logView.text = [NSString stringWithFormat:sl("App: wloc %@ · %s\n%@\n\n%@",
                                                              "应用：wloc %@ · %s\n%@\n\n%@"),
                                 version, wloc_language(),
                                 ok ? sl("Operation completed", "操作完成") : sl("Operation failed", "操作失败"),
                                 log];
            for (UIButton *btn in self.ruleButtons) btn.enabled = YES;
            BOOL modified = ok && ([command isEqualToString:@"apply"] || [command isEqualToString:@"restore"]) &&
                ([log containsString:@"Applied."] || [log containsString:@"修改完成"] ||
                 [log containsString:@"Restored."] || [log containsString:@"恢复完成"]);
            if (modified) {
                [self presentPowerPromptWithTitle:sl("Reboot Required", "需要重启生效")
                                          message:sl("Database rule updated. Reboot or shut down now so trustd reloads pinningrules.sqlite3.",
                                                     "规则已更新，请立即重启或关机以让 trustd 重新加载数据库。")];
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
    [self runRulesCommand:@"check"];
}

- (void)confirm:(NSString *)command title:(NSString *)title message:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:sl("Cancel", "取消") style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:sl("Continue", "继续") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        (void)action;
        [self runRulesCommand:command];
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

- (void)copyAntiUpdateModule {
    [self copyText:kAntiUpdateModuleURL title:sl("Anti-Update Module Copied", "已复制防热更模块地址")];
}

- (void)copyRejectRules {
    [self copyText:kRejectRules title:sl("REJECT Rules Copied", "已复制 3 条 REJECT 规则")];
}

- (void)openShadowrocket {
    NSURL *url = [NSURL URLWithString:@"shadowrocket://"];
    if ([UIApplication.sharedApplication canOpenURL:url]) {
        [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
    } else {
        [self showAlert:sl("Shadowrocket Not Found", "未检测到小火箭")
                message:sl("Install Shadowrocket from a non-CN App Store first.", "请先从外区 App Store 安装正版 Shadowrocket。")];
    }
}

@end
