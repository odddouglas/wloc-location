#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

extern NSNotificationName const WLOCActiveLocationDidChangeNotification;

@interface WLOCActiveLocation : NSObject
@property(nonatomic) double latitude;
@property(nonatomic) double longitude;
@property(nonatomic) NSInteger accuracy;
@property(nonatomic) NSInteger randomRadius;
@property(nonatomic, copy, nullable) NSString *updatedAt;
@end

@interface WLOCParsedLocation : NSObject
@property(nonatomic) double latitude;
@property(nonatomic) double longitude;
@property(nonatomic, copy) NSString *name;
@end

@interface WLOCBridgeClient : NSObject
+ (instancetype)shared;

@property(nonatomic, strong, nullable) WLOCActiveLocation *lastActive;

- (void)queryActiveWithCompletion:(void (^)(WLOCActiveLocation * _Nullable active,
                                              BOOL hasSaved,
                                              NSString * _Nullable errorMessage))completion;

- (void)saveLongitude:(double)longitude
             latitude:(double)latitude
             accuracy:(NSInteger)accuracy
         randomRadius:(NSInteger)randomRadius
           completion:(void (^)(BOOL success, NSString * _Nullable errorMessage))completion;

- (void)clearLocationWithCompletion:(void (^)(BOOL success, NSString * _Nullable errorMessage))completion;

- (void)parseInputText:(NSString *)input
            completion:(void (^)(WLOCParsedLocation * _Nullable parsed,
                                 NSString * _Nullable errorMessage))completion;
@end

NS_ASSUME_NONNULL_END
