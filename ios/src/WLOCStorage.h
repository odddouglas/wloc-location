#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

extern NSNotificationName const WLOCPreferencesDidChangeNotification;

@interface WLOCFavorite : NSObject
@property(nonatomic, copy) NSString *identifier;
@property(nonatomic, copy) NSString *name;
@property(nonatomic) double latitude;
@property(nonatomic) double longitude;
@property(nonatomic) NSInteger accuracy;
@property(nonatomic) NSInteger randomRadius;
@property(nonatomic) NSTimeInterval createdAt;

- (NSDictionary *)toDictionary;
+ (nullable instancetype)fromDictionary:(NSDictionary *)dict;
@end

@interface WLOCStorage : NSObject
+ (instancetype)shared;

@property(nonatomic) BOOL autoConvertChinaMapTap;
@property(nonatomic) NSInteger lastAccuracy;
@property(nonatomic) NSInteger lastRandomRadius;
@property(nonatomic) NSInteger mapLayerIndex;
@property(nonatomic) BOOL autoShowPiPOnApply;
@property(nonatomic) BOOL hasConnectedBridgeOnce;

- (NSArray<WLOCFavorite *> *)favorites;
- (BOOL)isFavoritedAtLatitude:(double)latitude longitude:(double)longitude;
- (void)removeFavoriteAtLatitude:(double)latitude longitude:(double)longitude;
- (void)addFavoriteWithName:(NSString *)name
                   latitude:(double)latitude
                  longitude:(double)longitude
                   accuracy:(NSInteger)accuracy
               randomRadius:(NSInteger)randomRadius;
- (void)renameFavoriteAtIndex:(NSUInteger)index toName:(NSString *)name;
- (void)unfavoriteAtIndex:(NSUInteger)index;
- (void)deleteFavoriteAtIndex:(NSUInteger)index;
- (void)clearFavorites;

- (NSArray<WLOCFavorite *> *)recents;
- (void)addRecentWithName:(NSString *)name
                 latitude:(double)latitude
                longitude:(double)longitude
                 accuracy:(NSInteger)accuracy
             randomRadius:(NSInteger)randomRadius;
- (void)favoriteRecentAtIndex:(NSUInteger)index;
- (void)removeRecentAtLatitude:(double)latitude longitude:(double)longitude;
- (void)deleteRecentAtIndex:(NSUInteger)index;
- (void)clearRecents;

- (void)markRuleModifiedWithAction:(NSString *)action;
- (nullable NSString *)pendingRuleRebootAction;
- (void)clearPendingRuleReboot;
@end

NS_ASSUME_NONNULL_END
