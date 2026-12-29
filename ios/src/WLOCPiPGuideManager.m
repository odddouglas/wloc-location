#import "WLOCPiPGuideManager.h"
#import "WLOCBridgeClient.h"
#import <AVFoundation/AVFoundation.h>
#import <AVKit/AVKit.h>
#import <CoreLocation/CoreLocation.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#include <objc/message.h>
#include "localization.h"

static const int kPiPWidth = 560;
static const int kPiPHeight = 280;
static const NSInteger kFlushCountdownSec = 7;
static const NSTimeInterval kRefreshSafetyStopSec = 180.0; /* 3 min */
static const NSTimeInterval kSetupAutoStopSec = 300.0;     /* 5 min */
static const NSTimeInterval kDoneAutoStopSec = 4.0;
static const NSInteger kStartRetryMaxTicks = 10;

static void *kWLOCPiPPossibleContext = &kWLOCPiPPossibleContext;

typedef NS_ENUM(NSInteger, WLOCRefreshPhase) {
    WLOCRefreshPhaseWaitOff = 0,
    WLOCRefreshPhaseCountdown,
    WLOCRefreshPhaseWaitOn,
    WLOCRefreshPhaseDone
};

static NSString *pl(const char *en, const char *zh) {
    return [NSString stringWithUTF8String:wloc_text(en, zh)];
}

static UIWindow * _Nullable wloc_active_key_window(void) {
    UIWindow *fallback = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        UIWindowScene *windowScene = (UIWindowScene *)scene;
        for (UIWindow *window in windowScene.windows) {
            if (window.isKeyWindow) {
                return window;
            }
            if (!fallback) {
                fallback = window;
            }
        }
    }
    if (fallback) return fallback;
    id<UIApplicationDelegate> delegate = UIApplication.sharedApplication.delegate;
    if (delegate && [delegate respondsToSelector:@selector(window)]) {
        return delegate.window;
    }
    return nil;
}

static void wloc_open_url_chain(NSArray<NSString *> *urlStrings, NSUInteger index) {
    if (index >= urlStrings.count) return;
    NSURL *url = [NSURL URLWithString:urlStrings[index]];
    if (!url) {
        wloc_open_url_chain(urlStrings, index + 1);
        return;
    }
    [UIApplication.sharedApplication openURL:url options:@{} completionHandler:^(BOOL success) {
        if (!success) {
            wloc_open_url_chain(urlStrings, index + 1);
        }
    }];
}

static BOOL wloc_open_sensitive_url(NSString *urlString) {
    NSURL *url = [NSURL URLWithString:urlString];
    if (!url) return NO;
    Class wsClass = NSClassFromString(@"LSApplicationWorkspace");
    SEL defaultSel = NSSelectorFromString(@"defaultWorkspace");
    SEL openSel = NSSelectorFromString(@"openSensitiveURL:withOptions:");
    if (!wsClass || ![wsClass respondsToSelector:defaultSel]) return NO;
    id workspace = ((id (*)(id, SEL))objc_msgSend)(wsClass, defaultSel);
    if (!workspace || ![workspace respondsToSelector:openSel]) return NO;
    return ((BOOL (*)(id, SEL, NSURL *, NSDictionary *))objc_msgSend)(workspace, openSel, url, nil);
}

static void wloc_open_location_settings(void) {
    NSArray<NSString *> *candidates = @[
        @"App-Prefs:root=Privacy&path=LOCATION",
        @"prefs:root=Privacy&path=LOCATION",
        @"App-Prefs:root=LOCATION_SERVICES"
    ];
    for (NSString *candidate in candidates) {
        if (wloc_open_sensitive_url(candidate)) {
            return;
        }
    }
    NSArray<NSString *> *fallback = [candidates arrayByAddingObject:UIApplicationOpenSettingsURLString];
    wloc_open_url_chain(fallback, 0);
}

@interface WLOCSampleBufferView : UIView
@property(nonatomic, readonly) AVSampleBufferDisplayLayer *displayLayer;
@end

@implementation WLOCSampleBufferView

+ (Class)layerClass {
    return AVSampleBufferDisplayLayer.class;
}

- (AVSampleBufferDisplayLayer *)displayLayer {
    return (AVSampleBufferDisplayLayer *)self.layer;
}

@end

@interface WLOCPiPGuideManager () <AVPictureInPictureControllerDelegate, AVPictureInPictureSampleBufferPlaybackDelegate, CLLocationManagerDelegate>
@property(nonatomic, strong, nullable) WLOCSampleBufferView *sourceView;
@property(nonatomic, strong, nullable) AVPictureInPictureController *pipController;
@property(nonatomic, strong, nullable) CLLocationManager *locMonitor;
@property(nonatomic, strong, nullable) NSTimer *safetyTimer;
@property(nonatomic, strong, nullable) NSTimer *doneStopTimer;
@property(nonatomic, strong, nullable) NSTimer *heartbeatTimer;
@property(nonatomic, strong, nullable) NSTimer *startTimeoutTimer;
@property(nonatomic, strong, nullable) NSTimer *refreshPollTimer;
@property(nonatomic, strong, nullable) NSTimer *countdownTimer;
@property(nonatomic, strong, nullable) NSTimer *probeTimer;
@property(nonatomic) BOOL observingPossible;
@property(nonatomic) BOOL wantsAutoStart;
@property(nonatomic) BOOL startRequested;
@property(nonatomic) BOOL pipActive;
@property(nonatomic) BOOL pendingOpenTarget;
@property(nonatomic) BOOL openedTargetOnce;
@property(nonatomic) BOOL openShadowrocketMode;
@property(nonatomic) BOOL locationPollInFlight;
@property(nonatomic) BOOL probeInFlight;
@property(nonatomic) BOOL setupCompleted;
@property(nonatomic) BOOL earlyTurnOnWarning;
@property(nonatomic) WLOCRefreshPhase refreshPhase;
@property(nonatomic) NSInteger countdownRemaining;
@property(nonatomic, copy) NSString *setupLiveFooter;
@property(nonatomic, copy, nullable) NSString *lastAudioError;
@property(nonatomic) NSInteger startRetriesLeft;
@property(nonatomic) NSInteger setupStepIndex;
@property(nonatomic) int64_t frameCounter;
@property(nonatomic) CFAbsoluteTime pipStartedAt;
@property(nonatomic) WLOCPiPGuideMode currentMode;
@property(nonatomic, copy) NSString *currentTargetName;
@end

@implementation WLOCPiPGuideManager

+ (instancetype)shared {
    static WLOCPiPGuideManager *instance;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [WLOCPiPGuideManager new];
    });
    return instance;
}

+ (void)openLocationServicesSettings {
    wloc_open_location_settings();
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _currentTargetName = @"";
        _setupLiveFooter = @"";
    }
    return self;
}

- (void)dealloc {
    [self cleanupControllerResourcesStoppingPiP:YES];
}

- (BOOL)isSupported {
    return [AVPictureInPictureController isPictureInPictureSupported];
}

- (BOOL)isActive {
    return self.pipActive;
}

- (void)notifyStatus:(NSString *)message {
    if (!message.length) return;
    void (^callback)(NSString *) = self.onStatusMessage;
    if (!callback) return;
    if (NSThread.isMainThread) {
        callback(message);
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            callback(message);
        });
    }
}

- (void)invalidateTimers {
    [self.safetyTimer invalidate];
    self.safetyTimer = nil;
    [self.doneStopTimer invalidate];
    self.doneStopTimer = nil;
    [self.heartbeatTimer invalidate];
    self.heartbeatTimer = nil;
    [self.startTimeoutTimer invalidate];
    self.startTimeoutTimer = nil;
    [self.refreshPollTimer invalidate];
    self.refreshPollTimer = nil;
    [self.countdownTimer invalidate];
    self.countdownTimer = nil;
    [self.probeTimer invalidate];
    self.probeTimer = nil;
}

- (void)stopLocationMonitor {
    self.locMonitor.delegate = nil;
    self.locMonitor = nil;
    self.locationPollInFlight = NO;
}

- (void)activateAudioSession {
    AVAudioSession *session = AVAudioSession.sharedInstance;
    NSError *catErr = nil;
    NSError *actErr = nil;
    [session setCategory:AVAudioSessionCategoryPlayback
                    mode:AVAudioSessionModeDefault
                 options:AVAudioSessionCategoryOptionMixWithOthers
                   error:&catErr];
    [session setActive:YES error:&actErr];
    NSError *err = catErr ?: actErr;
    self.lastAudioError = err ? err.localizedDescription : nil;
}

- (void)deactivateAudioSession {
    [AVAudioSession.sharedInstance setActive:NO
                                 withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation
                                       error:nil];
}

- (BOOL)ensureControllerAttached {
    UIWindow *window = wloc_active_key_window();
    if (!window) return NO;

    if (!self.sourceView) {
        WLOCSampleBufferView *sv = [[WLOCSampleBufferView alloc] initWithFrame:CGRectMake(16, 120, 320, 160)];
        sv.backgroundColor = UIColor.clearColor;
        sv.userInteractionEnabled = NO;
        sv.alpha = 0.02; /* Must stay non-zero & attached in active key window for iOS 16 PiP eligibility */
        sv.displayLayer.videoGravity = AVLayerVideoGravityResizeAspect;
        [window addSubview:sv];
        self.sourceView = sv;
    } else if (self.sourceView.superview != window) {
        [self.sourceView removeFromSuperview];
        [window addSubview:self.sourceView];
    }

    [self enqueueCurrentFrame];

    if (!self.pipController) {
        AVPictureInPictureControllerContentSource *source =
            [[AVPictureInPictureControllerContentSource alloc]
                initWithSampleBufferDisplayLayer:self.sourceView.displayLayer
                                playbackDelegate:self];
        AVPictureInPictureController *controller =
            [[AVPictureInPictureController alloc] initWithContentSource:source];
        controller.delegate = self;
        controller.requiresLinearPlayback = YES;
        controller.canStartPictureInPictureAutomaticallyFromInline = YES;
        self.pipController = controller;
        [controller addObserver:self
                     forKeyPath:@"pictureInPicturePossible"
                        options:NSKeyValueObservingOptionInitial | NSKeyValueObservingOptionNew
                        context:kWLOCPiPPossibleContext];
        self.observingPossible = YES;
        [controller invalidatePlaybackState];
    }

    return YES;
}

- (void)cleanupControllerResourcesStoppingPiP:(BOOL)stopActive {
    [self invalidateTimers];
    [self stopLocationMonitor];
    self.wantsAutoStart = NO;
    self.startRequested = NO;
    self.probeInFlight = NO;
    self.setupCompleted = NO;
    self.earlyTurnOnWarning = NO;
    self.refreshPhase = WLOCRefreshPhaseWaitOff;
    self.countdownRemaining = kFlushCountdownSec;

    AVPictureInPictureController *controller = self.pipController;
    if (controller) {
        if (self.observingPossible) {
            [controller removeObserver:self
                            forKeyPath:@"pictureInPicturePossible"
                               context:kWLOCPiPPossibleContext];
            self.observingPossible = NO;
        }
        controller.delegate = nil;
        if (stopActive && controller.isPictureInPictureActive) {
            [controller stopPictureInPicture];
        }
    }
    self.pipController = nil;

    [self.sourceView removeFromSuperview];
    self.sourceView = nil;
    self.pipActive = NO;
    [self deactivateAudioSession];
}

- (void)observeValueForKeyPath:(nullable NSString *)keyPath
                      ofObject:(nullable id)object
                        change:(nullable NSDictionary<NSKeyValueChangeKey,id> *)change
                       context:(nullable void *)context {
    if (context != kWLOCPiPPossibleContext) {
        [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
        return;
    }
    (void)change;
    __weak typeof(self) weakSelf = self;
    dispatch_block_t block = ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || object != s.pipController) return;
        if (s.pipController.isPictureInPicturePossible) {
            [s tryStartPiPIfDesired];
        }
    };
    if (NSThread.isMainThread) {
        block();
    } else {
        dispatch_async(dispatch_get_main_queue(), block);
    }
}

- (void)openPendingTargetApp {
    if (self.openShadowrocketMode) {
        NSURL *url = [NSURL URLWithString:@"shadowrocket://"];
        if ([UIApplication.sharedApplication canOpenURL:url]) {
            [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
        } else {
            [self notifyStatus:pl("Shadowrocket not found — install or open it manually",
                                  "未检测到小火箭，请手动切换打开")];
        }
    } else {
        wloc_open_location_settings();
    }
}

- (void)tryStartPiPIfDesired {
    if (!self.wantsAutoStart || self.startRequested || !self.pipController) return;
    if (!self.pipController.isPictureInPictureActive &&
        self.pipController.isPictureInPicturePossible) {
        self.wantsAutoStart = NO;
        self.startRequested = YES;
        [self.pipController startPictureInPicture];
    }
}

- (void)scheduleDoneAutoStop {
    [self.doneStopTimer invalidate];
    __weak typeof(self) weakSelf = self;
    self.doneStopTimer = [NSTimer scheduledTimerWithTimeInterval:kDoneAutoStopSec
                                                         repeats:NO
                                                           block:^(NSTimer *timer) {
        (void)timer;
        __strong typeof(weakSelf) s = weakSelf;
        if (s) [s stopGuide];
    }];
    [NSRunLoop.mainRunLoop addTimer:self.doneStopTimer forMode:NSRunLoopCommonModes];
}

- (void)startHeartbeat {
    [self.heartbeatTimer invalidate];
    __weak typeof(self) weakSelf = self;
    self.heartbeatTimer = [NSTimer scheduledTimerWithTimeInterval:1.5 repeats:YES block:^(NSTimer *timer) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || !s.sourceView) {
            [timer invalidate];
            return;
        }
        [s enqueueCurrentFrame];
    }];
    [NSRunLoop.mainRunLoop addTimer:self.heartbeatTimer forMode:NSRunLoopCommonModes];
}

#pragma mark - Live Detection: Location Services (Apply / Restore)

- (void)startRefreshMonitors {
    [self.safetyTimer invalidate];
    [self.refreshPollTimer invalidate];
    [self.countdownTimer invalidate];
    self.countdownTimer = nil;
    [self stopLocationMonitor];

    self.locMonitor = [CLLocationManager new];
    self.locMonitor.delegate = self;

    __weak typeof(self) weakSelf = self;
    self.safetyTimer = [NSTimer scheduledTimerWithTimeInterval:kRefreshSafetyStopSec
                                                       repeats:NO
                                                         block:^(NSTimer *timer) {
        (void)timer;
        __strong typeof(weakSelf) s = weakSelf;
        if (s) [s stopGuide];
    }];
    [NSRunLoop.mainRunLoop addTimer:self.safetyTimer forMode:NSRunLoopCommonModes];

    self.refreshPollTimer = [NSTimer scheduledTimerWithTimeInterval:0.5
                                                            repeats:YES
                                                              block:^(NSTimer *timer) {
        (void)timer;
        __strong typeof(weakSelf) s = weakSelf;
        if (s) [s checkLocationServicesState];
    }];
    [NSRunLoop.mainRunLoop addTimer:self.refreshPollTimer forMode:NSRunLoopCommonModes];

    [self checkLocationServicesState];
}

- (void)checkLocationServicesState {
    if (self.currentMode == WLOCPiPGuideModeRocketSetup ||
        self.refreshPhase == WLOCRefreshPhaseDone ||
        self.locationPollInFlight) {
        return;
    }
    self.locationPollInFlight = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        BOOL enabled = [CLLocationManager locationServicesEnabled];
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) s = weakSelf;
            if (!s) return;
            s.locationPollInFlight = NO;
            [s handleLocationServicesEnabled:enabled];
        });
    });
}

- (void)handleLocationServicesEnabled:(BOOL)enabled {
    if (self.currentMode == WLOCPiPGuideModeRocketSetup || self.refreshPhase == WLOCRefreshPhaseDone) {
        return;
    }

    switch (self.refreshPhase) {
        case WLOCRefreshPhaseWaitOff:
            if (!enabled) {
                self.refreshPhase = WLOCRefreshPhaseCountdown;
                self.countdownRemaining = kFlushCountdownSec;
                self.earlyTurnOnWarning = NO;
                [self startFlushCountdownTimer];
                [self enqueueCurrentFrame];
            }
            break;

        case WLOCRefreshPhaseCountdown:
            if (enabled) {
                [self.countdownTimer invalidate];
                self.countdownTimer = nil;
                self.refreshPhase = WLOCRefreshPhaseWaitOff;
                self.earlyTurnOnWarning = YES;
                [self enqueueCurrentFrame];
            }
            break;

        case WLOCRefreshPhaseWaitOn:
            if (enabled) {
                [self.refreshPollTimer invalidate];
                self.refreshPollTimer = nil;
                [self.countdownTimer invalidate];
                self.countdownTimer = nil;
                [self stopLocationMonitor];
                self.refreshPhase = WLOCRefreshPhaseDone;
                [self enqueueCurrentFrame];
                [self scheduleDoneAutoStop];
            }
            break;

        case WLOCRefreshPhaseDone:
            break;
    }
}

- (void)startFlushCountdownTimer {
    [self.countdownTimer invalidate];
    __weak typeof(self) weakSelf = self;
    self.countdownTimer = [NSTimer scheduledTimerWithTimeInterval:1.0
                                                          repeats:YES
                                                            block:^(NSTimer *timer) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || s.refreshPhase != WLOCRefreshPhaseCountdown) {
            [timer invalidate];
            return;
        }
        s.countdownRemaining -= 1;
        if (s.countdownRemaining <= 0) {
            [timer invalidate];
            s.countdownTimer = nil;
            s.countdownRemaining = 0;
            s.refreshPhase = WLOCRefreshPhaseWaitOn;
        }
        [s enqueueCurrentFrame];
    }];
    [NSRunLoop.mainRunLoop addTimer:self.countdownTimer forMode:NSRunLoopCommonModes];
}

- (void)locationManagerDidChangeAuthorization:(CLLocationManager *)manager {
    (void)manager;
    [self checkLocationServicesState];
}

#pragma mark - Live Detection: Shadowrocket Bridge Setup

- (void)startSetupMonitors {
    [self.safetyTimer invalidate];
    [self.probeTimer invalidate];
    self.probeInFlight = NO;
    self.setupCompleted = NO;
    self.setupLiveFooter = pl("URL copied · Configure & connect Shadowrocket VPN",
                              "链接已复制 · 请在 Shadowrocket 配置并开启 VPN");

    __weak typeof(self) weakSelf = self;
    self.safetyTimer = [NSTimer scheduledTimerWithTimeInterval:kSetupAutoStopSec
                                                       repeats:NO
                                                         block:^(NSTimer *timer) {
        (void)timer;
        __strong typeof(weakSelf) s = weakSelf;
        if (s) [s stopGuide];
    }];
    [NSRunLoop.mainRunLoop addTimer:self.safetyTimer forMode:NSRunLoopCommonModes];

    self.probeTimer = [NSTimer scheduledTimerWithTimeInterval:2.5
                                                      repeats:YES
                                                        block:^(NSTimer *timer) {
        (void)timer;
        __strong typeof(weakSelf) s = weakSelf;
        if (s) [s probeShadowrocketBridge];
    }];
    [NSRunLoop.mainRunLoop addTimer:self.probeTimer forMode:NSRunLoopCommonModes];
    [self probeShadowrocketBridge];
}

- (void)probeShadowrocketBridge {
    if (self.currentMode != WLOCPiPGuideModeRocketSetup || self.setupCompleted || self.probeInFlight) {
        return;
    }
    self.probeInFlight = YES;
    __weak typeof(self) weakSelf = self;
    [WLOCBridgeClient.shared queryActiveWithCompletion:^(WLOCActiveLocation *active, BOOL hasSaved, NSString *err) {
        (void)active;
        (void)hasSaved;
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        s.probeInFlight = NO;
        if (s.currentMode != WLOCPiPGuideModeRocketSetup || s.setupCompleted) return;

        if (!err) {
            [s.probeTimer invalidate];
            s.probeTimer = nil;
            s.setupCompleted = YES;
            s.setupStepIndex = 3;
            s.setupLiveFooter = pl("✓ Connected! Return to wloc", "✓ 已连通！请切回 wloc");
            [s enqueueCurrentFrame];
            [s scheduleDoneAutoStop];
            return;
        }

        if ([err containsString:@"TLS"] || [err containsString:@"证书"]) {
            if (s.setupStepIndex < 2) {
                s.setupStepIndex = 2;
            }
            s.setupLiveFooter = pl("✓ MITM detected · Install & Trust CA",
                                   "✓ 已检测到 MITM · 还差安装并信任 CA");
        } else if ([err containsString:@"HTTP"] || [err containsString:@"MITM"] || [err containsString:@"拦截"]) {
            if (s.setupStepIndex < 1) {
                s.setupStepIndex = 1;
            }
            s.setupLiveFooter = pl("VPN ON · Enable Apple WLOC & HTTPS Decryption",
                                   "VPN 已连 · 请启用 Apple WLOC 并开 HTTPS Decryption");
        } else {
            s.setupLiveFooter = pl("URL copied · Configure & connect Shadowrocket VPN",
                                   "链接已复制 · 请在 Shadowrocket 配置并开启 VPN");
        }
        [s enqueueCurrentFrame];
    }];
}

#pragma mark - Guide Lifecycle

- (void)startModeMonitors {
    if (self.currentMode == WLOCPiPGuideModeRocketSetup) {
        [self startSetupMonitors];
    } else {
        [self startRefreshMonitors];
    }
}

- (void)handleStartFailureWithMessage:(NSString *)message {
    BOOL shouldOpen = self.pendingOpenTarget && !self.openedTargetOnce;
    BOOL openRocket = self.openShadowrocketMode;
    self.openedTargetOnce = YES;

    [self notifyStatus:message];
    [self cleanupControllerResourcesStoppingPiP:NO];

    if (shouldOpen) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.9 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (openRocket) {
                NSURL *url = [NSURL URLWithString:@"shadowrocket://"];
                if ([UIApplication.sharedApplication canOpenURL:url]) {
                    [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
                }
            } else {
                wloc_open_location_settings();
            }
        });
    }
}

- (void)startInternalWithMode:(WLOCPiPGuideMode)mode
                   targetName:(nullable NSString *)targetName
                   openTarget:(BOOL)openTarget
             openShadowrocket:(BOOL)openRocket {
    if (![self isSupported]) {
        [self notifyStatus:pl("PiP is not supported on this device", "当前设备不支持画中画小窗")];
        if (openTarget) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.9 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                if (openRocket) {
                    NSURL *url = [NSURL URLWithString:@"shadowrocket://"];
                    if ([UIApplication.sharedApplication canOpenURL:url]) {
                        [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
                    }
                } else {
                    wloc_open_location_settings();
                }
            });
        }
        return;
    }

    self.currentMode = mode;
    self.currentTargetName = targetName ?: @"";
    self.setupStepIndex = 0;
    self.setupCompleted = NO;
    self.setupLiveFooter = pl("URL copied · Configure & connect Shadowrocket VPN",
                              "链接已复制 · 请在 Shadowrocket 配置并开启 VPN");
    self.refreshPhase = WLOCRefreshPhaseWaitOff;
    self.countdownRemaining = kFlushCountdownSec;
    self.earlyTurnOnWarning = NO;
    self.pendingOpenTarget = openTarget;
    self.openShadowrocketMode = openRocket;
    self.openedTargetOnce = NO;

    if (self.pipController && self.pipController.isPictureInPictureActive) {
        [self invalidateTimers];
        self.pipStartedAt = CFAbsoluteTimeGetCurrent();
        [self enqueueCurrentFrame];
        [self startHeartbeat];
        [self startModeMonitors];
        if (openTarget) {
            self.openedTargetOnce = YES;
            [self openPendingTargetApp];
        }
        return;
    }

    /* Reset any stale non-active controller before attaching to the active key window */
    [self cleanupControllerResourcesStoppingPiP:NO];
    self.currentMode = mode;
    self.currentTargetName = targetName ?: @"";
    self.setupStepIndex = 0;
    self.setupLiveFooter = pl("URL copied · Configure & connect Shadowrocket VPN",
                              "链接已复制 · 请在 Shadowrocket 配置并开启 VPN");
    self.refreshPhase = WLOCRefreshPhaseWaitOff;
    self.countdownRemaining = kFlushCountdownSec;
    self.earlyTurnOnWarning = NO;
    self.pendingOpenTarget = openTarget;
    self.openShadowrocketMode = openRocket;
    self.openedTargetOnce = NO;

    [self activateAudioSession];

    if (![self ensureControllerAttached]) {
        [self handleStartFailureWithMessage:pl("PiP window not ready — try again",
                                               "小窗尚未就绪，请重试")];
        return;
    }

    self.wantsAutoStart = YES;
    self.startRequested = NO;
    [self enqueueCurrentFrame];
    [self.pipController invalidatePlaybackState];
    [self startHeartbeat];

    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (s) [s tryStartPiPIfDesired];
    });

    self.startRetriesLeft = kStartRetryMaxTicks;
    self.startTimeoutTimer = [NSTimer scheduledTimerWithTimeInterval:0.25 repeats:YES block:^(NSTimer *timer) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) {
            [timer invalidate];
            return;
        }
        if (s.pipActive || (s.pipController && s.pipController.isPictureInPictureActive)) {
            [timer invalidate];
            s.startTimeoutTimer = nil;
            return;
        }
        [s enqueueCurrentFrame];
        if (!s.startRequested && s.pipController.isPictureInPicturePossible) {
            [s tryStartPiPIfDesired];
        }
        s.startRetriesLeft -= 1;
        if (s.startRetriesLeft <= 0) {
            [timer invalidate];
            s.startTimeoutTimer = nil;
            BOOL possible = s.pipController ? s.pipController.isPictureInPicturePossible : NO;
            NSInteger layerStatus = s.sourceView ? (NSInteger)s.sourceView.displayLayer.status : -1;
            NSString *audioNote = s.lastAudioError.length ? [NSString stringWithFormat:@" · audio:%@", s.lastAudioError] : @"";
            NSString *msg = [NSString stringWithFormat:pl(
                "PiP timeout (sup:%d pos:%d req:%d lyr:%ld%@) · Check Settings → General → Picture in Picture",
                "小窗超时（sup:%d pos:%d req:%d lyr:%ld%@）· 请检查 设置 → 通用 → 画中画"),
                (int)[s isSupported], (int)possible, (int)s.startRequested, (long)layerStatus, audioNote];
            [s handleStartFailureWithMessage:msg];
        }
    }];
    [NSRunLoop.mainRunLoop addTimer:self.startTimeoutTimer forMode:NSRunLoopCommonModes];
}

- (void)startGuideWithMode:(WLOCPiPGuideMode)mode
                targetName:(nullable NSString *)targetName
      openLocationSettings:(BOOL)openSettings {
    [self startInternalWithMode:mode
                     targetName:targetName
                     openTarget:openSettings
               openShadowrocket:(mode == WLOCPiPGuideModeRocketSetup)];
}

- (void)startRocketSetupGuideAndOpenShadowrocket:(BOOL)openShadowrocket {
    [self startInternalWithMode:WLOCPiPGuideModeRocketSetup
                     targetName:nil
                     openTarget:openShadowrocket
               openShadowrocket:YES];
}

- (void)stopGuide {
    [self cleanupControllerResourcesStoppingPiP:YES];
}

#pragma mark - Frame Rendering (CVPixelBuffer -> CMSampleBuffer)

- (void)drawRefreshCardInRect:(CGRect)rect {
    BOOL isRestore = (self.currentMode == WLOCPiPGuideModeRestore);
    WLOCRefreshPhase phase = self.refreshPhase;

    UIColor *bg = (phase == WLOCRefreshPhaseDone)
        ? [UIColor colorWithRed:0.06 green:0.20 blue:0.12 alpha:1.0]
        : [UIColor colorWithRed:0.08 green:0.10 blue:0.15 alpha:1.0];
    [bg setFill];
    UIRectFill(rect);

    UIColor *accent = (phase == WLOCRefreshPhaseDone)
        ? [UIColor colorWithRed:0.20 green:0.84 blue:0.42 alpha:1.0]
        : (phase == WLOCRefreshPhaseWaitOn
           ? [UIColor colorWithRed:0.26 green:0.80 blue:0.48 alpha:1.0]
           : (self.earlyTurnOnWarning
              ? [UIColor colorWithRed:1.00 green:0.62 blue:0.15 alpha:1.0]
              : (isRestore
                 ? [UIColor colorWithRed:1.00 green:0.42 blue:0.25 alpha:1.0]
                 : [UIColor colorWithRed:0.18 green:0.55 blue:1.00 alpha:1.0])));

    [accent setFill];
    UIRectFill(CGRectMake(0, 0, rect.size.width, 7));

    UIBezierPath *inner = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(18, 22, rect.size.width - 36, rect.size.height - 40)
                                                     cornerRadius:20];
    [[UIColor colorWithWhite:1.0 alpha:0.06] setFill];
    [inner fill];

    NSString *header = isRestore
        ? pl("wloc · Restore Real GPS", "wloc · 恢复真实定位")
        : pl("wloc · Refresh Guide", "wloc · 刷新定位指引");
    [header drawInRect:CGRectMake(36, 40, 330, 30) withAttributes:@{
        NSFontAttributeName: [UIFont systemFontOfSize:22 weight:UIFontWeightBold],
        NSForegroundColorAttributeName: accent
    }];

    if (self.currentTargetName.length > 0 && !isRestore) {
        NSString *badge = self.currentTargetName;
        if (badge.length > 10) badge = [[badge substringToIndex:10] stringByAppendingString:@"…"];
        NSMutableParagraphStyle *rp = [NSMutableParagraphStyle new];
        rp.alignment = NSTextAlignmentRight;
        [badge drawInRect:CGRectMake(340, 42, 184, 28) withAttributes:@{
            NSFontAttributeName: [UIFont systemFontOfSize:19 weight:UIFontWeightMedium],
            NSForegroundColorAttributeName: [UIColor colorWithWhite:1.0 alpha:0.65],
            NSParagraphStyleAttributeName: rp
        }];
    }

    NSString *mainText = @"";
    NSString *footer = @"";
    CGFloat progress = 0.0;

    switch (phase) {
        case WLOCRefreshPhaseWaitOff:
            mainText = pl("① Turn OFF Location Services", "① 关闭「定位服务」总开关");
            footer = self.earlyTurnOnWarning
                ? pl("Turned ON too early — turn OFF again and wait 7s", "开启太早啦，请重新关闭并保持 7 秒")
                : pl("Waiting for switch OFF · Privacy → Location Services", "等待检测到关闭 · 隐私与安全性 → 定位服务");
            progress = 0.12;
            break;

        case WLOCRefreshPhaseCountdown: {
            NSInteger remain = MAX(0, self.countdownRemaining);
            mainText = [NSString stringWithFormat:pl("② Keep OFF · Wait %lds to flush", "② 已检测到关闭 · 保持 %lds"), (long)remain];
            footer = pl("Do NOT turn back ON until countdown finishes", "倒计时结束前请勿提前打开");
            progress = 0.18 + (CGFloat)(kFlushCountdownSec - remain) / (CGFloat)kFlushCountdownSec * 0.62;
            break;
        }

        case WLOCRefreshPhaseWaitOn:
            mainText = pl("③ Turn ON Location Services now", "③ 请重新打开「定位服务」");
            footer = pl("Cache flushed! Waiting for switch ON…", "缓存已清空！等待检测到重新开启…");
            progress = 0.85;
            break;

        case WLOCRefreshPhaseDone:
            mainText = pl("✓ Refreshed! Check Apple Maps", "✓ 已刷新完成！打开地图查看蓝点");
            footer = pl("Detected ON · PiP will close shortly", "已检测到重新开启 · 小窗即将自动关闭");
            progress = 1.0;
            break;
    }

    [mainText drawInRect:CGRectMake(36, 98, rect.size.width - 72, 44) withAttributes:@{
        NSFontAttributeName: [UIFont systemFontOfSize:29 weight:UIFontWeightHeavy],
        NSForegroundColorAttributeName: UIColor.whiteColor
    }];

    CGRect barBgRect = CGRectMake(36, 162, rect.size.width - 72, 12);
    UIBezierPath *barBg = [UIBezierPath bezierPathWithRoundedRect:barBgRect cornerRadius:6];
    [[UIColor colorWithWhite:1.0 alpha:0.16] setFill];
    [barBg fill];

    CGFloat fillW = MAX(14.0, barBgRect.size.width * MIN(1.0, MAX(0.0, progress)));
    UIBezierPath *barFill = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(barBgRect.origin.x, barBgRect.origin.y, fillW, barBgRect.size.height)
                                                       cornerRadius:6];
    [accent setFill];
    [barFill fill];

    [footer drawInRect:CGRectMake(36, 198, rect.size.width - 72, 30) withAttributes:@{
        NSFontAttributeName: [UIFont systemFontOfSize:19.5 weight:UIFontWeightMedium],
        NSForegroundColorAttributeName: [UIColor colorWithWhite:1.0 alpha:0.78]
    }];
}

- (void)drawRocketSetupCardInRect:(CGRect)rect {
    if (self.setupCompleted) {
        UIColor *bg = [UIColor colorWithRed:0.06 green:0.20 blue:0.12 alpha:1.0];
        [bg setFill];
        UIRectFill(rect);

        UIColor *accent = [UIColor colorWithRed:0.20 green:0.84 blue:0.42 alpha:1.0];
        [accent setFill];
        UIRectFill(CGRectMake(0, 0, rect.size.width, 7));

        UIBezierPath *inner = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(20, 26, rect.size.width - 40, rect.size.height - 52)
                                                         cornerRadius:20];
        [[UIColor colorWithWhite:1.0 alpha:0.07] setFill];
        [inner fill];

        [pl("wloc · Shadowrocket Setup", "wloc · 小火箭配置指引") drawInRect:CGRectMake(40, 48, rect.size.width - 80, 30) withAttributes:@{
            NSFontAttributeName: [UIFont systemFontOfSize:22 weight:UIFontWeightBold],
            NSForegroundColorAttributeName: accent
        }];
        [pl("✓ Shadowrocket Connected! Return to wloc", "✓ 小火箭已连通！切回 wloc 开始定位") drawInRect:CGRectMake(40, 108, rect.size.width - 80, 56) withAttributes:@{
            NSFontAttributeName: [UIFont systemFontOfSize:28 weight:UIFontWeightHeavy],
            NSForegroundColorAttributeName: UIColor.whiteColor
        }];
        [pl("All checks passed · PiP will close shortly", "桥接检测通过 · 小窗即将自动关闭") drawInRect:CGRectMake(40, 188, rect.size.width - 80, 30) withAttributes:@{
            NSFontAttributeName: [UIFont systemFontOfSize:20 weight:UIFontWeightMedium],
            NSForegroundColorAttributeName: [UIColor colorWithWhite:1.0 alpha:0.80]
        }];
        return;
    }

    UIColor *bg = [UIColor colorWithRed:0.08 green:0.10 blue:0.15 alpha:1.0];
    [bg setFill];
    UIRectFill(rect);

    UIColor *accent = [UIColor colorWithRed:0.18 green:0.72 blue:0.86 alpha:1.0];
    [accent setFill];
    UIRectFill(CGRectMake(0, 0, rect.size.width, 7));

    NSString *header = pl("wloc · Shadowrocket Setup", "wloc · 小火箭配置指引");
    [header drawInRect:CGRectMake(24, 18, 390, 28) withAttributes:@{
        NSFontAttributeName: [UIFont systemFontOfSize:21 weight:UIFontWeightBold],
        NSForegroundColorAttributeName: accent
    }];

    NSString *badge = [NSString stringWithFormat:@"%ld / 4", (long)(self.setupStepIndex + 1)];
    NSMutableParagraphStyle *rp = [NSMutableParagraphStyle new];
    rp.alignment = NSTextAlignmentRight;
    [badge drawInRect:CGRectMake(430, 19, 106, 26) withAttributes:@{
        NSFontAttributeName: [UIFont monospacedDigitSystemFontOfSize:19 weight:UIFontWeightSemibold],
        NSForegroundColorAttributeName: [UIColor colorWithWhite:1.0 alpha:0.78],
        NSParagraphStyleAttributeName: rp
    }];

    NSArray<NSString *> *steps = @[
        pl("1. Config → Module → + → Paste URL",
           "1. Config → Module → + → 粘贴模块链接"),
        pl("2. Config → default.conf (ⓘ) → HTTPS Decryption ON",
           "2. Config → default.conf (ⓘ) → 开启 HTTPS Decryption"),
        pl("3. Install CA → Settings → VPN & Device Mgmt",
           "3. 安装 CA → Settings → VPN & Device Mgmt"),
        pl("4. About → Certificate Trust Settings → Trust CA",
           "4. About → Certificate Trust Settings → 信任 CA")
    ];

    CGFloat y = 54.0;
    CGFloat rowH = 44.0;
    for (NSInteger i = 0; i < 4; i++) {
        BOOL active = (i == self.setupStepIndex);
        BOOL done = (i < self.setupStepIndex);

        CGRect rowRect = CGRectMake(20, y, rect.size.width - 40, rowH - 5);
        UIBezierPath *rowBg = [UIBezierPath bezierPathWithRoundedRect:rowRect cornerRadius:10];
        if (active) {
            [[accent colorWithAlphaComponent:0.26] setFill];
            [rowBg fill];
            [accent setStroke];
            rowBg.lineWidth = 1.5;
            [rowBg stroke];
        } else {
            [[UIColor colorWithWhite:1.0 alpha:0.05] setFill];
            [rowBg fill];
        }

        NSString *line = steps[(NSUInteger)i];
        if (done) line = [NSString stringWithFormat:@"✓ %@", line];
        UIColor *fg = active
            ? UIColor.whiteColor
            : (done ? [UIColor colorWithRed:0.35 green:0.86 blue:0.48 alpha:0.9]
                    : [UIColor colorWithWhite:1.0 alpha:0.62]);
        [line drawInRect:CGRectMake(30, y + 8, rect.size.width - 60, 24) withAttributes:@{
            NSFontAttributeName: [UIFont systemFontOfSize:(active ? 17.5 : 16.5)
                                                   weight:(active ? UIFontWeightBold : UIFontWeightMedium)],
            NSForegroundColorAttributeName: fg
        }];
        y += rowH;
    }

    NSString *footer = self.setupLiveFooter.length > 0
        ? self.setupLiveFooter
        : pl("URL copied · Configure & connect Shadowrocket VPN",
             "链接已复制 · 请在 Shadowrocket 配置并开启 VPN");
    [footer drawInRect:CGRectMake(24, 238, rect.size.width - 48, 24) withAttributes:@{
        NSFontAttributeName: [UIFont systemFontOfSize:16.0 weight:UIFontWeightMedium],
        NSForegroundColorAttributeName: [UIColor colorWithWhite:1.0 alpha:0.78]
    }];
}

- (void)enqueueCurrentFrame {
    if (!self.sourceView) return;
    AVSampleBufferDisplayLayer *layer = self.sourceView.displayLayer;

    if (layer.status == AVQueuedSampleBufferRenderingStatusFailed || layer.requiresFlushToResumeDecoding) {
        [layer flush];
    }

    NSDictionary *attrs = @{
        (id)kCVPixelBufferCGImageCompatibilityKey: @YES,
        (id)kCVPixelBufferCGBitmapContextCompatibilityKey: @YES,
        (id)kCVPixelBufferIOSurfacePropertiesKey: @{}
    };
    CVPixelBufferRef pixelBuffer = NULL;
    CVReturn cvRes = CVPixelBufferCreate(kCFAllocatorDefault,
                                         kPiPWidth,
                                         kPiPHeight,
                                         kCVPixelFormatType_32BGRA,
                                         (__bridge CFDictionaryRef)attrs,
                                         &pixelBuffer);
    if (cvRes != kCVReturnSuccess || !pixelBuffer) return;

    CVPixelBufferLockBaseAddress(pixelBuffer, 0);
    void *base = CVPixelBufferGetBaseAddress(pixelBuffer);
    size_t bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer);
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(base,
                                             (size_t)kPiPWidth,
                                             (size_t)kPiPHeight,
                                             8,
                                             bytesPerRow,
                                             colorSpace,
                                             kCGBitmapByteOrder32Little | kCGImageAlphaPremultipliedFirst);
    if (ctx) {
        CGContextTranslateCTM(ctx, 0, (CGFloat)kPiPHeight);
        CGContextScaleCTM(ctx, 1.0, -1.0);
        UIGraphicsPushContext(ctx);
        CGRect rect = CGRectMake(0, 0, (CGFloat)kPiPWidth, (CGFloat)kPiPHeight);
        if (self.currentMode == WLOCPiPGuideModeRocketSetup) {
            [self drawRocketSetupCardInRect:rect];
        } else {
            [self drawRefreshCardInRect:rect];
        }
        UIGraphicsPopContext();
        CGContextRelease(ctx);
    }
    CGColorSpaceRelease(colorSpace);
    CVPixelBufferUnlockBaseAddress(pixelBuffer, 0);

    CMVideoFormatDescriptionRef formatDesc = NULL;
    OSStatus fmtStatus = CMVideoFormatDescriptionCreateForImageBuffer(kCFAllocatorDefault, pixelBuffer, &formatDesc);
    if (fmtStatus != noErr || !formatDesc) {
        CVPixelBufferRelease(pixelBuffer);
        return;
    }

    self.frameCounter += 1;
    CMSampleTimingInfo timing;
    timing.duration = CMTimeMake(1, 30);
    timing.presentationTimeStamp = CMTimeMake(self.frameCounter, 30);
    timing.decodeTimeStamp = kCMTimeInvalid;

    CMSampleBufferRef sampleBuffer = NULL;
    OSStatus sbStatus = CMSampleBufferCreateReadyWithImageBuffer(kCFAllocatorDefault,
                                                                 pixelBuffer,
                                                                 formatDesc,
                                                                 &timing,
                                                                 &sampleBuffer);
    if (sbStatus == noErr && sampleBuffer) {
        CFArrayRef attach = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, true);
        if (attach && CFArrayGetCount(attach) > 0) {
            CFMutableDictionaryRef dict = (CFMutableDictionaryRef)CFArrayGetValueAtIndex(attach, 0);
            CFDictionarySetValue(dict, kCMSampleAttachmentKey_DisplayImmediately, kCFBooleanTrue);
        }
        [layer enqueueSampleBuffer:sampleBuffer];
        CFRelease(sampleBuffer);
    }
    CFRelease(formatDesc);
    CVPixelBufferRelease(pixelBuffer);
}

#pragma mark - AVPictureInPictureControllerDelegate

- (void)pictureInPictureControllerDidStartPictureInPicture:(AVPictureInPictureController *)pictureInPictureController {
    if (pictureInPictureController != self.pipController) return;
    [self.startTimeoutTimer invalidate];
    self.startTimeoutTimer = nil;
    self.wantsAutoStart = NO;
    self.startRequested = NO;
    self.pipActive = YES;
    self.pipStartedAt = CFAbsoluteTimeGetCurrent();
    [self startModeMonitors];
    if (self.pendingOpenTarget && !self.openedTargetOnce) {
        self.openedTargetOnce = YES;
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) s = weakSelf;
            if (s) [s openPendingTargetApp];
        });
    }
}

- (void)pictureInPictureController:(AVPictureInPictureController *)pictureInPictureController
failedToStartPictureInPictureWithError:(NSError *)error {
    if (pictureInPictureController != self.pipController) return;
    NSString *detail = error.localizedDescription ?: @"unknown error";
    NSString *msg = [NSString stringWithFormat:pl("PiP failed: %@", "小窗启动失败：%@"), detail];
    [self handleStartFailureWithMessage:msg];
}

- (void)pictureInPictureControllerDidStopPictureInPicture:(AVPictureInPictureController *)pictureInPictureController {
    if (pictureInPictureController != self.pipController) return;
    [self cleanupControllerResourcesStoppingPiP:NO];
}

#pragma mark - AVPictureInPictureSampleBufferPlaybackDelegate

- (void)pictureInPictureController:(AVPictureInPictureController *)pictureInPictureController
                        setPlaying:(BOOL)playing {
    (void)pictureInPictureController;
    (void)playing;
    if (self.currentMode == WLOCPiPGuideModeRocketSetup &&
        !self.setupCompleted &&
        (CFAbsoluteTimeGetCurrent() - self.pipStartedAt) > 0.6) {
        self.setupStepIndex = (self.setupStepIndex + 1) % 4;
        [self enqueueCurrentFrame];
    }
}

- (CMTimeRange)pictureInPictureControllerTimeRangeForPlayback:(AVPictureInPictureController *)pictureInPictureController {
    (void)pictureInPictureController;
    return CMTimeRangeMake(kCMTimeZero, kCMTimePositiveInfinity);
}

- (BOOL)pictureInPictureControllerIsPlaybackPaused:(AVPictureInPictureController *)pictureInPictureController {
    (void)pictureInPictureController;
    return NO;
}

- (void)pictureInPictureController:(AVPictureInPictureController *)pictureInPictureController
         didTransitionToRenderSize:(CMVideoDimensions)newRenderSize {
    (void)newRenderSize;
    if (pictureInPictureController != self.pipController) return;
    [self enqueueCurrentFrame];
}

- (void)pictureInPictureController:(AVPictureInPictureController *)pictureInPictureController
                    skipByInterval:(CMTime)skipInterval
                 completionHandler:(void (^)(void))completionHandler {
    (void)pictureInPictureController;
    (void)skipInterval;
    if (completionHandler) completionHandler();
}

@end
