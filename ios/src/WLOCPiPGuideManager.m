#import "WLOCPiPGuideManager.h"
#import "WLOCBridgeClient.h"
#import <AVFoundation/AVFoundation.h>
#import <AVKit/AVKit.h>
#import <CoreLocation/CoreLocation.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#include <math.h>
#include <objc/message.h>
#include "localization.h"

static const int kPiPWidth = 560;
static const int kPiPHeight = 280;
static const NSInteger kFlushCountdownSec = 7;
static const NSTimeInterval kAnimFrameInterval = 0.25;   /* 4 FPS smooth vector animation */
static const NSTimeInterval kRefreshSafetyStopSec = 180.0;
static const NSTimeInterval kSetupAutoStopSec = 300.0;
static const NSTimeInterval kReturnToAppDelaySec = 1.0;
static const NSTimeInterval kDoneAutoStopSec = 2.8;
static const NSInteger kStartRetryMaxTicks = 10;

NSNotificationName const WLOCFullRestoreReadyForRuleNotification = @"WLOCFullRestoreReadyForRuleNotification";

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

static CGColorSpaceRef wloc_shared_colorspace(void) {
    static CGColorSpaceRef space = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        space = CGColorSpaceCreateDeviceRGB();
    });
    return space;
}

static void wloc_haptic_medium(void) {
    dispatch_block_t fire = ^{
        UIImpactFeedbackGenerator *gen = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
        [gen prepare];
        [gen impactOccurred];
    };
    if (NSThread.isMainThread) {
        fire();
    } else {
        dispatch_async(dispatch_get_main_queue(), fire);
    }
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

static id _Nullable wloc_default_workspace(void) {
    Class wsClass = NSClassFromString(@"LSApplicationWorkspace");
    SEL defaultSel = NSSelectorFromString(@"defaultWorkspace");
    if (!wsClass || ![wsClass respondsToSelector:defaultSel]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(wsClass, defaultSel);
}

static BOOL wloc_open_sensitive_url(NSString *urlString) {
    NSURL *url = [NSURL URLWithString:urlString];
    if (!url) return NO;
    id workspace = wloc_default_workspace();
    SEL openSel = NSSelectorFromString(@"openSensitiveURL:withOptions:");
    if (!workspace || ![workspace respondsToSelector:openSel]) return NO;
    return ((BOOL (*)(id, SEL, NSURL *, NSDictionary *))objc_msgSend)(workspace, openSel, url, nil);
}

static void wloc_open_settings_candidates(NSArray<NSString *> *candidates, BOOL includeAppSettingsFallback) {
    for (NSString *candidate in candidates) {
        if (wloc_open_sensitive_url(candidate)) {
            if ([candidate containsString:@"&path="]) {
                NSString *retryURL = candidate;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    (void)wloc_open_sensitive_url(retryURL);
                });
            }
            return;
        }
    }
    NSArray<NSString *> *fallback = includeAppSettingsFallback
        ? [candidates arrayByAddingObject:UIApplicationOpenSettingsURLString]
        : candidates;
    wloc_open_url_chain(fallback, 0);
}

static void wloc_open_location_settings(void) {
    wloc_open_settings_candidates(@[
        @"prefs:root=Privacy&path=LOCATION",
        @"App-Prefs:root=Privacy&path=LOCATION",
        @"prefs:root=LOCATION_SERVICES"
    ], YES);
}

static void wloc_open_profile_install_settings(void) {
    wloc_open_settings_candidates(@[
        @"prefs:root=General&path=ManagedConfigurationList",
        @"App-Prefs:root=General&path=ManagedConfigurationList",
        @"prefs:root=General"
    ], NO);
}

static void wloc_open_cert_trust_settings(void) {
    wloc_open_settings_candidates(@[
        @"prefs:root=General&path=About/CERT_TRUST_SETTINGS",
        @"App-Prefs:root=General&path=About/CERT_TRUST_SETTINGS",
        @"prefs:root=General&path=About"
    ], NO);
}

static void wloc_return_to_wloc_app(void) {
    NSString *bundleID = NSBundle.mainBundle.bundleIdentifier;
    if (!bundleID.length) bundleID = @"com.odddouglas.wloc";
    id workspace = wloc_default_workspace();
    SEL openAppSel = NSSelectorFromString(@"openApplicationWithBundleID:");
    if (workspace && [workspace respondsToSelector:openAppSel]) {
        (void)((BOOL (*)(id, SEL, NSString *))objc_msgSend)(workspace, openAppSel, bundleID);
    }
}

#pragma mark - Vector Drawing Helpers

static void wloc_draw_gradient_bg(CGRect rect, UIColor *topColor, UIColor *bottomColor) {
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (!ctx) {
        [topColor setFill];
        UIRectFill(rect);
        return;
    }
    NSArray *colors = @[ (__bridge id)topColor.CGColor, (__bridge id)bottomColor.CGColor ];
    CGFloat locations[2] = { 0.0, 1.0 };
    CGGradientRef grad = CGGradientCreateWithColors(wloc_shared_colorspace(), (__bridge CFArrayRef)colors, locations);
    if (grad) {
        CGContextDrawLinearGradient(ctx, grad, CGPointZero, CGPointMake(rect.size.width, rect.size.height), 0);
        CGGradientRelease(grad);
    }
}

static void wloc_draw_animated_toggle(CGRect rect, BOOL targetOn, NSUInteger tick, UIColor *pulseColor) {
    /* Smooth loop: 0..1 rest, 2..4 transition, 5..7 hold, then repeat */
    NSUInteger phase = tick % 8;
    CGFloat t = 0.0;
    if (phase <= 1) t = 0.0;
    else if (phase == 2) t = 0.35;
    else if (phase == 3) t = 0.72;
    else t = 1.0;

    CGFloat onAmount = targetOn ? t : (1.0 - t);

    /* Pulsing tap indicator ring around the knob */
    CGFloat pulse = (CGFloat)(tick % 4) / 3.0;
    CGFloat knobRadius = (rect.size.height - 10.0) * 0.5;
    CGFloat knobMinX = rect.origin.x + 5.0;
    CGFloat knobMaxX = CGRectGetMaxX(rect) - 5.0 - knobRadius * 2.0;
    CGFloat knobX = knobMinX + (knobMaxX - knobMinX) * onAmount;
    CGPoint knobCenter = CGPointMake(knobX + knobRadius, CGRectGetMidY(rect));

    CGFloat ringRadius = knobRadius + 8.0 + pulse * 18.0;
    UIBezierPath *ring = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(
        knobCenter.x - ringRadius, knobCenter.y - ringRadius, ringRadius * 2.0, ringRadius * 2.0)];
    [[pulseColor colorWithAlphaComponent:(1.0 - pulse) * 0.55] setStroke];
    ring.lineWidth = 3.0;
    [ring stroke];

    /* Track color interpolates gray <-> iOS green */
    CGFloat r = 0.28 + (0.20 - 0.28) * onAmount;
    CGFloat g = 0.30 + (0.78 - 0.30) * onAmount;
    CGFloat b = 0.35 + (0.35 - 0.35) * onAmount;
    UIBezierPath *track = [UIBezierPath bezierPathWithRoundedRect:rect cornerRadius:rect.size.height * 0.5];
    [[UIColor colorWithRed:r green:g blue:b alpha:1.0] setFill];
    [track fill];

    /* Subtle track border */
    [[UIColor colorWithWhite:1.0 alpha:0.20] setStroke];
    track.lineWidth = 1.5;
    [track stroke];

    /* White knob */
    CGRect knobRect = CGRectMake(knobX, rect.origin.y + 5.0, knobRadius * 2.0, knobRadius * 2.0);
    UIBezierPath *knob = [UIBezierPath bezierPathWithOvalInRect:knobRect];
    [UIColor.whiteColor setFill];
    [knob fill];

    /* Small tap dot near knob center when transitioning */
    if (phase >= 1 && phase <= 4) {
        UIBezierPath *dot = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(
            knobCenter.x - 6.0, knobCenter.y - 6.0, 12.0, 12.0)];
        [[pulseColor colorWithAlphaComponent:0.45] setFill];
        [dot fill];
    }
}

static void wloc_draw_plus_paste_anim(CGPoint center, NSUInteger tick, UIColor *accent) {
    CGFloat pulse = (CGFloat)(tick % 4) / 3.0;
    CGFloat ringR = 32.0 + pulse * 18.0;
    UIBezierPath *ring = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(
        center.x - ringR, center.y - ringR, ringR * 2.0, ringR * 2.0)];
    [[accent colorWithAlphaComponent:(1.0 - pulse) * 0.6] setStroke];
    ring.lineWidth = 3.0;
    [ring stroke];

    UIBezierPath *circle = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(
        center.x - 32.0, center.y - 32.0, 64.0, 64.0)];
    [[accent colorWithAlphaComponent:0.22] setFill];
    [circle fill];
    [accent setStroke];
    circle.lineWidth = 2.5;
    [circle stroke];

    /* Crisp white + symbol */
    [UIColor.whiteColor setFill];
    UIBezierPath *h = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(center.x - 15.0, center.y - 3.0, 30.0, 6.0) cornerRadius:3.0];
    UIBezierPath *v = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(center.x - 3.0, center.y - 15.0, 6.0, 30.0) cornerRadius:3.0];
    [h fill];
    [v fill];
}

static void wloc_draw_install_anim(CGPoint center, NSUInteger tick, UIColor *accent) {
    CGFloat bob = sin((double)tick * 0.9) * 6.0;
    /* Rounded profile card base */
    CGRect box = CGRectMake(center.x - 36.0, center.y - 26.0, 72.0, 56.0);
    UIBezierPath *card = [UIBezierPath bezierPathWithRoundedRect:box cornerRadius:12.0];
    [[accent colorWithAlphaComponent:0.20] setFill];
    [card fill];
    [accent setStroke];
    card.lineWidth = 2.5;
    [card stroke];

    /* Animated downward install arrow */
    UIBezierPath *arrow = [UIBezierPath bezierPath];
    CGFloat ay = center.y - 12.0 + bob;
    [arrow moveToPoint:CGPointMake(center.x, ay)];
    [arrow addLineToPoint:CGPointMake(center.x, ay + 24.0)];
    [arrow moveToPoint:CGPointMake(center.x - 10.0, ay + 14.0)];
    [arrow addLineToPoint:CGPointMake(center.x, ay + 24.0)];
    [arrow addLineToPoint:CGPointMake(center.x + 10.0, ay + 14.0)];
    [UIColor.whiteColor setStroke];
    arrow.lineWidth = 4.5;
    arrow.lineCapStyle = kCGLineCapRound;
    arrow.lineJoinStyle = kCGLineJoinRound;
    [arrow stroke];
}

static void wloc_draw_success_check(CGPoint center, NSUInteger tick, UIColor *accent) {
    CGFloat pulse = (CGFloat)(tick % 4) / 3.0;
    CGFloat ringR = 38.0 + pulse * 16.0;
    UIBezierPath *ring = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(
        center.x - ringR, center.y - ringR, ringR * 2.0, ringR * 2.0)];
    [[accent colorWithAlphaComponent:(1.0 - pulse) * 0.55] setStroke];
    ring.lineWidth = 3.0;
    [ring stroke];

    UIBezierPath *circle = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(
        center.x - 36.0, center.y - 36.0, 72.0, 72.0)];
    [accent setFill];
    [circle fill];

    UIBezierPath *check = [UIBezierPath bezierPath];
    [check moveToPoint:CGPointMake(center.x - 16.0, center.y + 1.0)];
    [check addLineToPoint:CGPointMake(center.x - 4.0, center.y + 13.0)];
    [check addLineToPoint:CGPointMake(center.x + 18.0, center.y - 11.0)];
    [UIColor.whiteColor setStroke];
    check.lineWidth = 6.5;
    check.lineCapStyle = kCGLineCapRound;
    check.lineJoinStyle = kCGLineJoinRound;
    [check stroke];
}

static void wloc_draw_remove_profile_anim(CGPoint center, NSUInteger tick, UIColor *accent) {
    CGFloat pulse = (CGFloat)(tick % 4) / 3.0;
    CGFloat ringR = 32.0 + pulse * 18.0;
    UIBezierPath *ring = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(
        center.x - ringR, center.y - ringR, ringR * 2.0, ringR * 2.0)];
    [[accent colorWithAlphaComponent:(1.0 - pulse) * 0.6] setStroke];
    ring.lineWidth = 3.0;
    [ring stroke];

    UIBezierPath *circle = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(
        center.x - 32.0, center.y - 32.0, 64.0, 64.0)];
    [[accent colorWithAlphaComponent:0.22] setFill];
    [circle fill];
    [accent setStroke];
    circle.lineWidth = 2.5;
    [circle stroke];

    [UIColor.whiteColor setFill];
    UIBezierPath *minus = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(center.x - 15.0, center.y - 3.5, 30.0, 7.0) cornerRadius:3.5];
    [minus fill];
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
@property(nonatomic, strong, nullable) NSTimer *animTimer;
@property(nonatomic, strong, nullable) NSTimer *startTimeoutTimer;
@property(nonatomic, strong, nullable) NSTimer *refreshPollTimer;
@property(nonatomic, strong, nullable) NSTimer *countdownTimer;
@property(nonatomic, strong, nullable) NSTimer *probeTimer;
@property(nonatomic) CVPixelBufferPoolRef pixelBufferPool;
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
@property(nonatomic) BOOL fullRestoreCompleted;
@property(nonatomic) BOOL autoJumpedToCertTrust;
@property(nonatomic) BOOL earlyTurnOnWarning;
@property(nonatomic) BOOL didScheduleReturn;
@property(nonatomic) WLOCRefreshPhase refreshPhase;
@property(nonatomic) NSInteger countdownRemaining;
@property(nonatomic) NSUInteger animTick;
@property(nonatomic, copy) NSString *setupLiveFooter;
@property(nonatomic, copy, nullable) NSString *lastAudioError;
@property(nonatomic) NSInteger startRetriesLeft;
@property(nonatomic) NSInteger setupStepIndex;
@property(nonatomic) NSInteger restoreStepIndex;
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

- (void)releasePixelBufferPool {
    if (_pixelBufferPool) {
        CVPixelBufferPoolRelease(_pixelBufferPool);
        _pixelBufferPool = NULL;
    }
}

- (CVPixelBufferPoolRef)ensurePixelBufferPool {
    if (_pixelBufferPool) return _pixelBufferPool;
    NSDictionary *poolAttrs = @{ (id)kCVPixelBufferPoolMinimumBufferCountKey: @3 };
    NSDictionary *bufAttrs = @{
        (id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA),
        (id)kCVPixelBufferWidthKey: @(kPiPWidth),
        (id)kCVPixelBufferHeightKey: @(kPiPHeight),
        (id)kCVPixelBufferCGImageCompatibilityKey: @YES,
        (id)kCVPixelBufferCGBitmapContextCompatibilityKey: @YES,
        (id)kCVPixelBufferIOSurfacePropertiesKey: @{}
    };
    CVPixelBufferPoolCreate(kCFAllocatorDefault,
                            (__bridge CFDictionaryRef)poolAttrs,
                            (__bridge CFDictionaryRef)bufAttrs,
                            &_pixelBufferPool);
    return _pixelBufferPool;
}

- (void)invalidateTimers {
    [self.safetyTimer invalidate];
    self.safetyTimer = nil;
    [self.doneStopTimer invalidate];
    self.doneStopTimer = nil;
    [self.animTimer invalidate];
    self.animTimer = nil;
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
        controller.requiresLinearPlayback = (self.currentMode == WLOCPiPGuideModeApply ||
                                             self.currentMode == WLOCPiPGuideModeRestore);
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
    self.fullRestoreCompleted = NO;
    self.restoreStepIndex = 0;
    self.autoJumpedToCertTrust = NO;
    self.earlyTurnOnWarning = NO;
    self.didScheduleReturn = NO;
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
    [self releasePixelBufferPool];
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
    if (self.currentMode == WLOCPiPGuideModeFullRestore) {
        wloc_open_profile_install_settings();
        return;
    }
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

- (void)scheduleReturnAndClose {
    if (self.didScheduleReturn) return;
    self.didScheduleReturn = YES;
    wloc_haptic_medium();

    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kReturnToAppDelaySec * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (s && s.pipActive) {
            wloc_return_to_wloc_app();
        }
    });

    [self.doneStopTimer invalidate];
    self.doneStopTimer = [NSTimer scheduledTimerWithTimeInterval:kDoneAutoStopSec
                                                         repeats:NO
                                                           block:^(NSTimer *timer) {
        (void)timer;
        __strong typeof(weakSelf) s = weakSelf;
        if (s) [s stopGuide];
    }];
    [NSRunLoop.mainRunLoop addTimer:self.doneStopTimer forMode:NSRunLoopCommonModes];
}

- (void)startAnimationTimer {
    [self.animTimer invalidate];
    __weak typeof(self) weakSelf = self;
    self.animTimer = [NSTimer scheduledTimerWithTimeInterval:kAnimFrameInterval
                                                     repeats:YES
                                                       block:^(NSTimer *timer) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || !s.sourceView) {
            [timer invalidate];
            return;
        }
        s.animTick += 1;
        [s enqueueCurrentFrame];
    }];
    [NSRunLoop.mainRunLoop addTimer:self.animTimer forMode:NSRunLoopCommonModes];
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
                wloc_haptic_medium();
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
                [self scheduleReturnAndClose];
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
            wloc_haptic_medium();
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
    self.fullRestoreCompleted = NO;
    self.restoreStepIndex = 0;
    self.autoJumpedToCertTrust = NO;
    self.setupLiveFooter = pl("URL copied · Tap ▶⏸ / ⏩ to jump to next step",
                              "链接已复制 · 点小窗 ▶⏸ 或 ⏩ 自动跳到下一步");

    __weak typeof(self) weakSelf = self;
    self.safetyTimer = [NSTimer scheduledTimerWithTimeInterval:kSetupAutoStopSec
                                                       repeats:NO
                                                         block:^(NSTimer *timer) {
        (void)timer;
        __strong typeof(weakSelf) s = weakSelf;
        if (s) [s stopGuide];
    }];
    [NSRunLoop.mainRunLoop addTimer:self.safetyTimer forMode:NSRunLoopCommonModes];

    self.probeTimer = [NSTimer scheduledTimerWithTimeInterval:2.0
                                                      repeats:YES
                                                        block:^(NSTimer *timer) {
        (void)timer;
        __strong typeof(weakSelf) s = weakSelf;
        if (s) [s probeShadowrocketBridge];
    }];
    [NSRunLoop.mainRunLoop addTimer:self.probeTimer forMode:NSRunLoopCommonModes];
    [self probeShadowrocketBridge];
}

- (void)advanceSetupStepAndJump {
    if (self.currentMode != WLOCPiPGuideModeRocketSetup || self.setupCompleted) return;
    self.setupStepIndex = (self.setupStepIndex + 1) % 4;
    wloc_haptic_medium();
    [self enqueueCurrentFrame];

    if (self.setupStepIndex == 2) {
        wloc_open_profile_install_settings();
    } else if (self.setupStepIndex == 3) {
        self.autoJumpedToCertTrust = YES;
        wloc_open_cert_trust_settings();
    } else if (self.setupStepIndex == 0) {
        [self openPendingTargetApp];
    }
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
            s.setupLiveFooter = pl("✓ Ready! Returning to wloc…", "✓ 已连通！正在自动返回 wloc…");
            [s enqueueCurrentFrame];
            [s scheduleReturnAndClose];
            return;
        }

        if ([err containsString:@"TLS"] || [err containsString:@"证书"]) {
            BOOL jumping = !s.autoJumpedToCertTrust;
            s.setupStepIndex = 3;
            s.setupLiveFooter = pl("✓ MITM active! Turn ON Shadowrocket CA trust",
                                   "✓ 已检测到 MITM · 请开启 Shadowrocket 信任开关");
            [s enqueueCurrentFrame];
            if (jumping) {
                s.autoJumpedToCertTrust = YES;
                wloc_haptic_medium();
                wloc_open_cert_trust_settings();
            }
        } else if ([err containsString:@"HTTP"] || [err containsString:@"MITM"] || [err containsString:@"拦截"]) {
            if (s.setupStepIndex == 0) {
                s.setupStepIndex = 1;
            }
            s.setupLiveFooter = pl("VPN ON · Enable Apple WLOC & HTTPS Decryption",
                                   "VPN 已开 · 请启用 Apple WLOC 并开启解密");
            [s enqueueCurrentFrame];
        } else {
            s.setupLiveFooter = pl("URL copied · Tap ▶⏸ / ⏩ to jump to next step",
                                   "链接已复制 · 点小窗 ▶⏸ 或 ⏩ 自动跳到下一步");
        }
    }];
}

#pragma mark - Guide Lifecycle

- (void)startFullRestoreMonitors {
    [self.safetyTimer invalidate];
    __weak typeof(self) weakSelf = self;
    self.safetyTimer = [NSTimer scheduledTimerWithTimeInterval:kSetupAutoStopSec
                                                       repeats:NO
                                                         block:^(NSTimer *timer) {
        (void)timer;
        __strong typeof(weakSelf) s = weakSelf;
        if (s) [s stopGuide];
    }];
    [NSRunLoop.mainRunLoop addTimer:self.safetyTimer forMode:NSRunLoopCommonModes];
}

- (void)advanceFullRestoreStepAndJump {
    if (self.currentMode != WLOCPiPGuideModeFullRestore || self.fullRestoreCompleted) return;
    wloc_haptic_medium();
    if (self.restoreStepIndex == 0) {
        self.restoreStepIndex = 1;
        [self enqueueCurrentFrame];
        NSURL *url = [NSURL URLWithString:@"shadowrocket://"];
        if ([UIApplication.sharedApplication canOpenURL:url]) {
            [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
        } else {
            [self notifyStatus:pl("Shadowrocket not found — open it manually to disable WLOC",
                                  "未检测到小火箭，请手动打开并关闭 Apple WLOC")];
        }
        return;
    }
    self.fullRestoreCompleted = YES;
    [self enqueueCurrentFrame];
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter postNotificationName:WLOCFullRestoreReadyForRuleNotification
                                                          object:self];
    });
    [self scheduleReturnAndClose];
}

- (void)startModeMonitors {
    if (self.currentMode == WLOCPiPGuideModeRocketSetup) {
        [self startSetupMonitors];
    } else if (self.currentMode == WLOCPiPGuideModeFullRestore) {
        [self startFullRestoreMonitors];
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

    if (self.pipController && self.pipController.isPictureInPictureActive) {
        [self invalidateTimers];
        self.currentMode = mode;
        self.currentTargetName = targetName ?: @"";
        self.setupStepIndex = 0;
        self.restoreStepIndex = 0;
        self.setupCompleted = NO;
        self.fullRestoreCompleted = NO;
        self.autoJumpedToCertTrust = NO;
        self.setupLiveFooter = pl("URL copied · Tap ▶⏸ / ⏩ to jump to next step",
                                  "链接已复制 · 点小窗 ▶⏸ 或 ⏩ 自动跳到下一步");
        self.refreshPhase = WLOCRefreshPhaseWaitOff;
        self.countdownRemaining = kFlushCountdownSec;
        self.earlyTurnOnWarning = NO;
        self.didScheduleReturn = NO;
        self.pendingOpenTarget = openTarget;
        self.openShadowrocketMode = openRocket;
        self.openedTargetOnce = NO;
        self.pipStartedAt = CFAbsoluteTimeGetCurrent();
        self.pipController.requiresLinearPlayback = (mode == WLOCPiPGuideModeApply ||
                                                     mode == WLOCPiPGuideModeRestore);
        [self enqueueCurrentFrame];
        [self startAnimationTimer];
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
    self.restoreStepIndex = 0;
    self.setupCompleted = NO;
    self.fullRestoreCompleted = NO;
    self.autoJumpedToCertTrust = NO;
    self.setupLiveFooter = pl("URL copied · Tap ▶⏸ / ⏩ to jump to next step",
                              "链接已复制 · 点小窗 ▶⏸ 或 ⏩ 自动跳到下一步");
    self.refreshPhase = WLOCRefreshPhaseWaitOff;
    self.countdownRemaining = kFlushCountdownSec;
    self.earlyTurnOnWarning = NO;
    self.didScheduleReturn = NO;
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
    [self startAnimationTimer];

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

- (void)startFullRestoreGuide {
    [self startInternalWithMode:WLOCPiPGuideModeFullRestore
                     targetName:nil
                     openTarget:YES
               openShadowrocket:NO];
}

- (void)stopGuide {
    [self cleanupControllerResourcesStoppingPiP:YES];
}

#pragma mark - Animated Frame Rendering (CVPixelBufferPool -> CMSampleBuffer)

- (void)drawRefreshCardInRect:(CGRect)rect {
    BOOL isRestore = (self.currentMode == WLOCPiPGuideModeRestore);
    WLOCRefreshPhase phase = self.refreshPhase;

    if (phase == WLOCRefreshPhaseDone) {
        wloc_draw_gradient_bg(rect,
                              [UIColor colorWithRed:0.05 green:0.24 blue:0.15 alpha:1.0],
                              [UIColor colorWithRed:0.03 green:0.13 blue:0.09 alpha:1.0]);
        UIColor *accent = [UIColor colorWithRed:0.18 green:0.86 blue:0.50 alpha:1.0];
        [accent setFill];
        UIRectFill(CGRectMake(0, 0, rect.size.width, 6));

        wloc_draw_success_check(CGPointMake(456, 144), self.animTick, accent);

        [pl("wloc · Refresh Complete", "wloc · 刷新定位完成") drawInRect:CGRectMake(28, 36, 360, 28) withAttributes:@{
            NSFontAttributeName: [UIFont systemFontOfSize:21 weight:UIFontWeightBold],
            NSForegroundColorAttributeName: accent
        }];
        [pl("✓ Refreshed!\nReturning to wloc", "✓ 已刷新完成！\n正在返回 wloc") drawInRect:CGRectMake(28, 86, 356, 98) withAttributes:@{
            NSFontAttributeName: [UIFont systemFontOfSize:34 weight:UIFontWeightHeavy],
            NSForegroundColorAttributeName: UIColor.whiteColor
        }];
        [pl("Open Apple Maps to confirm blue dot", "返回后打开地图确认蓝点位置") drawInRect:CGRectMake(28, 208, 360, 28) withAttributes:@{
            NSFontAttributeName: [UIFont systemFontOfSize:18.5 weight:UIFontWeightMedium],
            NSForegroundColorAttributeName: [UIColor colorWithWhite:1.0 alpha:0.80]
        }];
        return;
    }

    wloc_draw_gradient_bg(rect,
                          [UIColor colorWithRed:0.08 green:0.10 blue:0.16 alpha:1.0],
                          [UIColor colorWithRed:0.04 green:0.06 blue:0.11 alpha:1.0]);

    UIColor *accent = (phase == WLOCRefreshPhaseWaitOn)
        ? [UIColor colorWithRed:0.20 green:0.84 blue:0.52 alpha:1.0]
        : (phase == WLOCRefreshPhaseCountdown
           ? [UIColor colorWithRed:1.00 green:0.80 blue:0.28 alpha:1.0]
           : (self.earlyTurnOnWarning
              ? [UIColor colorWithRed:1.00 green:0.60 blue:0.16 alpha:1.0]
              : (isRestore
                 ? [UIColor colorWithRed:1.00 green:0.42 blue:0.25 alpha:1.0]
                 : [UIColor colorWithRed:0.24 green:0.58 blue:1.00 alpha:1.0])));
    [accent setFill];
    UIRectFill(CGRectMake(0, 0, rect.size.width, 6));

    /* Header row */
    UIBezierPath *dot = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(26, 26, 12, 12)];
    [accent setFill];
    [dot fill];

    NSString *header = isRestore
        ? pl("wloc · Restore Real GPS", "wloc · 恢复真实定位")
        : pl("wloc · Refresh Guide", "wloc · 刷新定位指引");
    [header drawInRect:CGRectMake(46, 20, 320, 28) withAttributes:@{
        NSFontAttributeName: [UIFont systemFontOfSize:20.5 weight:UIFontWeightSemibold],
        NSForegroundColorAttributeName: [UIColor colorWithWhite:1.0 alpha:0.90]
    }];

    NSString *stepBadge = (phase == WLOCRefreshPhaseWaitOff)
        ? @"Step 1 / 3"
        : ((phase == WLOCRefreshPhaseCountdown) ? @"Step 2 / 3" : @"Step 3 / 3");
    NSMutableParagraphStyle *rp = [NSMutableParagraphStyle new];
    rp.alignment = NSTextAlignmentRight;
    [stepBadge drawInRect:CGRectMake(380, 21, 152, 26) withAttributes:@{
        NSFontAttributeName: [UIFont monospacedDigitSystemFontOfSize:19 weight:UIFontWeightBold],
        NSForegroundColorAttributeName: accent,
        NSParagraphStyleAttributeName: rp
    }];

    [[UIColor colorWithWhite:1.0 alpha:0.12] setFill];
    UIRectFill(CGRectMake(26, 56, rect.size.width - 52, 1.5));

    if (phase == WLOCRefreshPhaseCountdown) {
        NSInteger remain = MAX(0, self.countdownRemaining);
        NSString *bigText = [NSString stringWithFormat:@"%lds", (long)remain];
        NSMutableParagraphStyle *cp = [NSMutableParagraphStyle new];
        cp.alignment = NSTextAlignmentCenter;
        [bigText drawInRect:CGRectMake(26, 72, rect.size.width - 52, 84) withAttributes:@{
            NSFontAttributeName: [UIFont monospacedDigitSystemFontOfSize:68 weight:UIFontWeightHeavy],
            NSForegroundColorAttributeName: accent,
            NSParagraphStyleAttributeName: cp
        }];

        CGRect barBgRect = CGRectMake(56, 170, rect.size.width - 112, 12);
        UIBezierPath *barBg = [UIBezierPath bezierPathWithRoundedRect:barBgRect cornerRadius:6];
        [[UIColor colorWithWhite:1.0 alpha:0.16] setFill];
        [barBg fill];

        CGFloat frac = (CGFloat)(kFlushCountdownSec - remain) / (CGFloat)kFlushCountdownSec;
        CGFloat fillW = MAX(16.0, barBgRect.size.width * MIN(1.0, MAX(0.0, frac)));
        UIBezierPath *barFill = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(barBgRect.origin.x, barBgRect.origin.y, fillW, barBgRect.size.height) cornerRadius:6];
        [accent setFill];
        [barFill fill];

        [pl("Keep OFF to flush GPS cache", "保持关闭清缓存 · 请勿提前打开") drawInRect:CGRectMake(26, 202, rect.size.width - 52, 30) withAttributes:@{
            NSFontAttributeName: [UIFont systemFontOfSize:21 weight:UIFontWeightMedium],
            NSForegroundColorAttributeName: [UIColor colorWithWhite:1.0 alpha:0.86],
            NSParagraphStyleAttributeName: cp
        }];
        return;
    }

    BOOL targetOn = (phase == WLOCRefreshPhaseWaitOn);
    NSString *title = targetOn
        ? pl("Turn ON\nLocation Services", "重新打开\n「定位服务」")
        : pl("Turn OFF\nLocation Services", "关闭\n「定位服务」总开关");
    [title drawInRect:CGRectMake(28, 78, 330, 96) withAttributes:@{
        NSFontAttributeName: [UIFont systemFontOfSize:31 weight:UIFontWeightHeavy],
        NSForegroundColorAttributeName: UIColor.whiteColor
    }];

    NSString *sub = targetOn
        ? pl("Cache flushed! Tap switch ON now", "缓存已清空！现在把开关打开")
        : (self.earlyTurnOnWarning
           ? pl("Turned ON too early — turn OFF again", "开太早啦，请重新关掉并保持 7 秒")
           : pl("Tap the green switch to turn it OFF", "点击右侧绿色开关将它关闭"));
    [sub drawInRect:CGRectMake(28, 198, 490, 32) withAttributes:@{
        NSFontAttributeName: [UIFont systemFontOfSize:20 weight:UIFontWeightMedium],
        NSForegroundColorAttributeName: [UIColor colorWithWhite:1.0 alpha:0.82]
    }];

    /* Animated iOS toggle graphic on right */
    wloc_draw_animated_toggle(CGRectMake(388, 108, 128, 68), targetOn, self.animTick, accent);
}

- (void)drawRocketSetupCardInRect:(CGRect)rect {
    if (self.setupCompleted) {
        wloc_draw_gradient_bg(rect,
                              [UIColor colorWithRed:0.05 green:0.24 blue:0.15 alpha:1.0],
                              [UIColor colorWithRed:0.03 green:0.13 blue:0.09 alpha:1.0]);
        UIColor *accent = [UIColor colorWithRed:0.18 green:0.86 blue:0.50 alpha:1.0];
        [accent setFill];
        UIRectFill(CGRectMake(0, 0, rect.size.width, 6));

        wloc_draw_success_check(CGPointMake(456, 144), self.animTick, accent);

        [pl("wloc · Shadowrocket Ready", "wloc · 小火箭配置完成") drawInRect:CGRectMake(28, 36, 360, 28) withAttributes:@{
            NSFontAttributeName: [UIFont systemFontOfSize:21 weight:UIFontWeightBold],
            NSForegroundColorAttributeName: accent
        }];
        [pl("✓ Ready!\nReturning to wloc", "✓ 小火箭已连通！\n正在返回 wloc") drawInRect:CGRectMake(28, 86, 356, 98) withAttributes:@{
            NSFontAttributeName: [UIFont systemFontOfSize:32 weight:UIFontWeightHeavy],
            NSForegroundColorAttributeName: UIColor.whiteColor
        }];
        [pl("All bridge checks passed", "桥接检测全部通过，可以开始定位了") drawInRect:CGRectMake(28, 208, 360, 28) withAttributes:@{
            NSFontAttributeName: [UIFont systemFontOfSize:18.5 weight:UIFontWeightMedium],
            NSForegroundColorAttributeName: [UIColor colorWithWhite:1.0 alpha:0.80]
        }];
        return;
    }

    wloc_draw_gradient_bg(rect,
                          [UIColor colorWithRed:0.08 green:0.10 blue:0.16 alpha:1.0],
                          [UIColor colorWithRed:0.04 green:0.06 blue:0.11 alpha:1.0]);

    UIColor *accent = [UIColor colorWithRed:0.20 green:0.74 blue:0.92 alpha:1.0];
    [accent setFill];
    UIRectFill(CGRectMake(0, 0, rect.size.width, 6));

    /* Header + 4 progress dots */
    NSString *header = [NSString stringWithFormat:pl("wloc · Setup Step %ld/4", "wloc · 小火箭配置 %ld/4"), (long)(self.setupStepIndex + 1)];
    [header drawInRect:CGRectMake(26, 20, 360, 28) withAttributes:@{
        NSFontAttributeName: [UIFont systemFontOfSize:20.5 weight:UIFontWeightBold],
        NSForegroundColorAttributeName: accent
    }];

    CGFloat dotStartX = rect.size.width - 26 - (4 * 14 + 3 * 8);
    for (NSInteger i = 0; i < 4; i++) {
        BOOL active = (i == self.setupStepIndex);
        BOOL done = (i < self.setupStepIndex);
        CGFloat x = dotStartX + i * 22;
        UIBezierPath *d = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(x, 27, 14, 14)];
        UIColor *c = active ? accent : (done ? [UIColor colorWithRed:0.20 green:0.84 blue:0.52 alpha:1.0] : [UIColor colorWithWhite:1.0 alpha:0.22]);
        [c setFill];
        [d fill];
    }

    [[UIColor colorWithWhite:1.0 alpha:0.12] setFill];
    UIRectFill(CGRectMake(26, 56, rect.size.width - 52, 1.5));

    NSString *title = @"";
    NSString *pathHint = @"";
    CGPoint graphicCenter = CGPointMake(452, 134);

    switch (self.setupStepIndex) {
        case 0:
            title = pl("Add Apple WLOC\nModule", "粘贴订阅\nApple WLOC 模块");
            pathHint = @"Config → Module → + → Paste";
            wloc_draw_plus_paste_anim(graphicCenter, self.animTick, accent);
            break;
        case 1:
            title = pl("Enable HTTPS\nDecryption", "开启解密并\n生成/安装 CA");
            pathHint = @"Config → default.conf (ⓘ) → HTTPS Decryption";
            wloc_draw_animated_toggle(CGRectMake(388, 100, 128, 68), YES, self.animTick, accent);
            break;
        case 2:
            title = pl("Install CA\nProfile", "安装 CA\n描述文件");
            pathHint = @"VPN & Device Mgmt → Shadowrocket → Install";
            wloc_draw_install_anim(graphicCenter, self.animTick, accent);
            break;
        default:
            title = pl("Trust CA\nCertificate", "完全信任\nShadowrocket CA");
            pathHint = @"About → Certificate Trust Settings → ON";
            wloc_draw_animated_toggle(CGRectMake(388, 100, 128, 68), YES, self.animTick,
                                      [UIColor colorWithRed:0.20 green:0.84 blue:0.52 alpha:1.0]);
            break;
    }

    [title drawInRect:CGRectMake(28, 76, 344, 86) withAttributes:@{
        NSFontAttributeName: [UIFont systemFontOfSize:30 weight:UIFontWeightHeavy],
        NSForegroundColorAttributeName: UIColor.whiteColor
    }];

    [pathHint drawInRect:CGRectMake(28, 174, 498, 28) withAttributes:@{
        NSFontAttributeName: [UIFont monospacedSystemFontOfSize:16.5 weight:UIFontWeightSemibold],
        NSForegroundColorAttributeName: accent
    }];

    NSString *footer = self.setupLiveFooter.length > 0
        ? self.setupLiveFooter
        : pl("URL copied · Tap ▶⏸ / ⏩ to jump to next step",
             "链接已复制 · 点小窗 ▶⏸ 或 ⏩ 自动跳到下一步");
    [footer drawInRect:CGRectMake(28, 214, 504, 28) withAttributes:@{
        NSFontAttributeName: [UIFont systemFontOfSize:17.5 weight:UIFontWeightMedium],
        NSForegroundColorAttributeName: [UIColor colorWithWhite:1.0 alpha:0.80]
    }];
}

- (void)drawFullRestoreCardInRect:(CGRect)rect {
    if (self.fullRestoreCompleted) {
        wloc_draw_gradient_bg(rect,
                              [UIColor colorWithRed:0.05 green:0.24 blue:0.15 alpha:1.0],
                              [UIColor colorWithRed:0.03 green:0.13 blue:0.09 alpha:1.0]);
        UIColor *accent = [UIColor colorWithRed:0.18 green:0.86 blue:0.50 alpha:1.0];
        [accent setFill];
        UIRectFill(CGRectMake(0, 0, rect.size.width, 6));

        wloc_draw_success_check(CGPointMake(456, 144), self.animTick, accent);

        [pl("wloc · Restore to Stock", "wloc · 恢复原厂配置") drawInRect:CGRectMake(28, 36, 360, 28) withAttributes:@{
            NSFontAttributeName: [UIFont systemFontOfSize:21 weight:UIFontWeightBold],
            NSForegroundColorAttributeName: accent
        }];
        [pl("✓ Cleaned!\nReturning to wloc", "✓ 已清理完成！\n正在返回 wloc") drawInRect:CGRectMake(28, 86, 356, 98) withAttributes:@{
            NSFontAttributeName: [UIFont systemFontOfSize:32 weight:UIFontWeightHeavy],
            NSForegroundColorAttributeName: UIColor.whiteColor
        }];
        [pl("Final step: restore 1014 rule & reboot", "最后一步：恢复 1014 规则并重启") drawInRect:CGRectMake(28, 208, 360, 28) withAttributes:@{
            NSFontAttributeName: [UIFont systemFontOfSize:18.5 weight:UIFontWeightMedium],
            NSForegroundColorAttributeName: [UIColor colorWithWhite:1.0 alpha:0.80]
        }];
        return;
    }

    wloc_draw_gradient_bg(rect,
                          [UIColor colorWithRed:0.10 green:0.09 blue:0.14 alpha:1.0],
                          [UIColor colorWithRed:0.05 green:0.05 blue:0.09 alpha:1.0]);

    BOOL isStep1 = (self.restoreStepIndex == 0);
    UIColor *accent = isStep1
        ? [UIColor colorWithRed:1.00 green:0.36 blue:0.34 alpha:1.0]
        : [UIColor colorWithRed:1.00 green:0.62 blue:0.20 alpha:1.0];
    [accent setFill];
    UIRectFill(CGRectMake(0, 0, rect.size.width, 6));

    NSString *header = [NSString stringWithFormat:pl("wloc · Restore Step %ld/2", "wloc · 恢复原样 %ld/2"), (long)(self.restoreStepIndex + 1)];
    [header drawInRect:CGRectMake(26, 20, 360, 28) withAttributes:@{
        NSFontAttributeName: [UIFont systemFontOfSize:20.5 weight:UIFontWeightBold],
        NSForegroundColorAttributeName: accent
    }];

    CGFloat dotStartX = rect.size.width - 26 - (2 * 14 + 8);
    for (NSInteger i = 0; i < 2; i++) {
        BOOL active = (i == self.restoreStepIndex);
        BOOL done = (i < self.restoreStepIndex);
        CGFloat x = dotStartX + i * 22;
        UIBezierPath *d = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(x, 27, 14, 14)];
        UIColor *c = active ? accent : (done ? [UIColor colorWithRed:0.20 green:0.84 blue:0.52 alpha:1.0] : [UIColor colorWithWhite:1.0 alpha:0.22]);
        [c setFill];
        [d fill];
    }

    [[UIColor colorWithWhite:1.0 alpha:0.12] setFill];
    UIRectFill(CGRectMake(26, 56, rect.size.width - 52, 1.5));

    NSString *title = isStep1
        ? pl("Remove CA\nProfile", "删除 CA\n描述文件")
        : pl("Disable WLOC\n& MITM", "关闭模块\n与 HTTPS 解密");
    NSString *pathHint = isStep1
        ? @"VPN & Device Mgmt → Shadowrocket → Remove"
        : @"Apple WLOC OFF · default.conf → HTTPS Decryption OFF";
    NSString *footer = isStep1
        ? pl("Tap ▶⏸ / ⏩ when removed → jump to Shadowrocket",
             "删完后点小窗 ▶⏸ 或 ⏩ → 自动跳去小火箭")
        : pl("Tap ▶⏸ / ⏩ when done → return to wloc",
             "关完后点小窗 ▶⏸ 或 ⏩ → 自动返回 wloc");

    if (isStep1) {
        wloc_draw_remove_profile_anim(CGPointMake(452, 134), self.animTick, accent);
    } else {
        wloc_draw_animated_toggle(CGRectMake(388, 100, 128, 68), NO, self.animTick, accent);
    }

    [title drawInRect:CGRectMake(28, 76, 344, 86) withAttributes:@{
        NSFontAttributeName: [UIFont systemFontOfSize:30 weight:UIFontWeightHeavy],
        NSForegroundColorAttributeName: UIColor.whiteColor
    }];
    [pathHint drawInRect:CGRectMake(28, 174, 504, 28) withAttributes:@{
        NSFontAttributeName: [UIFont monospacedSystemFontOfSize:15.5 weight:UIFontWeightSemibold],
        NSForegroundColorAttributeName: accent
    }];
    [footer drawInRect:CGRectMake(28, 214, 504, 28) withAttributes:@{
        NSFontAttributeName: [UIFont systemFontOfSize:17.5 weight:UIFontWeightMedium],
        NSForegroundColorAttributeName: [UIColor colorWithWhite:1.0 alpha:0.80]
    }];
}

- (void)enqueueCurrentFrame {
    if (!self.sourceView) return;
    AVSampleBufferDisplayLayer *layer = self.sourceView.displayLayer;

    if (layer.status == AVQueuedSampleBufferRenderingStatusFailed || layer.requiresFlushToResumeDecoding) {
        [layer flush];
    }

    CVPixelBufferRef pixelBuffer = NULL;
    CVPixelBufferPoolRef pool = [self ensurePixelBufferPool];
    CVReturn cvRes = kCVReturnError;
    if (pool) {
        cvRes = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pixelBuffer);
    }
    if (cvRes != kCVReturnSuccess || !pixelBuffer) {
        NSDictionary *attrs = @{
            (id)kCVPixelBufferCGImageCompatibilityKey: @YES,
            (id)kCVPixelBufferCGBitmapContextCompatibilityKey: @YES,
            (id)kCVPixelBufferIOSurfacePropertiesKey: @{}
        };
        cvRes = CVPixelBufferCreate(kCFAllocatorDefault,
                                    kPiPWidth,
                                    kPiPHeight,
                                    kCVPixelFormatType_32BGRA,
                                    (__bridge CFDictionaryRef)attrs,
                                    &pixelBuffer);
    }
    if (cvRes != kCVReturnSuccess || !pixelBuffer) return;

    CVPixelBufferLockBaseAddress(pixelBuffer, 0);
    void *base = CVPixelBufferGetBaseAddress(pixelBuffer);
    size_t bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer);
    CGContextRef ctx = CGBitmapContextCreate(base,
                                             (size_t)kPiPWidth,
                                             (size_t)kPiPHeight,
                                             8,
                                             bytesPerRow,
                                             wloc_shared_colorspace(),
                                             kCGBitmapByteOrder32Little | kCGImageAlphaPremultipliedFirst);
    if (ctx) {
        CGContextTranslateCTM(ctx, 0, (CGFloat)kPiPHeight);
        CGContextScaleCTM(ctx, 1.0, -1.0);
        UIGraphicsPushContext(ctx);
        CGRect rect = CGRectMake(0, 0, (CGFloat)kPiPWidth, (CGFloat)kPiPHeight);
        if (self.currentMode == WLOCPiPGuideModeRocketSetup) {
            [self drawRocketSetupCardInRect:rect];
        } else if (self.currentMode == WLOCPiPGuideModeFullRestore) {
            [self drawFullRestoreCardInRect:rect];
        } else {
            [self drawRefreshCardInRect:rect];
        }
        UIGraphicsPopContext();
        CGContextRelease(ctx);
    }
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
    if ((CFAbsoluteTimeGetCurrent() - self.pipStartedAt) <= 0.6) return;
    if (self.currentMode == WLOCPiPGuideModeRocketSetup && !self.setupCompleted) {
        [self advanceSetupStepAndJump];
    } else if (self.currentMode == WLOCPiPGuideModeFullRestore && !self.fullRestoreCompleted) {
        [self advanceFullRestoreStepAndJump];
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
    if ((CFAbsoluteTimeGetCurrent() - self.pipStartedAt) > 0.4) {
        if (self.currentMode == WLOCPiPGuideModeRocketSetup && !self.setupCompleted) {
            [self advanceSetupStepAndJump];
        } else if (self.currentMode == WLOCPiPGuideModeFullRestore && !self.fullRestoreCompleted) {
            [self advanceFullRestoreStepAndJump];
        }
    }
    if (completionHandler) completionHandler();
}

@end
