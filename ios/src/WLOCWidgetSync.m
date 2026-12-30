#import "WLOCWidgetSync.h"
#import <MapKit/MapKit.h>
#import <UIKit/UIKit.h>
#include <math.h>
#include <objc/message.h>

static NSString *const kWLOCAppGroupID = @"group.com.odddouglas.wloc";
static NSString *const kWLOCStateFileName = @"widget_state.json";
static NSString *const kWLOCMapImageFileName = @"widget_map.png";

static void wloc_reload_widget_timelines(void) {
    Class bridgeClass = NSClassFromString(@"WLOCWidgetBridge");
    SEL reloadSel = NSSelectorFromString(@"reloadAllTimelines");
    if (bridgeClass && [bridgeClass respondsToSelector:reloadSel]) {
        ((void (*)(id, SEL))objc_msgSend)(bridgeClass, reloadSel);
    }
}

static NSURL * _Nullable wloc_widget_container_url(void) {
    return [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:kWLOCAppGroupID];
}

static UIImage *wloc_draw_pin_on_snapshot(UIImage *base, CGPoint point, BOOL isSpoofing, BOOL isDrifted) {
    UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat defaultFormat];
    fmt.scale = base.scale;
    fmt.opaque = YES;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:base.size format:fmt];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        (void)ctx;
        [base drawAtPoint:CGPointZero];

        UIColor *accent = isSpoofing
            ? (isDrifted
                ? [UIColor colorWithRed:1.00 green:0.62 blue:0.16 alpha:1.0]
                : [UIColor colorWithRed:0.16 green:0.84 blue:0.48 alpha:1.0])
            : [UIColor colorWithRed:0.20 green:0.56 blue:1.00 alpha:1.0];

        /* Subtle halo */
        CGFloat haloR = isSpoofing ? 20.0 : 18.0;
        UIBezierPath *halo = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(point.x - haloR, point.y - haloR, haloR * 2.0, haloR * 2.0)];
        [[accent colorWithAlphaComponent:0.25] setFill];
        [halo fill];

        /* White-rimmed dot */
        CGFloat outerR = isSpoofing ? 10.0 : 8.5;
        UIBezierPath *outer = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(point.x - outerR, point.y - outerR, outerR * 2.0, outerR * 2.0)];
        [UIColor.whiteColor setFill];
        [outer fill];

        CGFloat innerR = isSpoofing ? 7.0 : 5.8;
        UIBezierPath *inner = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(point.x - innerR, point.y - innerR, innerR * 2.0, innerR * 2.0)];
        [accent setFill];
        [inner fill];
    }];
}

@implementation WLOCWidgetSync

+ (void)updateWithSpoofing:(BOOL)isSpoofing
                   drifted:(BOOL)isDrifted
                     title:(nullable NSString *)title
                   address:(nullable NSString *)address
              displayCoord:(CLLocationCoordinate2D)displayCoord
                  wgsCoord:(CLLocationCoordinate2D)wgsCoord {
    NSURL *container = wloc_widget_container_url();
    if (!container) return;

    BOOL effectiveDrifted = (isSpoofing && isDrifted);
    NSString *safeTitle = title.length > 0 ? title : (isSpoofing ? @"Spoofed Location" : @"Real GPS");
    NSString *safeAddress = address.length > 0
        ? address
        : (isSpoofing ? [NSString stringWithFormat:@"%.4f, %.4f", wgsCoord.latitude, wgsCoord.longitude]
                      : @"Pass-through · Real GPS");

    NSDictionary *payload = @{
        @"isSpoofing": @(isSpoofing),
        @"isDrifted": @(effectiveDrifted),
        @"title": safeTitle,
        @"address": safeAddress,
        @"latitude": @(wgsCoord.latitude),
        @"longitude": @(wgsCoord.longitude),
        @"updatedAt": @(NSDate.date.timeIntervalSince1970)
    };
    NSData *jsonData = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
    if (jsonData) {
        NSURL *stateURL = [container URLByAppendingPathComponent:kWLOCStateFileName];
        [jsonData writeToURL:stateURL options:NSDataWritingAtomic error:nil];
    }
    wloc_reload_widget_timelines();

    if (!CLLocationCoordinate2DIsValid(displayCoord) ||
        (fabs(displayCoord.latitude) < 1e-6 && fabs(displayCoord.longitude) < 1e-6)) {
        return;
    }

    static double sLastSnapLat = 0.0;
    static double sLastSnapLon = 0.0;
    static BOOL sLastSnapSpoofing = NO;
    static BOOL sLastSnapDrifted = NO;
    static BOOL sHasSnap = NO;
    static BOOL sSnapInFlight = NO;

    BOOL movedFar = !sHasSnap ||
        (fabs(displayCoord.latitude - sLastSnapLat) > 0.0005) ||
        (fabs(displayCoord.longitude - sLastSnapLon) > 0.0005) ||
        (isSpoofing != sLastSnapSpoofing) ||
        (effectiveDrifted != sLastSnapDrifted);
    if (!movedFar || sSnapInFlight) return;

    sSnapInFlight = YES;
    sLastSnapLat = displayCoord.latitude;
    sLastSnapLon = displayCoord.longitude;
    sLastSnapSpoofing = isSpoofing;
    sLastSnapDrifted = effectiveDrifted;
    sHasSnap = YES;

    __block UIBackgroundTaskIdentifier bgTask = UIBackgroundTaskInvalid;
    bgTask = [UIApplication.sharedApplication beginBackgroundTaskWithName:@"wloc.widget.snapshot"
                                                        expirationHandler:^{
        if (bgTask != UIBackgroundTaskInvalid) {
            [UIApplication.sharedApplication endBackgroundTask:bgTask];
            bgTask = UIBackgroundTaskInvalid;
        }
    }];

    MKMapSnapshotOptions *opts = [MKMapSnapshotOptions new];
    opts.region = MKCoordinateRegionMakeWithDistance(displayCoord, 1600, 1600);
    opts.size = CGSizeMake(360, 180);
    opts.scale = 2.0;
    opts.showsBuildings = YES;

    MKMapSnapshotter *snapshotter = [[MKMapSnapshotter alloc] initWithOptions:opts];
    [snapshotter startWithCompletionHandler:^(MKMapSnapshot *snapshot, NSError *error) {
        sSnapInFlight = NO;
        if (!error && snapshot.image) {
            CGPoint pinPoint = [snapshot pointForCoordinate:displayCoord];
            UIImage *finalImg = wloc_draw_pin_on_snapshot(snapshot.image, pinPoint, isSpoofing, effectiveDrifted);
            NSData *pngData = UIImagePNGRepresentation(finalImg);
            if (pngData) {
                NSURL *imgURL = [container URLByAppendingPathComponent:kWLOCMapImageFileName];
                [pngData writeToURL:imgURL options:NSDataWritingAtomic error:nil];
                wloc_reload_widget_timelines();
            }
        }
        if (bgTask != UIBackgroundTaskInvalid) {
            [UIApplication.sharedApplication endBackgroundTask:bgTask];
            bgTask = UIBackgroundTaskInvalid;
        }
    }];
}

@end
