#import "WLOCWidgetSync.h"
#import <MapKit/MapKit.h>
#import <UIKit/UIKit.h>
#include "localization.h"
#include <math.h>
#include <objc/message.h>

static NSString *const kWLOCAppGroupID = @"group.com.odddouglas.wloc";
static NSString *const kWLOCStateFileName = @"widget_state.json";
static NSString *const kWLOCMapImageFileName = @"widget_map.png";

static NSString *ws_loc(const char *en, const char *zh) {
    return [NSString stringWithUTF8String:wloc_text(en, zh)];
}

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

typedef struct {
    double lat;
    double lon;
    BOOL spoofing;
    BOOL drifted;
    BOOL valid;
} WLOCSnapSpec;

static BOOL wloc_snap_spec_differs(WLOCSnapSpec a, WLOCSnapSpec b) {
    if (!a.valid || !b.valid) return YES;
    return (fabs(a.lat - b.lat) > 0.0005) ||
           (fabs(a.lon - b.lon) > 0.0005) ||
           (a.spoofing != b.spoofing) ||
           (a.drifted != b.drifted);
}

static WLOCSnapSpec sCompletedSnap;
static WLOCSnapSpec sInFlightSnap;
static WLOCSnapSpec sPendingSnap;
static BOOL sSnapInFlight = NO;

static void wloc_start_snapshot_on_main(WLOCSnapSpec spec, NSURL *container) {
    sSnapInFlight = YES;
    sInFlightSnap = spec;

    __block UIBackgroundTaskIdentifier bgTask = UIBackgroundTaskInvalid;
    bgTask = [UIApplication.sharedApplication beginBackgroundTaskWithName:@"wloc.widget.snapshot"
                                                        expirationHandler:^{
        if (bgTask != UIBackgroundTaskInvalid) {
            [UIApplication.sharedApplication endBackgroundTask:bgTask];
            bgTask = UIBackgroundTaskInvalid;
        }
    }];

    CLLocationCoordinate2D displayCoord = CLLocationCoordinate2DMake(spec.lat, spec.lon);
    MKMapSnapshotOptions *opts = [MKMapSnapshotOptions new];
    opts.region = MKCoordinateRegionMakeWithDistance(displayCoord, 1600, 1600);
    opts.size = CGSizeMake(360, 180);
    opts.scale = 2.0;
    opts.showsBuildings = YES;

    MKMapSnapshotter *snapshotter = [[MKMapSnapshotter alloc] initWithOptions:opts];
    [snapshotter startWithQueue:dispatch_get_main_queue()
              completionHandler:^(MKMapSnapshot *snapshot, NSError *error) {
        sSnapInFlight = NO;
        sInFlightSnap.valid = NO;
        if (!error && snapshot.image) {
            CGPoint pinPoint = [snapshot pointForCoordinate:displayCoord];
            UIImage *finalImg = wloc_draw_pin_on_snapshot(snapshot.image, pinPoint, spec.spoofing, spec.drifted);
            NSData *pngData = UIImagePNGRepresentation(finalImg);
            if (pngData) {
                NSURL *imgURL = [container URLByAppendingPathComponent:kWLOCMapImageFileName];
                if ([pngData writeToURL:imgURL options:NSDataWritingAtomic error:nil]) {
                    sCompletedSnap = spec;
                    wloc_reload_widget_timelines();
                }
            }
        }
        if (bgTask != UIBackgroundTaskInvalid) {
            [UIApplication.sharedApplication endBackgroundTask:bgTask];
            bgTask = UIBackgroundTaskInvalid;
        }
        if (sPendingSnap.valid) {
            WLOCSnapSpec nextSpec = sPendingSnap;
            sPendingSnap.valid = NO;
            if (wloc_snap_spec_differs(nextSpec, sCompletedSnap)) {
                wloc_start_snapshot_on_main(nextSpec, container);
            }
        }
    }];
}

@implementation WLOCWidgetSync

+ (void)updateWithSpoofing:(BOOL)isSpoofing
                   drifted:(BOOL)isDrifted
                     title:(nullable NSString *)title
                   address:(nullable NSString *)address
              displayCoord:(CLLocationCoordinate2D)displayCoord
                  wgsCoord:(CLLocationCoordinate2D)wgsCoord {
    NSString *titleCopy = [title copy];
    NSString *addressCopy = [address copy];
    dispatch_block_t work = ^{
        NSURL *container = wloc_widget_container_url();
        if (!container) return;

        BOOL effectiveDrifted = (isSpoofing && isDrifted);
        NSString *safeTitle = titleCopy.length > 0
            ? titleCopy
            : (isSpoofing ? ws_loc("Spoofed Location", "虚拟定位") : ws_loc("Real GPS", "真实位置"));
        NSString *safeAddress = addressCopy.length > 0
            ? addressCopy
            : (isSpoofing ? [NSString stringWithFormat:@"%.4f, %.4f", wgsCoord.latitude, wgsCoord.longitude]
                          : ws_loc("Pass-through · Real GPS", "透传模式 · 真实定位"));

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

        WLOCSnapSpec desired = {
            .lat = displayCoord.latitude,
            .lon = displayCoord.longitude,
            .spoofing = isSpoofing,
            .drifted = effectiveDrifted,
            .valid = YES
        };

        if (sSnapInFlight) {
            if (wloc_snap_spec_differs(desired, sInFlightSnap)) {
                sPendingSnap = desired;
            }
            return;
        }

        if (!wloc_snap_spec_differs(desired, sCompletedSnap)) {
            return;
        }

        wloc_start_snapshot_on_main(desired, container);
    };

    if (NSThread.isMainThread) {
        work();
    } else {
        dispatch_async(dispatch_get_main_queue(), work);
    }
}

@end
