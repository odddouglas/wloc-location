#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

extern NSNotificationName const WLOCFullRestoreReadyForRuleNotification;

typedef NS_ENUM(NSInteger, WLOCPiPGuideMode) {
    WLOCPiPGuideModeApply = 0,
    WLOCPiPGuideModeRestore,
    WLOCPiPGuideModeRocketSetup,
    WLOCPiPGuideModeFullRestore
};

@interface WLOCPiPGuideManager : NSObject

@property(nonatomic, copy, nullable) void (^onStatusMessage)(NSString *message);

+ (instancetype)shared;
+ (void)openLocationServicesSettings;

- (BOOL)isSupported;
- (BOOL)isActive;
- (void)startGuideWithMode:(WLOCPiPGuideMode)mode
                targetName:(nullable NSString *)targetName
      openLocationSettings:(BOOL)openSettings;
- (void)startRocketSetupGuideAndOpenShadowrocket:(BOOL)openShadowrocket;
- (void)startFullRestoreGuide;
- (void)stopGuide;

@end

NS_ASSUME_NONNULL_END
