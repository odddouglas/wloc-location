#import "WLOCStorage.h"
#include <math.h>
#include <sys/sysctl.h>
#include <time.h>

static NSString *const kFavoritesKey = @"wloc_favorites_v1";
NSNotificationName const WLOCPreferencesDidChangeNotification = @"WLOCPreferencesDidChangeNotification";
static NSString *const kRecentsKey = @"wloc_recents_v1";
static NSString *const kHasConnectedBridgeOnceKey = @"wloc_has_connected_bridge_once";
static NSString *const kAutoConvertKey = @"wloc_auto_convert_china_map_tap";
static NSString *const kLastAccuracyKey = @"wloc_last_accuracy";
static NSString *const kLastRadiusKey = @"wloc_last_random_radius";
static NSString *const kMapLayerKey = @"wloc_map_layer_index";
static NSString *const kAutoShowPiPKey = @"wloc_auto_show_pip_on_apply";
static NSString *const kRuleModActionKey = @"wloc_rule_mod_action";
static NSString *const kRuleModBootSecKey = @"wloc_rule_mod_boot_sec";
static NSString *const kRuleModWallSecKey = @"wloc_rule_mod_wall_sec";

static int64_t wloc_device_boot_time_sec(void) {
    struct timeval boottime;
    size_t size = sizeof(boottime);
    int mib[2] = { CTL_KERN, KERN_BOOTTIME };
    if (sysctl(mib, 2, &boottime, &size, NULL, 0) != 0) {
        return 0;
    }
    return (int64_t)boottime.tv_sec;
}

@implementation WLOCFavorite

- (NSDictionary *)toDictionary {
    return @{
        @"id": self.identifier ?: NSUUID.UUID.UUIDString,
        @"name": self.name ?: @"",
        @"lat": @(self.latitude),
        @"lon": @(self.longitude),
        @"acc": @(self.accuracy),
        @"radius": @(self.randomRadius),
        @"createdAt": @(self.createdAt)
    };
}

+ (nullable instancetype)fromDictionary:(NSDictionary *)dict {
    if (![dict isKindOfClass:NSDictionary.class]) return nil;
    NSNumber *lat = dict[@"lat"];
    NSNumber *lon = dict[@"lon"];
    if (![lat isKindOfClass:NSNumber.class] || ![lon isKindOfClass:NSNumber.class]) return nil;
    WLOCFavorite *fav = [WLOCFavorite new];
    fav.identifier = [dict[@"id"] isKindOfClass:NSString.class] ? dict[@"id"] : NSUUID.UUID.UUIDString;
    fav.name = [dict[@"name"] isKindOfClass:NSString.class] ? dict[@"name"] : @"";
    fav.latitude = lat.doubleValue;
    fav.longitude = lon.doubleValue;
    fav.accuracy = [dict[@"acc"] isKindOfClass:NSNumber.class] ? [dict[@"acc"] integerValue] : 25;
    fav.randomRadius = [dict[@"radius"] isKindOfClass:NSNumber.class] ? [dict[@"radius"] integerValue] : 0;
    fav.createdAt = [dict[@"createdAt"] isKindOfClass:NSNumber.class] ? [dict[@"createdAt"] doubleValue] : 0;
    return fav;
}

@end

@implementation WLOCStorage

+ (instancetype)shared {
    static WLOCStorage *instance;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [WLOCStorage new];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        [NSUserDefaults.standardUserDefaults registerDefaults:@{
            kAutoConvertKey: @YES,
            kLastAccuracyKey: @25,
            kLastRadiusKey: @0,
            kMapLayerKey: @0,
            kAutoShowPiPKey: @YES,
            kHasConnectedBridgeOnceKey: @NO
        }];
    }
    return self;
}

- (BOOL)autoConvertChinaMapTap {
    return [NSUserDefaults.standardUserDefaults boolForKey:kAutoConvertKey];
}

- (void)setAutoConvertChinaMapTap:(BOOL)autoConvertChinaMapTap {
    [NSUserDefaults.standardUserDefaults setBool:autoConvertChinaMapTap forKey:kAutoConvertKey];
}

- (NSInteger)lastAccuracy {
    NSInteger v = [NSUserDefaults.standardUserDefaults integerForKey:kLastAccuracyKey];
    return v > 0 ? v : 25;
}

- (void)setLastAccuracy:(NSInteger)lastAccuracy {
    NSInteger clamped = MAX(1, MIN(5000, lastAccuracy));
    [NSUserDefaults.standardUserDefaults setInteger:clamped forKey:kLastAccuracyKey];
}

- (NSInteger)lastRandomRadius {
    NSInteger v = [NSUserDefaults.standardUserDefaults integerForKey:kLastRadiusKey];
    return MAX(0, v);
}

- (void)setLastRandomRadius:(NSInteger)lastRandomRadius {
    NSInteger clamped = MAX(0, MIN(5000, lastRandomRadius));
    [NSUserDefaults.standardUserDefaults setInteger:clamped forKey:kLastRadiusKey];
}

- (NSInteger)mapLayerIndex {
    NSInteger v = [NSUserDefaults.standardUserDefaults integerForKey:kMapLayerKey];
    return (v >= 0 && v <= 4) ? v : 0;
}

- (void)setMapLayerIndex:(NSInteger)mapLayerIndex {
    NSInteger clamped = MAX(0, MIN(4, mapLayerIndex));
    [NSUserDefaults.standardUserDefaults setInteger:clamped forKey:kMapLayerKey];
}

- (BOOL)autoShowPiPOnApply {
    return [NSUserDefaults.standardUserDefaults boolForKey:kAutoShowPiPKey];
}

- (void)setAutoShowPiPOnApply:(BOOL)autoShowPiPOnApply {
    [NSUserDefaults.standardUserDefaults setBool:autoShowPiPOnApply forKey:kAutoShowPiPKey];
}

- (BOOL)hasConnectedBridgeOnce {
    return [NSUserDefaults.standardUserDefaults boolForKey:kHasConnectedBridgeOnceKey];
}

- (void)setHasConnectedBridgeOnce:(BOOL)hasConnectedBridgeOnce {
    [NSUserDefaults.standardUserDefaults setBool:hasConnectedBridgeOnce forKey:kHasConnectedBridgeOnceKey];
}

- (NSArray<WLOCFavorite *> *)favorites {
    NSArray *raw = [NSUserDefaults.standardUserDefaults arrayForKey:kFavoritesKey];
    if (![raw isKindOfClass:NSArray.class]) return @[];
    NSMutableArray<WLOCFavorite *> *result = [NSMutableArray arrayWithCapacity:raw.count];
    for (id item in raw) {
        WLOCFavorite *fav = [WLOCFavorite fromDictionary:item];
        if (fav) [result addObject:fav];
    }
    return result;
}

- (void)saveFavoritesList:(NSArray<WLOCFavorite *> *)list {
    NSMutableArray<NSDictionary *> *raw = [NSMutableArray arrayWithCapacity:list.count];
    for (WLOCFavorite *fav in list) {
        [raw addObject:[fav toDictionary]];
    }
    [NSUserDefaults.standardUserDefaults setObject:raw forKey:kFavoritesKey];
}

- (BOOL)isFavoritedAtLatitude:(double)latitude longitude:(double)longitude {
    for (WLOCFavorite *fav in self.favorites) {
        if (fabs(fav.latitude - latitude) < 1e-4 && fabs(fav.longitude - longitude) < 1e-4) {
            return YES;
        }
    }
    return NO;
}

- (NSArray<WLOCFavorite *> *)rawRecents {
    NSArray *raw = [NSUserDefaults.standardUserDefaults arrayForKey:kRecentsKey];
    if (![raw isKindOfClass:NSArray.class]) return @[];
    NSMutableArray<WLOCFavorite *> *result = [NSMutableArray arrayWithCapacity:raw.count];
    for (id item in raw) {
        WLOCFavorite *entry = [WLOCFavorite fromDictionary:item];
        if (entry) [result addObject:entry];
    }
    return result;
}

- (void)saveRecentsList:(NSArray<WLOCFavorite *> *)list {
    NSMutableArray<NSDictionary *> *raw = [NSMutableArray arrayWithCapacity:list.count];
    for (WLOCFavorite *item in list) {
        [raw addObject:[item toDictionary]];
    }
    [NSUserDefaults.standardUserDefaults setObject:raw forKey:kRecentsKey];
}

- (void)insertIntoRecentsTop:(WLOCFavorite *)entry {
    if (!entry) return;
    NSMutableArray<WLOCFavorite *> *list = [[self rawRecents] mutableCopy];
    for (NSInteger i = (NSInteger)list.count - 1; i >= 0; i--) {
        WLOCFavorite *item = list[(NSUInteger)i];
        if (fabs(item.latitude - entry.latitude) < 1e-4 && fabs(item.longitude - entry.longitude) < 1e-4) {
            [list removeObjectAtIndex:(NSUInteger)i];
        }
    }
    [list insertObject:entry atIndex:0];
    while (list.count > 5) {
        [list removeLastObject];
    }
    [self saveRecentsList:list];
}

- (void)removeFavoriteAtLatitude:(double)latitude longitude:(double)longitude {
    NSMutableArray<WLOCFavorite *> *list = [self.favorites mutableCopy];
    WLOCFavorite *removed = nil;
    BOOL changed = NO;
    for (NSInteger i = (NSInteger)list.count - 1; i >= 0; i--) {
        WLOCFavorite *fav = list[(NSUInteger)i];
        if (fabs(fav.latitude - latitude) < 1e-4 && fabs(fav.longitude - longitude) < 1e-4) {
            if (!removed) removed = fav;
            [list removeObjectAtIndex:(NSUInteger)i];
            changed = YES;
        }
    }
    if (changed) {
        [self saveFavoritesList:list];
        if (removed) [self insertIntoRecentsTop:removed];
    }
}

- (void)addFavoriteWithName:(NSString *)name
                   latitude:(double)latitude
                  longitude:(double)longitude
                   accuracy:(NSInteger)accuracy
               randomRadius:(NSInteger)randomRadius {
    NSMutableArray<WLOCFavorite *> *list = [self.favorites mutableCopy];
    for (NSInteger i = (NSInteger)list.count - 1; i >= 0; i--) {
        WLOCFavorite *item = list[(NSUInteger)i];
        if (fabs(item.latitude - latitude) < 1e-4 && fabs(item.longitude - longitude) < 1e-4) {
            [list removeObjectAtIndex:(NSUInteger)i];
        }
    }
    WLOCFavorite *fav = [WLOCFavorite new];
    fav.identifier = NSUUID.UUID.UUIDString;
    NSString *trimmed = [name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (trimmed.length > 30) trimmed = [trimmed substringToIndex:30];
    fav.name = trimmed.length > 0 ? trimmed : [NSString stringWithFormat:@"%.4f, %.4f", latitude, longitude];
    fav.latitude = latitude;
    fav.longitude = longitude;
    fav.accuracy = MAX(1, accuracy);
    fav.randomRadius = MAX(0, randomRadius);
    fav.createdAt = NSDate.date.timeIntervalSince1970;
    [list insertObject:fav atIndex:0];
    [self saveFavoritesList:list];
    [self removeRecentAtLatitude:latitude longitude:longitude];
}

- (void)renameFavoriteAtIndex:(NSUInteger)index toName:(NSString *)name {
    NSMutableArray<WLOCFavorite *> *list = [self.favorites mutableCopy];
    if (index >= list.count) return;
    NSString *trimmed = [name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (trimmed.length == 0) return;
    if (trimmed.length > 30) trimmed = [trimmed substringToIndex:30];
    list[index].name = trimmed;
    [self saveFavoritesList:list];
}

- (void)unfavoriteAtIndex:(NSUInteger)index {
    NSMutableArray<WLOCFavorite *> *list = [self.favorites mutableCopy];
    if (index >= list.count) return;
    WLOCFavorite *fav = list[index];
    [list removeObjectAtIndex:index];
    [self saveFavoritesList:list];
    [self insertIntoRecentsTop:fav];
}

- (void)deleteFavoriteAtIndex:(NSUInteger)index {
    NSMutableArray<WLOCFavorite *> *list = [self.favorites mutableCopy];
    if (index < list.count) {
        [list removeObjectAtIndex:index];
        [self saveFavoritesList:list];
    }
}

- (void)clearFavorites {
    [NSUserDefaults.standardUserDefaults removeObjectForKey:kFavoritesKey];
}

- (NSArray<WLOCFavorite *> *)recents {
    NSArray<WLOCFavorite *> *favs = self.favorites;
    NSArray<WLOCFavorite *> *raw = [self rawRecents];
    NSMutableArray<WLOCFavorite *> *result = [NSMutableArray arrayWithCapacity:raw.count];
    for (WLOCFavorite *entry in raw) {
        BOOL isFav = NO;
        for (WLOCFavorite *fav in favs) {
            if (fabs(fav.latitude - entry.latitude) < 1e-4 && fabs(fav.longitude - entry.longitude) < 1e-4) {
                isFav = YES;
                break;
            }
        }
        if (!isFav) [result addObject:entry];
    }
    return result;
}

- (void)addRecentWithName:(NSString *)name
                 latitude:(double)latitude
                longitude:(double)longitude
                 accuracy:(NSInteger)accuracy
             randomRadius:(NSInteger)randomRadius {
    if ([self isFavoritedAtLatitude:latitude longitude:longitude]) {
        return;
    }
    WLOCFavorite *entry = [WLOCFavorite new];
    entry.identifier = NSUUID.UUID.UUIDString;
    NSString *trimmed = [name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (trimmed.length > 30) trimmed = [trimmed substringToIndex:30];
    entry.name = trimmed.length > 0 ? trimmed : [NSString stringWithFormat:@"%.4f, %.4f", latitude, longitude];
    entry.latitude = latitude;
    entry.longitude = longitude;
    entry.accuracy = MAX(1, accuracy);
    entry.randomRadius = MAX(0, randomRadius);
    entry.createdAt = NSDate.date.timeIntervalSince1970;
    [self insertIntoRecentsTop:entry];
}

- (void)favoriteRecentAtIndex:(NSUInteger)index {
    NSArray<WLOCFavorite *> *list = self.recents;
    if (index >= list.count) return;
    WLOCFavorite *entry = list[index];
    [self addFavoriteWithName:entry.name
                     latitude:entry.latitude
                    longitude:entry.longitude
                     accuracy:entry.accuracy
                 randomRadius:entry.randomRadius];
}

- (void)removeRecentAtLatitude:(double)latitude longitude:(double)longitude {
    NSMutableArray<WLOCFavorite *> *list = [[self rawRecents] mutableCopy];
    BOOL changed = NO;
    for (NSInteger i = (NSInteger)list.count - 1; i >= 0; i--) {
        WLOCFavorite *item = list[(NSUInteger)i];
        if (fabs(item.latitude - latitude) < 1e-4 && fabs(item.longitude - longitude) < 1e-4) {
            [list removeObjectAtIndex:(NSUInteger)i];
            changed = YES;
        }
    }
    if (changed) [self saveRecentsList:list];
}

- (void)deleteRecentAtIndex:(NSUInteger)index {
    NSArray<WLOCFavorite *> *list = self.recents;
    if (index < list.count) {
        WLOCFavorite *target = list[index];
        [self removeRecentAtLatitude:target.latitude longitude:target.longitude];
    }
}

- (void)clearRecents {
    [NSUserDefaults.standardUserDefaults removeObjectForKey:kRecentsKey];
}

- (void)markRuleModifiedWithAction:(NSString *)action {
    if (!action.length) return;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    [defaults setObject:action forKey:kRuleModActionKey];
    [defaults setObject:@(wloc_device_boot_time_sec()) forKey:kRuleModBootSecKey];
    [defaults setObject:@((int64_t)time(NULL)) forKey:kRuleModWallSecKey];
}

- (nullable NSString *)pendingRuleRebootAction {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSString *action = [defaults stringForKey:kRuleModActionKey];
    if (!action.length) return nil;
    NSNumber *savedBootObj = [defaults objectForKey:kRuleModBootSecKey];
    NSNumber *savedWallObj = [defaults objectForKey:kRuleModWallSecKey];
    int64_t savedBoot = [savedBootObj isKindOfClass:NSNumber.class] ? savedBootObj.longLongValue : 0;
    int64_t savedWall = [savedWallObj isKindOfClass:NSNumber.class] ? savedWallObj.longLongValue : 0;
    int64_t currentBoot = wloc_device_boot_time_sec();
    if (currentBoot > 0 && savedBoot > 0 &&
        ((currentBoot > savedBoot + 5) || (savedWall > 0 && currentBoot >= savedWall))) {
        [self clearPendingRuleReboot];
        return nil;
    }
    return action;
}

- (void)clearPendingRuleReboot {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    [defaults removeObjectForKey:kRuleModActionKey];
    [defaults removeObjectForKey:kRuleModBootSecKey];
    [defaults removeObjectForKey:kRuleModWallSecKey];
}

@end
