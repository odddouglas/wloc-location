#import <UIKit/UIKit.h>
#import <CoreLocation/CoreLocation.h>

NS_ASSUME_NONNULL_BEGIN

@interface WLOCMapViewController : UIViewController
- (void)selectCoordinate:(CLLocationCoordinate2D)wgsCoord
                    name:(nullable NSString *)name
                 address:(nullable NSString *)address;
@end

NS_ASSUME_NONNULL_END
