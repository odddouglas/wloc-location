#import <Foundation/Foundation.h>
#import <CoreLocation/CoreLocation.h>

NS_ASSUME_NONNULL_BEGIN

@interface WLOCWidgetSync : NSObject

+ (void)updateWithSpoofing:(BOOL)isSpoofing
                   drifted:(BOOL)isDrifted
                     title:(nullable NSString *)title
                   address:(nullable NSString *)address
              displayCoord:(CLLocationCoordinate2D)displayCoord
                  wgsCoord:(CLLocationCoordinate2D)wgsCoord;

@end

NS_ASSUME_NONNULL_END
