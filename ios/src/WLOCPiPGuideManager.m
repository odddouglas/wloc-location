#import "WLOCPiPGuideManager.h"
#import <AVFoundation/AVFoundation.h>
#import <AVKit/AVKit.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#include "localization.h"

static const int kPiPWidth = 560;
static const int kPiPHeight = 240;
static const NSInteger kStep1EndSec = 3;
static const NSInteger kStep2EndSec = 10; /* 7-second cache flush countdown */
static const NSInteger kAutoStopSec = 23;

static NSString *pl(const char *en, const char *zh) {
    return [NSString stringWithUTF8String:wloc_text(en, zh)];
}

static void wloc_open_location_settings(void) {
    NSURL *deep = [NSURL URLWithString:@"App-Prefs:root=Privacy&path=LOCATION"];
    [UIApplication.sharedApplication openURL:deep options:@{} completionHandler:^(BOOL success) {
        if (!success) {
            NSURL *fallback = [NSURL URLWithString:UIApplicationOpenSettingsURLString];
            [UIApplication.sharedApplication openURL:fallback options:@{} completionHandler:nil];
        }
    }];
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

@interface WLOCPiPGuideManager () <AVPictureInPictureControllerDelegate, AVPictureInPictureSampleBufferPlaybackDelegate>
@property(nonatomic, strong, nullable) WLOCSampleBufferView *sourceView;
@property(nonatomic, strong, nullable) AVPictureInPictureController *pipController;
@property(nonatomic, strong, nullable) NSTimer *countdownTimer;
@property(nonatomic, strong, nullable) NSTimer *startRetryTimer;
@property(nonatomic) BOOL pipActive;
@property(nonatomic) BOOL pendingOpenSettings;
@property(nonatomic) BOOL openedSettingsOnce;
@property(nonatomic) NSInteger startRetriesLeft;
@property(nonatomic) NSInteger elapsedSeconds;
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

- (instancetype)init {
    self = [super init];
    if (self) {
        _currentTargetName = @"";
    }
    return self;
}

- (void)dealloc {
    [self invalidateTimers];
}

- (BOOL)isSupported {
    return [AVPictureInPictureController isPictureInPictureSupported];
}

- (BOOL)isActive {
    return self.pipActive;
}

- (void)invalidateTimers {
    [self.countdownTimer invalidate];
    self.countdownTimer = nil;
    [self.startRetryTimer invalidate];
    self.startRetryTimer = nil;
}

- (void)attachToHostView:(UIView *)hostView {
    if (![self isSupported] || !hostView) return;
    if (self.sourceView && self.sourceView.superview == hostView) return;

    [self.sourceView removeFromSuperview];
    WLOCSampleBufferView *sv = [[WLOCSampleBufferView alloc] initWithFrame:CGRectMake(0, 0, 2, 2)];
    sv.alpha = 0.01;
    sv.userInteractionEnabled = NO;
    sv.displayLayer.videoGravity = AVLayerVideoGravityResizeAspect;
    [hostView addSubview:sv];
    self.sourceView = sv;

    [self enqueueFrameForElapsed:0];

    AVPictureInPictureControllerContentSource *source =
        [[AVPictureInPictureControllerContentSource alloc]
            initWithSampleBufferDisplayLayer:sv.displayLayer
                            playbackDelegate:self];
    AVPictureInPictureController *controller =
        [[AVPictureInPictureController alloc] initWithContentSource:source];
    controller.delegate = self;
    controller.requiresLinearPlayback = YES;
    controller.canStartPictureInPictureAutomaticallyFromInline = YES;
    self.pipController = controller;
}

- (void)activateAudioSession {
    AVAudioSession *session = AVAudioSession.sharedInstance;
    [session setCategory:AVAudioSessionCategoryPlayback
             withOptions:AVAudioSessionCategoryOptionMixWithOthers
                   error:nil];
    [session setActive:YES error:nil];
}

- (void)deactivateAudioSession {
    [AVAudioSession.sharedInstance setActive:NO
                                 withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation
                                       error:nil];
}

- (void)startGuideWithMode:(WLOCPiPGuideMode)mode
                targetName:(nullable NSString *)targetName
      openLocationSettings:(BOOL)openSettings {
    if (![self isSupported] || !self.pipController || !self.sourceView) {
        if (openSettings) wloc_open_location_settings();
        return;
    }

    [self invalidateTimers];
    self.currentMode = mode;
    self.currentTargetName = targetName ?: @"";
    self.elapsedSeconds = 0;
    self.pendingOpenSettings = openSettings;
    self.openedSettingsOnce = NO;

    [self activateAudioSession];
    [self enqueueFrameForElapsed:0];

    if (self.pipController.isPictureInPictureActive) {
        [self startCountdownTimer];
        if (openSettings) {
            self.openedSettingsOnce = YES;
            wloc_open_location_settings();
        }
        return;
    }

    if (self.pipController.isPictureInPicturePossible) {
        [self.pipController startPictureInPicture];
        [self startCountdownTimer];
        return;
    }

    /* Wait briefly for AVSampleBufferDisplayLayer to become PiP-ready */
    self.startRetriesLeft = 10;
    __weak typeof(self) weakSelf = self;
    self.startRetryTimer = [NSTimer scheduledTimerWithTimeInterval:0.15 repeats:YES block:^(NSTimer *timer) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) {
            [timer invalidate];
            return;
        }
        [s enqueueFrameForElapsed:0];
        if (s.pipController.isPictureInPicturePossible) {
            [timer invalidate];
            s.startRetryTimer = nil;
            [s.pipController startPictureInPicture];
            [s startCountdownTimer];
            return;
        }
        s.startRetriesLeft--;
        if (s.startRetriesLeft <= 0) {
            [timer invalidate];
            s.startRetryTimer = nil;
            [s deactivateAudioSession];
            if (s.pendingOpenSettings && !s.openedSettingsOnce) {
                s.openedSettingsOnce = YES;
                wloc_open_location_settings();
            }
        }
    }];
    [NSRunLoop.mainRunLoop addTimer:self.startRetryTimer forMode:NSRunLoopCommonModes];
}

- (void)startCountdownTimer {
    [self.countdownTimer invalidate];
    __weak typeof(self) weakSelf = self;
    self.countdownTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *timer) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) {
            [timer invalidate];
            return;
        }
        s.elapsedSeconds++;
        [s enqueueFrameForElapsed:s.elapsedSeconds];
        if (s.elapsedSeconds >= kAutoStopSec) {
            [s stopGuide];
        }
    }];
    [NSRunLoop.mainRunLoop addTimer:self.countdownTimer forMode:NSRunLoopCommonModes];
}

- (void)stopGuide {
    [self invalidateTimers];
    if (self.pipController.isPictureInPictureActive) {
        [self.pipController stopPictureInPicture];
    }
    self.pipActive = NO;
    [self deactivateAudioSession];
}

#pragma mark - Frame Rendering (CVPixelBuffer -> CMSampleBuffer)

- (void)drawGuideCardInRect:(CGRect)rect elapsed:(NSInteger)elapsed {
    /* Dark slate card background */
    UIColor *bg = [UIColor colorWithRed:0.08 green:0.10 blue:0.15 alpha:1.0];
    [bg setFill];
    UIRectFill(rect);

    BOOL isStep1 = (elapsed <= kStep1EndSec);
    BOOL isStep2 = (elapsed > kStep1EndSec && elapsed <= kStep2EndSec);
    BOOL isDone = (elapsed > kStep2EndSec);
    BOOL isRestore = (self.currentMode == WLOCPiPGuideModeRestore);

    UIColor *accent = isDone
        ? [UIColor colorWithRed:0.20 green:0.78 blue:0.35 alpha:1.0]
        : (isRestore
           ? [UIColor colorWithRed:1.00 green:0.42 blue:0.25 alpha:1.0]
           : [UIColor colorWithRed:0.18 green:0.55 blue:1.00 alpha:1.0]);

    /* Top accent bar */
    [accent setFill];
    UIRectFill(CGRectMake(0, 0, rect.size.width, 7));

    /* Subtle inner glow card */
    UIBezierPath *inner = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(18, 22, rect.size.width - 36, rect.size.height - 40)
                                                     cornerRadius:20];
    [[UIColor colorWithWhite:1.0 alpha:0.06] setFill];
    [inner fill];

    /* Header */
    NSString *header = isRestore
        ? pl("wloc · Restore Real GPS", "wloc · 恢复真实定位")
        : pl("wloc · Refresh Guide", "wloc · 刷新定位指引");
    NSDictionary *headerAttrs = @{
        NSFontAttributeName: [UIFont systemFontOfSize:22 weight:UIFontWeightBold],
        NSForegroundColorAttributeName: accent
    };
    [header drawInRect:CGRectMake(36, 36, 330, 30) withAttributes:headerAttrs];

    if (self.currentTargetName.length > 0 && !isRestore) {
        NSString *badge = self.currentTargetName;
        if (badge.length > 10) badge = [[badge substringToIndex:10] stringByAppendingString:@"…"];
        NSMutableParagraphStyle *rp = [NSMutableParagraphStyle new];
        rp.alignment = NSTextAlignmentRight;
        NSDictionary *badgeAttrs = @{
            NSFontAttributeName: [UIFont systemFontOfSize:19 weight:UIFontWeightMedium],
            NSForegroundColorAttributeName: [UIColor colorWithWhite:1.0 alpha:0.65],
            NSParagraphStyleAttributeName: rp
        };
        [badge drawInRect:CGRectMake(340, 38, 184, 28) withAttributes:badgeAttrs];
    }

    /* Main instruction line */
    NSString *mainText = nil;
    CGFloat progress = 0.0;
    if (isStep1) {
        mainText = pl("① Turn OFF Location Services", "① 关闭「定位服务」总开关");
        progress = (CGFloat)(elapsed + 1) / (CGFloat)(kStep1EndSec + 1) * 0.25;
    } else if (isStep2) {
        NSInteger remain = (kStep2EndSec + 1) - elapsed;
        mainText = [NSString stringWithFormat:pl("② Keep OFF · Wait %lds to flush", "② 保持关闭清缓存 · 剩余 %lds"), (long)remain];
        progress = 0.25 + (CGFloat)(elapsed - kStep1EndSec) / (CGFloat)(kStep2EndSec - kStep1EndSec) * 0.70;
    } else {
        mainText = pl("③ Turn ON Location Services ✓", "③ 重新打开「定位服务」✓");
        progress = 1.0;
    }

    NSDictionary *mainAttrs = @{
        NSFontAttributeName: [UIFont systemFontOfSize:29 weight:UIFontWeightHeavy],
        NSForegroundColorAttributeName: UIColor.whiteColor
    };
    [mainText drawInRect:CGRectMake(36, 86, rect.size.width - 72, 42) withAttributes:mainAttrs];

    /* Progress bar */
    CGRect barBgRect = CGRectMake(36, 144, rect.size.width - 72, 12);
    UIBezierPath *barBg = [UIBezierPath bezierPathWithRoundedRect:barBgRect cornerRadius:6];
    [[UIColor colorWithWhite:1.0 alpha:0.16] setFill];
    [barBg fill];

    CGFloat fillW = MAX(14.0, barBgRect.size.width * MIN(1.0, MAX(0.0, progress)));
    UIBezierPath *barFill = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(barBgRect.origin.x, barBgRect.origin.y, fillW, barBgRect.size.height)
                                                       cornerRadius:6];
    [accent setFill];
    [barFill fill];

    /* Footer path hint */
    NSString *footer = isDone
        ? pl("Done · Open Apple Maps to verify blue dot", "已完成 · 打开地图验证蓝点是否切换")
        : pl("Privacy & Security → Location Services", "隐私与安全性 → 定位服务");
    NSDictionary *footerAttrs = @{
        NSFontAttributeName: [UIFont systemFontOfSize:19 weight:UIFontWeightMedium],
        NSForegroundColorAttributeName: [UIColor colorWithWhite:1.0 alpha:0.72]
    };
    [footer drawInRect:CGRectMake(36, 174, rect.size.width - 72, 28) withAttributes:footerAttrs];
}

- (void)enqueueFrameForElapsed:(NSInteger)elapsed {
    if (!self.sourceView) return;
    AVSampleBufferDisplayLayer *layer = self.sourceView.displayLayer;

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
        [self drawGuideCardInRect:CGRectMake(0, 0, (CGFloat)kPiPWidth, (CGFloat)kPiPHeight) elapsed:elapsed];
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

    CMSampleTimingInfo timing;
    timing.duration = kCMTimeInvalid;
    timing.presentationTimeStamp = CMTimeMakeWithSeconds(CFAbsoluteTimeGetCurrent(), 600);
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
        if (layer.status == AVQueuedSampleBufferRenderingStatusFailed) {
            [layer flush];
        }
        [layer enqueueSampleBuffer:sampleBuffer];
        CFRelease(sampleBuffer);
    }
    CFRelease(formatDesc);
    CVPixelBufferRelease(pixelBuffer);
}

#pragma mark - AVPictureInPictureControllerDelegate

- (void)pictureInPictureControllerDidStartPictureInPicture:(AVPictureInPictureController *)pictureInPictureController {
    (void)pictureInPictureController;
    self.pipActive = YES;
    if (self.pendingOpenSettings && !self.openedSettingsOnce) {
        self.openedSettingsOnce = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            wloc_open_location_settings();
        });
    }
}

- (void)pictureInPictureController:(AVPictureInPictureController *)pictureInPictureController
failedToStartPictureInPictureWithError:(NSError *)error {
    (void)pictureInPictureController;
    (void)error;
    self.pipActive = NO;
    [self invalidateTimers];
    [self deactivateAudioSession];
    if (self.pendingOpenSettings && !self.openedSettingsOnce) {
        self.openedSettingsOnce = YES;
        wloc_open_location_settings();
    }
}

- (void)pictureInPictureControllerDidStopPictureInPicture:(AVPictureInPictureController *)pictureInPictureController {
    (void)pictureInPictureController;
    self.pipActive = NO;
    [self invalidateTimers];
    [self deactivateAudioSession];
}

#pragma mark - AVPictureInPictureSampleBufferPlaybackDelegate

- (void)pictureInPictureController:(AVPictureInPictureController *)pictureInPictureController
                        setPlaying:(BOOL)playing {
    (void)pictureInPictureController;
    (void)playing;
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
    (void)pictureInPictureController;
    (void)newRenderSize;
}

- (void)pictureInPictureController:(AVPictureInPictureController *)pictureInPictureController
                    skipByInterval:(CMTime)skipInterval
                 completionHandler:(void (^)(void))completionHandler {
    (void)pictureInPictureController;
    (void)skipInterval;
    if (completionHandler) completionHandler();
}

@end
