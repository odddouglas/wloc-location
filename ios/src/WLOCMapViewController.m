#import "WLOCMapViewController.h"
#import <MapKit/MapKit.h>
#import "WLOCBridgeClient.h"
#import "WLOCPiPGuideManager.h"
#import "WLOCRootRunner.h"
#import "WLOCSetupViewController.h"
#import "WLOCStorage.h"
#import "WLOCWidgetSync.h"
#include "coords.h"
#include "localization.h"
#include <math.h>

static NSString *const kWLOCModuleURL = @"https://raw.githubusercontent.com/odddouglas/wloc-location/refs/heads/main/modules/wloc.module";

static NSString *ml(const char *en, const char *zh) {
    return [NSString stringWithUTF8String:wloc_text(en, zh)];
}

static void wloc_impact_light(void) {
    UIImpactFeedbackGenerator *g = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [g impactOccurred];
}

static void wloc_notify_success(void) {
    UINotificationFeedbackGenerator *g = [UINotificationFeedbackGenerator new];
    [g notificationOccurred:UINotificationFeedbackTypeSuccess];
}

static void wloc_notify_warning(void) {
    UINotificationFeedbackGenerator *g = [UINotificationFeedbackGenerator new];
    [g notificationOccurred:UINotificationFeedbackTypeWarning];
}

static UIView *wloc_glass_container(CGFloat cornerRadius,
                                    UIBlurEffectStyle style,
                                    UIVisualEffectView * __autoreleasing *outBlur) {
    UIView *container = [UIView new];
    container.translatesAutoresizingMaskIntoConstraints = NO;
    container.backgroundColor = UIColor.clearColor;
    container.layer.cornerRadius = cornerRadius;
    container.layer.shadowColor = UIColor.blackColor.CGColor;
    container.layer.shadowOpacity = 0.14f;
    container.layer.shadowOffset = CGSizeMake(0, 4);
    container.layer.shadowRadius = 12.0;

    UIBlurEffect *effect = [UIBlurEffect effectWithStyle:style];
    UIVisualEffectView *blur = [[UIVisualEffectView alloc] initWithEffect:effect];
    blur.translatesAutoresizingMaskIntoConstraints = NO;
    blur.layer.cornerRadius = cornerRadius;
    blur.clipsToBounds = YES;
    [container addSubview:blur];
    [NSLayoutConstraint activateConstraints:@[
        [blur.topAnchor constraintEqualToAnchor:container.topAnchor],
        [blur.bottomAnchor constraintEqualToAnchor:container.bottomAnchor],
        [blur.leadingAnchor constraintEqualToAnchor:container.leadingAnchor],
        [blur.trailingAnchor constraintEqualToAnchor:container.trailingAnchor]
    ]];
    if (outBlur) *outBlur = blur;
    return container;
}

static UIImage *wloc_marker_image(BOOL isActive) {
    CGSize size = CGSizeMake(40, 40);
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        (void)ctx;
        CGRect outer = CGRectInset(CGRectMake(0, 0, size.width, size.height), 3, 3);
        [UIColor.whiteColor setFill];
        [[UIBezierPath bezierPathWithOvalInRect:outer] fill];

        CGRect inner = CGRectInset(outer, 3.5, 3.5);
        UIColor *fillColor = isActive ? UIColor.systemGreenColor : UIColor.systemBlueColor;
        [fillColor setFill];
        [[UIBezierPath bezierPathWithOvalInRect:inner] fill];

        UIImageSymbolConfiguration *symCfg = [UIImageSymbolConfiguration configurationWithPointSize:14 weight:UIImageSymbolWeightSemibold];
        UIImage *sym = [[UIImage systemImageNamed:@"location.fill" withConfiguration:symCfg]
                        imageWithTintColor:UIColor.whiteColor
                             renderingMode:UIImageRenderingModeAlwaysOriginal];
        CGSize s = sym.size;
        [sym drawInRect:CGRectMake((size.width - s.width) * 0.5,
                                   (size.height - s.height) * 0.5,
                                   s.width, s.height)];
    }];
}

static NSString *wloc_format_coord_display(double lat, double lon) {
    NSString *ns = (lat >= 0) ? @"N" : @"S";
    NSString *ew = (lon >= 0) ? @"E" : @"W";
    return [NSString stringWithFormat:@"%.4f° %@, %.4f° %@", fabs(lat), ns, fabs(lon), ew];
}

typedef NS_ENUM(NSInteger, WLOCBridgeState) {
    WLOCBridgeStateChecking = 0,
    WLOCBridgeStateOffline,
    WLOCBridgeStateReady,
    WLOCBridgeStateActive
};

@interface WLOCSearchResult : NSObject
@property(nonatomic, copy) NSString *name;
@property(nonatomic, copy) NSString *address;
@property(nonatomic) double latitude;
@property(nonatomic) double longitude;
@property(nonatomic) BOOL isPureWGS84;
@end

@implementation WLOCSearchResult
@end

static BOOL wloc_contains_cjk(NSString *text) {
    NSUInteger len = text.length;
    for (NSUInteger i = 0; i < len; i++) {
        unichar ch = [text characterAtIndex:i];
        if ((ch >= 0x4E00 && ch <= 0x9FFF) || (ch >= 0x3400 && ch <= 0x4DBF)) {
            return YES;
        }
    }
    return NO;
}

@interface WLOCMapViewController () <MKMapViewDelegate, MKLocalSearchCompleterDelegate, CLLocationManagerDelegate, UITextFieldDelegate, UITableViewDataSource, UITableViewDelegate>

@property(nonatomic, strong) MKMapView *mapView;
@property(nonatomic, strong, nullable) MKTileOverlay *activeTileOverlay;
@property(nonatomic, strong, nullable) MKPointAnnotation *pinAnnotation;
@property(nonatomic, strong, nullable) MKPointAnnotation *activePinAnnotation;
@property(nonatomic, strong) CLLocationManager *locationManager;
@property(nonatomic, strong, nullable) CLLocation *realUserLocation;
@property(nonatomic, strong, nullable) CLLocation *lastWidgetRealGeoLocation;
@property(nonatomic, copy, nullable) NSString *lastWidgetRealTitle;
@property(nonatomic, copy, nullable) NSString *lastWidgetRealAddress;
@property(nonatomic, strong) CLGeocoder *geocoder;

/* Top floating search pill + dropdown */
@property(nonatomic, strong) UITextField *searchField;
@property(nonatomic, strong) UIView *searchDropdownContainer;
@property(nonatomic, strong) UITableView *searchDropdownTable;
@property(nonatomic, strong) MKLocalSearchCompleter *searchCompleter;
@property(nonatomic, strong) NSArray<MKLocalSearchCompletion *> *completerResults;
@property(nonatomic, strong) NSArray<WLOCSearchResult *> *searchResults;

/* Top-left floating status capsule */
@property(nonatomic, strong) UIView *statusDot;
@property(nonatomic, strong) UILabel *statusLabel;
@property(nonatomic) WLOCBridgeState bridgeState;
@property(nonatomic, copy, nullable) NSString *lastBridgeShortReason;
@property(nonatomic) BOOL lastBridgeErrorIsVPNOff;

/* Bottom floating card */
@property(nonatomic, strong) UIView *bottomCardContainer;
@property(nonatomic, strong) UIView *collapsedBar;
@property(nonatomic, strong) UIView *collapsedDot;
@property(nonatomic, strong) UILabel *collapsedTitleLabel;
@property(nonatomic) BOOL cardCollapsed;
@property(nonatomic, strong) UISegmentedControl *modeSegment;
@property(nonatomic, strong) UIView *locatePane;
@property(nonatomic, strong) UIView *favoritesPane;

/* Locate pane */
@property(nonatomic, strong) UILabel *eyebrowLabel;
@property(nonatomic, strong) UILabel *placeTitleLabel;
@property(nonatomic, strong) UILabel *placeAddressLabel;
@property(nonatomic, strong) UIButton *favStarButton;
@property(nonatomic, strong) UIButton *paramsPillButton;
@property(nonatomic, strong) UIButton *coordsPillButton;
@property(nonatomic, strong) UIButton *primaryActionButton;
@property(nonatomic, strong) UIButton *stopButton;
@property(nonatomic) BOOL primaryBusy;
@property(nonatomic) BOOL stopBusy;
@property(nonatomic) BOOL verifyLocationAfterReturn;
@property(nonatomic) NSInteger verifyRetryCount;
@property(nonatomic) NSInteger verifyRetryToken;
@property(nonatomic) BOOL didAutoFocusInitialLocation;
@property(nonatomic) BOOL userDidManuallySelect;

/* Favorites pane */
@property(nonatomic, strong) UILabel *favCountLabel;
@property(nonatomic, strong) UIButton *favClearButton;
@property(nonatomic, strong) UITableView *favoritesTable;
@property(nonatomic, strong) NSArray<WLOCFavorite *> *favoriteItems;
@property(nonatomic, strong) NSArray<WLOCFavorite *> *recentItems;

/* Rule & bridge state */
@property(nonatomic) WLOCRuleStatus trustdStatus;
@property(nonatomic, strong, nullable) WLOCRuleDiagnosis *ruleDiagnosis;
@property(nonatomic) BOOL awaitingRocketSetupReturn;
@property(nonatomic) BOOL hasBecameActiveOnce;

/* Toast */
@property(nonatomic, strong) UIView *toastView;
@property(nonatomic, strong) UILabel *toastLabel;
@property(nonatomic) NSInteger toastToken;

/* Selection state */
@property(nonatomic) BOOL hasSelection;
@property(nonatomic) CLLocationCoordinate2D selectedWGS;
@property(nonatomic, copy) NSString *selectedName;
@property(nonatomic, copy) NSString *selectedAddress;
@property(nonatomic) BOOL pendingLocate;
@property(nonatomic) BOOL pinCurrentlyActiveColor;
@property(nonatomic) NSInteger lastAppliedLayer;

@end

@implementation WLOCMapViewController

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [self.geocoder cancelGeocode];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.selectedName = @"";
    self.selectedAddress = @"";
    self.searchResults = @[];
    self.favoriteItems = @[];
    self.lastAppliedLayer = -1;
    self.geocoder = [CLGeocoder new];

    self.locationManager = [CLLocationManager new];
    self.locationManager.delegate = self;
    self.locationManager.desiredAccuracy = kCLLocationAccuracyHundredMeters;

    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(handleActiveChanged)
                                               name:WLOCActiveLocationDidChangeNotification
                                             object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(handleAppDidBecomeActive)
                                               name:UIApplicationDidBecomeActiveNotification
                                             object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(handleRuleDiagnosisNotification:)
                                               name:WLOCRuleDiagnosisDidChangeNotification
                                             object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(handlePreferencesChanged)
                                               name:WLOCPreferencesDidChangeNotification
                                             object:nil];

    self.searchCompleter = [MKLocalSearchCompleter new];
    self.searchCompleter.delegate = self;
    [self buildMap];
    [self buildTopOverlays];
    [self buildBottomCard];
    [self buildToast];
    __weak typeof(self) pipWeakSelf = self;
    WLOCPiPGuideManager.shared.onStatusMessage = ^(NSString *message) {
        __strong typeof(pipWeakSelf) s = pipWeakSelf;
        if (s) [s showToast:message];
    };

    [self applyMapLayer:WLOCStorage.shared.mapLayerIndex];
    [self updateFavoriteItems];
    [self updateParamsPill];
    [self updateLocatePane];
    [self setBridgeState:WLOCBridgeStateChecking message:nil];
    [self applyTrustdCheckingState];

    /* Start centered near Shenzhen (default coordinate in module) */
    CLLocationCoordinate2D defaultWGS = CLLocationCoordinate2DMake(22.544577, 113.941140);
    [self selectCoordinate:defaultWGS name:ml("Target Location", "默认位置") address:ml("Tap anywhere on map to adjust", "点击地图任意位置重新选点")];

    [self checkTrustdRuleStatusPresentingDecision:NO];
    [self refreshActiveLocation];
    if (self.locationManager.authorizationStatus == kCLAuthorizationStatusAuthorizedWhenInUse ||
        self.locationManager.authorizationStatus == kCLAuthorizationStatusAuthorizedAlways) {
        [self.locationManager requestLocation];
    }
}

#pragma mark - Map Setup

- (void)buildMap {
    self.mapView = [MKMapView new];
    self.mapView.translatesAutoresizingMaskIntoConstraints = NO;
    self.mapView.delegate = self;
    self.mapView.showsUserLocation = YES;
    self.mapView.showsCompass = NO;
    [self.view addSubview:self.mapView];

    [NSLayoutConstraint activateConstraints:@[
        [self.mapView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [self.mapView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [self.mapView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.mapView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor]
    ]];

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleMapTap:)];
    tap.cancelsTouchesInView = NO;
    [self.mapView addGestureRecognizer:tap];
}

- (BOOL)isPureWGSLayer {
    NSInteger idx = WLOCStorage.shared.mapLayerIndex;
    return (idx == 3 || idx == 4);
}

- (void)applyMapLayer:(NSInteger)layerIndex {
    WLOCStorage.shared.mapLayerIndex = layerIndex;
    if (self.activeTileOverlay) {
        [self.mapView removeOverlay:self.activeTileOverlay];
        self.activeTileOverlay = nil;
    }

    switch (layerIndex) {
        case 1:
            self.mapView.mapType = MKMapTypeSatellite;
            break;
        case 2:
            self.mapView.mapType = MKMapTypeHybrid;
            break;
        case 3: {
            self.mapView.mapType = MKMapTypeStandard;
            MKTileOverlay *ov = [[MKTileOverlay alloc] initWithURLTemplate:@"https://tile.openstreetmap.org/{z}/{x}/{y}.png"];
            ov.canReplaceMapContent = YES;
            self.activeTileOverlay = ov;
            [self.mapView addOverlay:ov level:MKOverlayLevelAboveLabels];
            break;
        }
        case 4: {
            self.mapView.mapType = MKMapTypeStandard;
            MKTileOverlay *ov = [[MKTileOverlay alloc] initWithURLTemplate:@"https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}"];
            ov.canReplaceMapContent = YES;
            self.activeTileOverlay = ov;
            [self.mapView addOverlay:ov level:MKOverlayLevelAboveLabels];
            break;
        }
        default:
            self.mapView.mapType = MKMapTypeStandard;
            break;
    }

    if (self.hasSelection && self.lastAppliedLayer != layerIndex) {
        CLLocationCoordinate2D display = [self displayCoordinateForWGS:self.selectedWGS];
        if (self.pinAnnotation) {
            self.pinAnnotation.coordinate = display;
        }
        if (CLLocationCoordinate2DIsValid(display)) {
            [self.mapView setCenterCoordinate:display animated:NO];
        }
    }
    if (self.activePinAnnotation && WLOCBridgeClient.shared.lastActive) {
        WLOCActiveLocation *act = WLOCBridgeClient.shared.lastActive;
        self.activePinAnnotation.coordinate = [self displayCoordinateForWGS:CLLocationCoordinate2DMake(act.latitude, act.longitude)];
    }
    self.lastAppliedLayer = layerIndex;
}

- (CLLocationCoordinate2D)displayCoordinateForWGS:(CLLocationCoordinate2D)wgs {
    if (![self isPureWGSLayer] &&
        WLOCStorage.shared.autoConvertChinaMapTap &&
        !wloc_uses_wgs84_locally(wgs.latitude, wgs.longitude, WLOC_SRC_APPLE)) {
        double gLat = 0.0, gLon = 0.0;
        wloc_wgs84_to_gcj02(wgs.latitude, wgs.longitude, &gLat, &gLon);
        return CLLocationCoordinate2DMake(gLat, gLon);
    }
    return wgs;
}

- (CLLocationCoordinate2D)wgsCoordinateFromMapTap:(CLLocationCoordinate2D)tapCoord {
    if (![self isPureWGSLayer] && WLOCStorage.shared.autoConvertChinaMapTap) {
        double wLat = 0.0, wLon = 0.0;
        wloc_to_wgs84(tapCoord.latitude, tapCoord.longitude, WLOC_SRC_APPLE, &wLat, &wLon);
        return CLLocationCoordinate2DMake(wLat, wLon);
    }
    return tapCoord;
}

#pragma mark - Top Overlays (Search Pill, Dropdown, Status Capsule, Right Toolbar)

- (void)buildTopOverlays {
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;

    /* Search pill */
    UIVisualEffectView *searchBlur = nil;
    UIView *searchContainer = wloc_glass_container(22.0, UIBlurEffectStyleSystemMaterial, &searchBlur);
    [self.view addSubview:searchContainer];

    UIImageSymbolConfiguration *iconCfg = [UIImageSymbolConfiguration configurationWithPointSize:16 weight:UIImageSymbolWeightMedium];
    UIImageView *magIcon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"magnifyingglass" withConfiguration:iconCfg]];
    magIcon.tintColor = UIColor.systemBlueColor;
    magIcon.contentMode = UIViewContentModeScaleAspectFit;
    magIcon.translatesAutoresizingMaskIntoConstraints = NO;

    self.searchField = [UITextField new];
    self.searchField.translatesAutoresizingMaskIntoConstraints = NO;
    self.searchField.placeholder = ml("Search place or paste link/coords", "搜索地点、粘贴链接或 纬度,经度");
    self.searchField.font = [UIFont systemFontOfSize:15];
    self.searchField.returnKeyType = UIReturnKeySearch;
    self.searchField.clearButtonMode = UITextFieldViewModeWhileEditing;
    self.searchField.autocorrectionType = UITextAutocorrectionTypeNo;
    self.searchField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    self.searchField.delegate = self;
    [self.searchField addTarget:self action:@selector(searchTextChanged:) forControlEvents:UIControlEventEditingChanged];

    UIButton *pasteBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    pasteBtn.translatesAutoresizingMaskIntoConstraints = NO;
    pasteBtn.backgroundColor = [UIColor.systemBlueColor colorWithAlphaComponent:0.12];
    pasteBtn.tintColor = UIColor.systemBlueColor;
    pasteBtn.layer.cornerRadius = 16;
    [pasteBtn setImage:[UIImage systemImageNamed:@"doc.on.clipboard" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:14 weight:UIImageSymbolWeightSemibold]]
              forState:UIControlStateNormal];
    [pasteBtn addTarget:self action:@selector(pasteOrManualInput) forControlEvents:UIControlEventTouchUpInside];

    [searchBlur.contentView addSubview:magIcon];
    [searchBlur.contentView addSubview:self.searchField];
    [searchBlur.contentView addSubview:pasteBtn];

    [NSLayoutConstraint activateConstraints:@[
        [searchContainer.topAnchor constraintEqualToAnchor:safe.topAnchor constant:8],
        [searchContainer.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:12],
        [searchContainer.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-12],
        [searchContainer.heightAnchor constraintEqualToConstant:44],

        [magIcon.leadingAnchor constraintEqualToAnchor:searchBlur.contentView.leadingAnchor constant:14],
        [magIcon.centerYAnchor constraintEqualToAnchor:searchBlur.contentView.centerYAnchor],
        [magIcon.widthAnchor constraintEqualToConstant:20],
        [magIcon.heightAnchor constraintEqualToConstant:20],

        [pasteBtn.trailingAnchor constraintEqualToAnchor:searchBlur.contentView.trailingAnchor constant:-6],
        [pasteBtn.centerYAnchor constraintEqualToAnchor:searchBlur.contentView.centerYAnchor],
        [pasteBtn.widthAnchor constraintEqualToConstant:32],
        [pasteBtn.heightAnchor constraintEqualToConstant:32],

        [self.searchField.leadingAnchor constraintEqualToAnchor:magIcon.trailingAnchor constant:8],
        [self.searchField.trailingAnchor constraintEqualToAnchor:pasteBtn.leadingAnchor constant:-6],
        [self.searchField.centerYAnchor constraintEqualToAnchor:searchBlur.contentView.centerYAnchor],
        [self.searchField.heightAnchor constraintEqualToConstant:36]
    ]];

    /* Top-left floating status capsule */
    UIVisualEffectView *statusBlur = nil;
    UIView *statusContainer = wloc_glass_container(16.0, UIBlurEffectStyleSystemMaterial, &statusBlur);
    [self.view addSubview:statusContainer];

    self.statusDot = [UIView new];
    self.statusDot.translatesAutoresizingMaskIntoConstraints = NO;
    self.statusDot.layer.cornerRadius = 4;
    self.statusDot.backgroundColor = UIColor.systemBlueColor;

    self.statusLabel = [UILabel new];
    self.statusLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.statusLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    self.statusLabel.textColor = UIColor.labelColor;
    self.statusLabel.text = ml("Checking", "检测中");

    UIImageView *chev = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.right" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:11 weight:UIImageSymbolWeightSemibold]]];
    chev.tintColor = UIColor.secondaryLabelColor;
    chev.translatesAutoresizingMaskIntoConstraints = NO;

    [statusBlur.contentView addSubview:self.statusDot];
    [statusBlur.contentView addSubview:self.statusLabel];
    [statusBlur.contentView addSubview:chev];

    UITapGestureRecognizer *statusTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(statusCapsuleTapped)];
    [statusContainer addGestureRecognizer:statusTap];

    [NSLayoutConstraint activateConstraints:@[
        [statusContainer.topAnchor constraintEqualToAnchor:searchContainer.bottomAnchor constant:10],
        [statusContainer.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:12],
        [statusContainer.heightAnchor constraintEqualToConstant:32],

        [self.statusDot.leadingAnchor constraintEqualToAnchor:statusBlur.contentView.leadingAnchor constant:12],
        [self.statusDot.centerYAnchor constraintEqualToAnchor:statusBlur.contentView.centerYAnchor],
        [self.statusDot.widthAnchor constraintEqualToConstant:8],
        [self.statusDot.heightAnchor constraintEqualToConstant:8],

        [self.statusLabel.leadingAnchor constraintEqualToAnchor:self.statusDot.trailingAnchor constant:7],
        [self.statusLabel.centerYAnchor constraintEqualToAnchor:statusBlur.contentView.centerYAnchor],

        [chev.leadingAnchor constraintEqualToAnchor:self.statusLabel.trailingAnchor constant:5],
        [chev.trailingAnchor constraintEqualToAnchor:statusBlur.contentView.trailingAnchor constant:-10],
        [chev.centerYAnchor constraintEqualToAnchor:statusBlur.contentView.centerYAnchor]
    ]];

    /* Top-right floating 3-button glass toolbar */
    UIVisualEffectView *barBlur = nil;
    UIView *barContainer = wloc_glass_container(22.0, UIBlurEffectStyleSystemMaterial, &barBlur);
    [self.view addSubview:barContainer];

    UIButton *gearBtn = [self toolbarIconButton:@"gearshape" action:@selector(openSetupSheet)];
    UIButton *layerBtn = [self toolbarIconButton:@"square.3.layers.3d" action:@selector(showLayerPicker:)];
    UIButton *locBtn = [self toolbarIconButton:@"location.fill" action:@selector(locateMe)];

    UIView *sep1 = [self hairlineView];
    UIView *sep2 = [self hairlineView];

    UIStackView *barStack = [[UIStackView alloc] initWithArrangedSubviews:@[gearBtn, sep1, layerBtn, sep2, locBtn]];
    barStack.axis = UILayoutConstraintAxisVertical;
    barStack.alignment = UIStackViewAlignmentFill;
    barStack.translatesAutoresizingMaskIntoConstraints = NO;
    [barBlur.contentView addSubview:barStack];

    [NSLayoutConstraint activateConstraints:@[
        [barContainer.topAnchor constraintEqualToAnchor:searchContainer.bottomAnchor constant:10],
        [barContainer.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-12],
        [barContainer.widthAnchor constraintEqualToConstant:44],

        [barStack.topAnchor constraintEqualToAnchor:barBlur.contentView.topAnchor],
        [barStack.bottomAnchor constraintEqualToAnchor:barBlur.contentView.bottomAnchor],
        [barStack.leadingAnchor constraintEqualToAnchor:barBlur.contentView.leadingAnchor],
        [barStack.trailingAnchor constraintEqualToAnchor:barBlur.contentView.trailingAnchor]
    ]];

    /* Search results dropdown (added above status/toolbar) */
    UIVisualEffectView *dropBlur = nil;
    self.searchDropdownContainer = wloc_glass_container(16.0, UIBlurEffectStyleSystemThickMaterial, &dropBlur);
    self.searchDropdownContainer.hidden = YES;
    [self.view addSubview:self.searchDropdownContainer];

    self.searchDropdownTable = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    self.searchDropdownTable.translatesAutoresizingMaskIntoConstraints = NO;
    self.searchDropdownTable.backgroundColor = UIColor.clearColor;
    self.searchDropdownTable.dataSource = self;
    self.searchDropdownTable.delegate = self;
    self.searchDropdownTable.rowHeight = 52;
    [dropBlur.contentView addSubview:self.searchDropdownTable];

    [NSLayoutConstraint activateConstraints:@[
        [self.searchDropdownContainer.topAnchor constraintEqualToAnchor:searchContainer.bottomAnchor constant:6],
        [self.searchDropdownContainer.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:12],
        [self.searchDropdownContainer.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-12],
        [self.searchDropdownContainer.heightAnchor constraintEqualToConstant:212],

        [self.searchDropdownTable.topAnchor constraintEqualToAnchor:dropBlur.contentView.topAnchor],
        [self.searchDropdownTable.bottomAnchor constraintEqualToAnchor:dropBlur.contentView.bottomAnchor],
        [self.searchDropdownTable.leadingAnchor constraintEqualToAnchor:dropBlur.contentView.leadingAnchor],
        [self.searchDropdownTable.trailingAnchor constraintEqualToAnchor:dropBlur.contentView.trailingAnchor]
    ]];
}

- (UIButton *)toolbarIconButton:(NSString *)symbol action:(SEL)action {
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:16 weight:UIImageSymbolWeightMedium];
    [btn setImage:[UIImage systemImageNamed:symbol withConfiguration:cfg] forState:UIControlStateNormal];
    btn.tintColor = [symbol isEqualToString:@"location.fill"] ? UIColor.systemBlueColor : UIColor.labelColor;
    [btn addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    [btn.heightAnchor constraintEqualToConstant:44].active = YES;
    return btn;
}

- (UIView *)hairlineView {
    UIView *v = [UIView new];
    v.backgroundColor = [UIColor.separatorColor colorWithAlphaComponent:0.45];
    [v.heightAnchor constraintEqualToConstant:0.5].active = YES;
    return v;
}

#pragma mark - Bottom Floating Thick-Material Card

- (void)buildBottomCard {
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    UIVisualEffectView *cardBlur = nil;
    UIView *cardContainer = wloc_glass_container(28.0, UIBlurEffectStyleSystemThickMaterial, &cardBlur);
    self.bottomCardContainer = cardContainer;
    [self.view addSubview:cardContainer];

    /* Grabber (tap or swipe down to collapse) */
    UIView *grabber = [UIView new];
    grabber.backgroundColor = UIColor.tertiaryLabelColor;
    grabber.layer.cornerRadius = 2.5;
    grabber.translatesAutoresizingMaskIntoConstraints = NO;
    [grabber.widthAnchor constraintEqualToConstant:36].active = YES;
    [grabber.heightAnchor constraintEqualToConstant:5].active = YES;

    UIView *grabberWrap = [UIView new];
    grabberWrap.translatesAutoresizingMaskIntoConstraints = NO;
    [grabberWrap addSubview:grabber];
    [NSLayoutConstraint activateConstraints:@[
        [grabber.centerXAnchor constraintEqualToAnchor:grabberWrap.centerXAnchor],
        [grabber.topAnchor constraintEqualToAnchor:grabberWrap.topAnchor constant:6],
        [grabber.bottomAnchor constraintEqualToAnchor:grabberWrap.bottomAnchor constant:-6]
    ]];
    UITapGestureRecognizer *grabTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(toggleCardCollapsed)];
    [grabberWrap addGestureRecognizer:grabTap];

    UISwipeGestureRecognizer *grabSwipeDown = [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(collapseBottomCard)];
    grabSwipeDown.direction = UISwipeGestureRecognizerDirectionDown;
    [grabberWrap addGestureRecognizer:grabSwipeDown];

    UISwipeGestureRecognizer *grabSwipeUp = [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(expandBottomCard)];
    grabSwipeUp.direction = UISwipeGestureRecognizerDirectionUp;
    [grabberWrap addGestureRecognizer:grabSwipeUp];

    /* Collapsed compact bar */
    self.collapsedBar = [UIView new];
    self.collapsedBar.hidden = YES;
    self.collapsedDot = [UIView new];
    self.collapsedDot.translatesAutoresizingMaskIntoConstraints = NO;
    self.collapsedDot.layer.cornerRadius = 4;
    self.collapsedDot.backgroundColor = UIColor.systemBlueColor;
    [self.collapsedDot.widthAnchor constraintEqualToConstant:8].active = YES;
    [self.collapsedDot.heightAnchor constraintEqualToConstant:8].active = YES;

    self.collapsedTitleLabel = [UILabel new];
    self.collapsedTitleLabel.font = [UIFont systemFontOfSize:14.5 weight:UIFontWeightSemibold];
    self.collapsedTitleLabel.textColor = UIColor.labelColor;
    self.collapsedTitleLabel.lineBreakMode = NSLineBreakByTruncatingTail;

    UIImageView *expandIcon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.up" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:13 weight:UIImageSymbolWeightSemibold]]];
    expandIcon.tintColor = UIColor.secondaryLabelColor;
    [expandIcon setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

    UIStackView *cRow = [[UIStackView alloc] initWithArrangedSubviews:@[self.collapsedDot, self.collapsedTitleLabel, expandIcon]];
    cRow.axis = UILayoutConstraintAxisHorizontal;
    cRow.alignment = UIStackViewAlignmentCenter;
    cRow.spacing = 8;
    cRow.translatesAutoresizingMaskIntoConstraints = NO;
    [self.collapsedBar addSubview:cRow];
    [NSLayoutConstraint activateConstraints:@[
        [cRow.topAnchor constraintEqualToAnchor:self.collapsedBar.topAnchor constant:2],
        [cRow.bottomAnchor constraintEqualToAnchor:self.collapsedBar.bottomAnchor constant:-2],
        [cRow.leadingAnchor constraintEqualToAnchor:self.collapsedBar.leadingAnchor],
        [cRow.trailingAnchor constraintEqualToAnchor:self.collapsedBar.trailingAnchor],
        [self.collapsedBar.heightAnchor constraintEqualToConstant:30]
    ]];
    UITapGestureRecognizer *cTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(expandBottomCard)];
    [self.collapsedBar addGestureRecognizer:cTap];
    UISwipeGestureRecognizer *cSwipeUp = [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(expandBottomCard)];
    cSwipeUp.direction = UISwipeGestureRecognizerDirectionUp;
    [self.collapsedBar addGestureRecognizer:cSwipeUp];

    /* 2-Segment Control (Setup is accessible via top-left status capsule & gear icon) */
    self.modeSegment = [[UISegmentedControl alloc] initWithItems:@[
        ml("Locate", "定位"),
        ml("Favorites", "收藏")
    ]];
    self.modeSegment.selectedSegmentIndex = 0;
    [self.modeSegment addTarget:self action:@selector(modeSegmentChanged) forControlEvents:UIControlEventValueChanged];
    [self.modeSegment.heightAnchor constraintEqualToConstant:34].active = YES;
    UISwipeGestureRecognizer *segSwipeDown = [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(collapseBottomCard)];
    segSwipeDown.direction = UISwipeGestureRecognizerDirectionDown;
    [self.modeSegment addGestureRecognizer:segSwipeDown];

    /* Build panes */
    self.locatePane = [self buildLocatePane];
    self.favoritesPane = [self buildFavoritesPane];
    self.favoritesPane.hidden = YES;

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[
        grabberWrap,
        self.collapsedBar,
        self.modeSegment,
        self.locatePane,
        self.favoritesPane
    ]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 12;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [cardBlur.contentView addSubview:stack];

    [NSLayoutConstraint activateConstraints:@[
        [cardContainer.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:12],
        [cardContainer.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-12],
        [cardContainer.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-8],

        [stack.topAnchor constraintEqualToAnchor:cardBlur.contentView.topAnchor constant:10],
        [stack.bottomAnchor constraintEqualToAnchor:cardBlur.contentView.bottomAnchor constant:-14],
        [stack.leadingAnchor constraintEqualToAnchor:cardBlur.contentView.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:cardBlur.contentView.trailingAnchor constant:-16]
    ]];
}

- (UIView *)buildLocatePane {
    self.eyebrowLabel = [UILabel new];
    self.eyebrowLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
    self.eyebrowLabel.textColor = UIColor.secondaryLabelColor;

    self.placeTitleLabel = [UILabel new];
    self.placeTitleLabel.font = [UIFont systemFontOfSize:20 weight:UIFontWeightBold];
    self.placeTitleLabel.textColor = UIColor.labelColor;
    self.placeTitleLabel.numberOfLines = 1;

    self.placeAddressLabel = [UILabel new];
    self.placeAddressLabel.font = [UIFont systemFontOfSize:13];
    self.placeAddressLabel.textColor = UIColor.secondaryLabelColor;
    self.placeAddressLabel.numberOfLines = 1;

    UIStackView *titleCol = [[UIStackView alloc] initWithArrangedSubviews:@[
        self.eyebrowLabel,
        self.placeTitleLabel,
        self.placeAddressLabel
    ]];
    titleCol.axis = UILayoutConstraintAxisVertical;
    titleCol.spacing = 2;

    self.favStarButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.favStarButton.translatesAutoresizingMaskIntoConstraints = NO;
    self.favStarButton.backgroundColor = [UIColor.systemBlueColor colorWithAlphaComponent:0.12];
    self.favStarButton.tintColor = UIColor.systemBlueColor;
    self.favStarButton.layer.cornerRadius = 20;
    [self.favStarButton setImage:[UIImage systemImageNamed:@"star"] forState:UIControlStateNormal];
    [self.favStarButton addTarget:self action:@selector(toggleFavorite) forControlEvents:UIControlEventTouchUpInside];
    [self.favStarButton.widthAnchor constraintEqualToConstant:40].active = YES;
    [self.favStarButton.heightAnchor constraintEqualToConstant:40].active = YES;

    UIStackView *headerRow = [[UIStackView alloc] initWithArrangedSubviews:@[titleCol, self.favStarButton]];
    headerRow.axis = UILayoutConstraintAxisHorizontal;
    headerRow.alignment = UIStackViewAlignmentCenter;
    headerRow.spacing = 10;

    /* Info pills */
    UIButtonConfiguration *pCfg = [UIButtonConfiguration tintedButtonConfiguration];
    pCfg.baseBackgroundColor = UIColor.systemBlueColor;
    pCfg.baseForegroundColor = UIColor.systemBlueColor;
    pCfg.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    pCfg.contentInsets = NSDirectionalEdgeInsetsMake(5, 10, 5, 10);
    pCfg.image = [UIImage systemImageNamed:@"scope" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:11 weight:UIImageSymbolWeightSemibold]];
    pCfg.imagePadding = 4;
    pCfg.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *inc) {
        NSMutableDictionary *d = [inc mutableCopy];
        d[NSFontAttributeName] = [UIFont monospacedDigitSystemFontOfSize:11.5 weight:UIFontWeightSemibold];
        return d;
    };
    self.paramsPillButton = [UIButton buttonWithConfiguration:pCfg primaryAction:nil];
    [self.paramsPillButton addTarget:self action:@selector(editParamsTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.paramsPillButton setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

    UIButtonConfiguration *cCfg = [UIButtonConfiguration filledButtonConfiguration];
    cCfg.baseBackgroundColor = [UIColor.secondarySystemFillColor colorWithAlphaComponent:0.85];
    cCfg.baseForegroundColor = UIColor.labelColor;
    cCfg.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    cCfg.contentInsets = NSDirectionalEdgeInsetsMake(5, 10, 5, 10);
    cCfg.image = [UIImage systemImageNamed:@"doc.on.doc" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:10.5 weight:UIImageSymbolWeightRegular]];
    cCfg.imagePlacement = NSDirectionalRectEdgeTrailing;
    cCfg.imagePadding = 4;
    cCfg.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *inc) {
        NSMutableDictionary *d = [inc mutableCopy];
        d[NSFontAttributeName] = [UIFont monospacedDigitSystemFontOfSize:11.5 weight:UIFontWeightMedium];
        return d;
    };
    self.coordsPillButton = [UIButton buttonWithConfiguration:cCfg primaryAction:nil];
    [self.coordsPillButton addTarget:self action:@selector(copySelectedCoords) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *pillRow = [[UIStackView alloc] initWithArrangedSubviews:@[self.paramsPillButton, self.coordsPillButton]];
    pillRow.axis = UILayoutConstraintAxisHorizontal;
    pillRow.spacing = 6;

    /* Primary iReloc-style soft blue capsule button */
    UIButtonConfiguration *actCfg = [UIButtonConfiguration tintedButtonConfiguration];
    actCfg.title = ml("Start Location", "开始定位");
    actCfg.baseBackgroundColor = UIColor.systemBlueColor;
    actCfg.baseForegroundColor = UIColor.systemBlueColor;
    actCfg.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    actCfg.image = [UIImage systemImageNamed:@"scope" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIImageSymbolWeightSemibold]];
    actCfg.imagePadding = 6;
    actCfg.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *inc) {
        NSMutableDictionary *d = [inc mutableCopy];
        d[NSFontAttributeName] = [UIFont systemFontOfSize:15.5 weight:UIFontWeightSemibold];
        return d;
    };
    self.primaryActionButton = [UIButton buttonWithConfiguration:actCfg primaryAction:nil];
    self.primaryActionButton.layer.cornerRadius = 24;
    self.primaryActionButton.layer.borderWidth = 1.0;
    self.primaryActionButton.layer.borderColor = [UIColor.systemBlueColor colorWithAlphaComponent:0.35].CGColor;
    [self.primaryActionButton addTarget:self action:@selector(primaryActionTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.primaryActionButton.heightAnchor constraintEqualToConstant:48].active = YES;

    /* Single secondary action shown when active (Stop & Restore) */
    UIButtonConfiguration *stopCfg = [UIButtonConfiguration tintedButtonConfiguration];
    stopCfg.title = ml("Stop & Restore", "停止并恢复");
    stopCfg.baseBackgroundColor = UIColor.systemRedColor;
    stopCfg.baseForegroundColor = UIColor.systemRedColor;
    stopCfg.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    stopCfg.image = [UIImage systemImageNamed:@"stop.circle" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:13.5 weight:UIImageSymbolWeightSemibold]];
    stopCfg.imagePadding = 6;
    self.stopButton = [UIButton buttonWithConfiguration:stopCfg primaryAction:nil];
    [self.stopButton addTarget:self action:@selector(clearLocation) forControlEvents:UIControlEventTouchUpInside];
    [self.stopButton.heightAnchor constraintEqualToConstant:40].active = YES;
    self.stopButton.hidden = YES;

    UIStackView *pane = [[UIStackView alloc] initWithArrangedSubviews:@[
        headerRow,
        pillRow,
        self.primaryActionButton,
        self.stopButton
    ]];
    pane.axis = UILayoutConstraintAxisVertical;
    pane.spacing = 10;
    return pane;
}

- (UIView *)buildFavoritesPane {
    self.favCountLabel = [UILabel new];
    self.favCountLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    self.favCountLabel.textColor = UIColor.secondaryLabelColor;

    self.favClearButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.favClearButton setTitle:ml("Clear All", "清空") forState:UIControlStateNormal];
    self.favClearButton.tintColor = UIColor.systemRedColor;
    self.favClearButton.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    [self.favClearButton addTarget:self action:@selector(clearAllFavorites:) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *head = [[UIStackView alloc] initWithArrangedSubviews:@[self.favCountLabel, self.favClearButton]];
    head.axis = UILayoutConstraintAxisHorizontal;

    self.favoritesTable = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    self.favoritesTable.backgroundColor = UIColor.clearColor;
    self.favoritesTable.dataSource = self;
    self.favoritesTable.delegate = self;
    self.favoritesTable.rowHeight = 52;
    self.favoritesTable.separatorInset = UIEdgeInsetsMake(0, 8, 0, 8);
    [self.favoritesTable.heightAnchor constraintEqualToConstant:192].active = YES;

    UILongPressGestureRecognizer *longPress = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleFavoritesLongPress:)];
    longPress.minimumPressDuration = 0.5;
    [self.favoritesTable addGestureRecognizer:longPress];

    UIStackView *pane = [[UIStackView alloc] initWithArrangedSubviews:@[head, self.favoritesTable]];
    pane.axis = UILayoutConstraintAxisVertical;
    pane.spacing = 6;
    return pane;
}

- (void)buildToast {
    self.toastView = [UIView new];
    self.toastView.translatesAutoresizingMaskIntoConstraints = NO;
    self.toastView.backgroundColor = [UIColor.blackColor colorWithAlphaComponent:0.80];
    self.toastView.layer.cornerRadius = 18;
    self.toastView.alpha = 0.0;
    self.toastView.userInteractionEnabled = NO;

    self.toastLabel = [UILabel new];
    self.toastLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.toastLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    self.toastLabel.textColor = UIColor.whiteColor;
    self.toastLabel.textAlignment = NSTextAlignmentCenter;
    self.toastLabel.numberOfLines = 2;

    [self.toastView addSubview:self.toastLabel];
    [self.view addSubview:self.toastView];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [self.toastView.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
        [self.toastView.topAnchor constraintEqualToAnchor:safe.topAnchor constant:98],
        [self.toastView.widthAnchor constraintLessThanOrEqualToAnchor:safe.widthAnchor constant:-48],

        [self.toastLabel.topAnchor constraintEqualToAnchor:self.toastView.topAnchor constant:8],
        [self.toastLabel.bottomAnchor constraintEqualToAnchor:self.toastView.bottomAnchor constant:-8],
        [self.toastLabel.leadingAnchor constraintEqualToAnchor:self.toastView.leadingAnchor constant:16],
        [self.toastLabel.trailingAnchor constraintEqualToAnchor:self.toastView.trailingAnchor constant:-16]
    ]];
}

- (void)showToast:(NSString *)text {
    self.toastToken++;
    NSInteger myToken = self.toastToken;
    self.toastLabel.text = text;
    [UIView animateWithDuration:0.2 animations:^{
        self.toastView.alpha = 1.0;
    }];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (self.toastToken != myToken) return;
        [UIView animateWithDuration:0.25 animations:^{
            self.toastView.alpha = 0.0;
        }];
    });
}

#pragma mark - State Updates

- (void)toggleCardCollapsed {
    [self setCardCollapsed:!self.cardCollapsed animated:YES];
}

- (void)collapseBottomCard {
    [self setCardCollapsed:YES animated:YES];
}

- (void)expandBottomCard {
    [self setCardCollapsed:NO animated:YES];
}

- (void)setCardCollapsed:(BOOL)collapsed animated:(BOOL)animated {
    if (self.cardCollapsed == collapsed) return;
    self.cardCollapsed = collapsed;
    NSInteger idx = self.modeSegment.selectedSegmentIndex;
    dispatch_block_t apply = ^{
        self.collapsedBar.hidden = !collapsed;
        self.modeSegment.hidden = collapsed;
        self.locatePane.hidden = collapsed || (idx != 0);
        self.favoritesPane.hidden = collapsed || (idx != 1);
        [self.view layoutIfNeeded];
    };
    if (animated) {
        [UIView animateWithDuration:0.25
                              delay:0
             usingSpringWithDamping:0.86
              initialSpringVelocity:0.4
                            options:UIViewAnimationOptionCurveEaseInOut
                         animations:apply
                         completion:nil];
    } else {
        apply();
    }
}

- (void)modeSegmentChanged {
    if (self.cardCollapsed) {
        [self setCardCollapsed:NO animated:NO];
    }
    NSInteger idx = self.modeSegment.selectedSegmentIndex;
    self.locatePane.hidden = (idx != 0);
    self.favoritesPane.hidden = (idx != 1);
    if (idx == 1) [self updateFavoriteItems];
}

- (void)handleRuleDiagnosisNotification:(NSNotification *)note {
    WLOCRuleDiagnosis *diag = note.object;
    if ([diag isKindOfClass:WLOCRuleDiagnosis.class]) {
        [self applyRuleDiagnosis:diag];
    }
}

- (void)handlePreferencesChanged {
    if (self.hasSelection && self.pinAnnotation) {
        CLLocationCoordinate2D display = [self displayCoordinateForWGS:self.selectedWGS];
        self.pinAnnotation.coordinate = display;
        if (CLLocationCoordinate2DIsValid(display)) {
            [self.mapView setCenterCoordinate:display animated:NO];
        }
    }
    if (self.activePinAnnotation && WLOCBridgeClient.shared.lastActive) {
        WLOCActiveLocation *act = WLOCBridgeClient.shared.lastActive;
        self.activePinAnnotation.coordinate = [self displayCoordinateForWGS:CLLocationCoordinate2DMake(act.latitude, act.longitude)];
    }
    [self syncWidgetSnapshot];
}

- (void)applyTrustdCheckingState {
    self.trustdStatus = WLOCRuleStatusChecking;
    [self updateTopStatusCapsule];
}

- (void)applyRuleDiagnosis:(WLOCRuleDiagnosis *)diag {
    self.ruleDiagnosis = diag;
    self.trustdStatus = diag.status;
    [self updateTopStatusCapsule];
}

- (BOOL)isSystemLocationDriftedFromActive:(double * _Nullable)outMeters {
    WLOCActiveLocation *active = WLOCBridgeClient.shared.lastActive;
    if (!active || !self.realUserLocation) return NO;
    CLLocation *target = [[CLLocation alloc] initWithLatitude:active.latitude longitude:active.longitude];
    CLLocationDistance dist = [self.realUserLocation distanceFromLocation:target];
    if (outMeters) *outMeters = dist;
    double threshold = MAX(500.0, (double)active.randomRadius * 2.0 + 300.0);
    return dist > threshold;
}

- (void)classifyBridgeError:(NSString *)err {
    BOOL isTLS = ([err containsString:@"TLS"] || [err containsString:@"证书"]);
    BOOL isMITM = ([err containsString:@"HTTP"] || [err containsString:@"MITM"] || [err containsString:@"拦截"]);
    self.lastBridgeErrorIsVPNOff = (!isTLS && !isMITM);
    if (isTLS) {
        self.lastBridgeShortReason = ml("TLS rejected · CA/rule", "证书被拒 · 查规则/CA");
    } else if (isMITM) {
        self.lastBridgeShortReason = ml("Module/MITM off", "未启用模块/MITM");
    } else {
        self.lastBridgeShortReason = ml("Shadowrocket VPN off", "未开启小火箭 VPN");
    }
}

- (void)statusCapsuleTapped {
    if (self.bridgeState == WLOCBridgeStateActive && [self isSystemLocationDriftedFromActive:NULL]) {
        [self launchPiPRefreshGuide];
        return;
    }
    if (self.bridgeState == WLOCBridgeStateOffline &&
        self.lastBridgeErrorIsVPNOff &&
        WLOCStorage.shared.hasConnectedBridgeOnce) {
        [self connectShadowrocketVPN];
        return;
    }
    if ((self.trustdStatus == WLOCRuleStatusLocked ||
         self.trustdStatus == WLOCRuleStatusUnlockedNeedReboot ||
         self.trustdStatus == WLOCRuleStatusRestoredNeedReboot) && self.ruleDiagnosis) {
        [self presentRuleDecisionAlert:self.ruleDiagnosis];
        return;
    }
    [self openSetupSheet];
}

- (void)updateTopStatusCapsule {
    if (self.bridgeState == WLOCBridgeStateActive) {
        if (self.realUserLocation) {
            if ([self isSystemLocationDriftedFromActive:NULL]) {
                self.statusDot.backgroundColor = UIColor.systemOrangeColor;
                self.statusLabel.text = ml("Drifted · Refresh", "已漂移 · 点此刷新");
            } else {
                self.statusDot.backgroundColor = UIColor.systemGreenColor;
                self.statusLabel.text = ml("Locked", "已锁定");
            }
        } else {
            self.statusDot.backgroundColor = UIColor.systemGreenColor;
            self.statusLabel.text = ml("Active", "已生效");
        }
    } else if (self.bridgeState == WLOCBridgeStateReady) {
        self.statusDot.backgroundColor = UIColor.systemBlueColor;
        self.statusLabel.text = ml("Ready", "就绪");
    } else if (self.trustdStatus == WLOCRuleStatusLocked) {
        self.statusDot.backgroundColor = UIColor.systemOrangeColor;
        self.statusLabel.text = ml("Rule Locked", "待移除规则");
    } else if (self.trustdStatus == WLOCRuleStatusUnlockedNeedReboot ||
               self.trustdStatus == WLOCRuleStatusRestoredNeedReboot) {
        self.statusDot.backgroundColor = UIColor.systemOrangeColor;
        self.statusLabel.text = ml("Reboot Needed", "待重启生效");
    } else if (self.bridgeState == WLOCBridgeStateOffline) {
        self.statusDot.backgroundColor = UIColor.systemOrangeColor;
        if (self.lastBridgeErrorIsVPNOff && WLOCStorage.shared.hasConnectedBridgeOnce) {
            self.statusLabel.text = ml("VPN Off · Connect", "VPN 断开 · 点此连接");
        } else {
            self.statusLabel.text = ml("Offline", "未连接");
        }
    } else {
        self.statusDot.backgroundColor = UIColor.systemGrayColor;
        self.statusLabel.text = ml("Checking", "检测中");
    }
    self.collapsedDot.backgroundColor = self.statusDot.backgroundColor;
}

- (void)setBridgeState:(WLOCBridgeState)state message:(nullable NSString *)message {
    self.bridgeState = state;
    [self updateTopStatusCapsule];
    [self updateLocatePane];
    (void)message;
}

- (void)handleAppDidBecomeActive {
    if (!self.hasBecameActiveOnce) {
        self.hasBecameActiveOnce = YES;
        return;
    }
    [self refreshActiveLocation];
    CLAuthorizationStatus auth = self.locationManager.authorizationStatus;
    if (auth == kCLAuthorizationStatusAuthorizedWhenInUse ||
        auth == kCLAuthorizationStatusAuthorizedAlways) {
        [self.locationManager requestLocation];
    }
}

- (void)handleActiveChanged {
    [self updateLocatePane];
    [self updateFavoriteItems];
    [self refreshPinAppearance];
}

- (void)refreshPinAppearance {
    WLOCActiveLocation *active = WLOCBridgeClient.shared.lastActive;
    BOOL match = active && self.hasSelection &&
        fabs(active.latitude - self.selectedWGS.latitude) < 1e-4 &&
        fabs(active.longitude - self.selectedWGS.longitude) < 1e-4;

    if (active && !match) {
        CLLocationCoordinate2D actDisplay = [self displayCoordinateForWGS:CLLocationCoordinate2DMake(active.latitude, active.longitude)];
        if (!self.activePinAnnotation) {
            self.activePinAnnotation = [MKPointAnnotation new];
            self.activePinAnnotation.title = ml("Active Location", "当前生效位置");
            [self.mapView addAnnotation:self.activePinAnnotation];
        }
        self.activePinAnnotation.coordinate = actDisplay;
    } else if (self.activePinAnnotation) {
        [self.mapView removeAnnotation:self.activePinAnnotation];
        self.activePinAnnotation = nil;
    }

    if (!self.pinAnnotation) return;
    if (match != self.pinCurrentlyActiveColor) {
        self.pinCurrentlyActiveColor = match;
        MKAnnotationView *av = [self.mapView viewForAnnotation:self.pinAnnotation];
        if (av) av.image = wloc_marker_image(match);
    }
}

- (void)updateParamsPill {
    NSString *title = [NSString stringWithFormat:ml("Acc %ldm · R %ldm", "精度 %ldm · 扰动 %ldm"),
                       (long)WLOCStorage.shared.lastAccuracy,
                       (long)WLOCStorage.shared.lastRandomRadius];
    UIButtonConfiguration *cfg = self.paramsPillButton.configuration;
    cfg.title = title;
    self.paramsPillButton.configuration = cfg;
}

- (void)updateLocatePane {
    WLOCActiveLocation *active = WLOCBridgeClient.shared.lastActive;
    BOOL isSameAsActive = active && self.hasSelection &&
        fabs(active.latitude - self.selectedWGS.latitude) < 1e-4 &&
        fabs(active.longitude - self.selectedWGS.longitude) < 1e-4;

    /* Eyebrow + real-time Lock/Drift status + distance from real location */
    if (isSameAsActive && self.realUserLocation) {
        double driftMeters = 0.0;
        BOOL drifted = [self isSystemLocationDriftedFromActive:&driftMeters];
        if (drifted) {
            self.eyebrowLabel.text = [NSString stringWithFormat:ml("Drifted %.1f km · Tap Refresh", "已漂移 %.1f km · 点下方刷新"), driftMeters / 1000.0];
            self.eyebrowLabel.textColor = UIColor.systemOrangeColor;
        } else {
            self.eyebrowLabel.text = ml("✓ Locked · System matches target", "✓ 已锁定 · 系统定位已同步");
            self.eyebrowLabel.textColor = UIColor.systemGreenColor;
        }
    } else {
        NSString *prefix = isSameAsActive
            ? ml("Active Location", "已生效位置")
            : ml("Selected Location", "当前选点");
        if (self.realUserLocation && self.hasSelection) {
            CLLocation *target = [[CLLocation alloc] initWithLatitude:self.selectedWGS.latitude longitude:self.selectedWGS.longitude];
            CLLocationDistance km = [self.realUserLocation distanceFromLocation:target] / 1000.0;
            NSString *distFmt = active
                ? ml("%@ · %.1f km from current", "%@ · 距当前定位 %.1f km")
                : ml("%@ · %.1f km away", "%@ · 距真实 %.1f km");
            self.eyebrowLabel.text = [NSString stringWithFormat:distFmt, prefix, km];
            self.eyebrowLabel.textColor = (km > 15.0) ? UIColor.systemOrangeColor : UIColor.secondaryLabelColor;
        } else {
            self.eyebrowLabel.text = prefix;
            self.eyebrowLabel.textColor = isSameAsActive ? UIColor.systemGreenColor : UIColor.secondaryLabelColor;
        }
    }

    self.placeTitleLabel.text = (self.selectedName.length > 0) ? self.selectedName : ml("Pinned Location", "已选位置");
    self.collapsedTitleLabel.text = self.placeTitleLabel.text;
    self.placeAddressLabel.text = (self.selectedAddress.length > 0) ? self.selectedAddress : ml("Tap map to adjust target", "点击地图可微调坐标");

    /* Favorite star */
    BOOL faved = self.hasSelection && [WLOCStorage.shared isFavoritedAtLatitude:self.selectedWGS.latitude longitude:self.selectedWGS.longitude];
    [self.favStarButton setImage:[UIImage systemImageNamed:(faved ? @"star.fill" : @"star")] forState:UIControlStateNormal];
    self.favStarButton.tintColor = faved ? UIColor.systemOrangeColor : UIColor.systemBlueColor;
    self.favStarButton.backgroundColor = (faved ? UIColor.systemOrangeColor : UIColor.systemBlueColor);
    self.favStarButton.backgroundColor = [self.favStarButton.backgroundColor colorWithAlphaComponent:0.14];

    /* Coords pill */
    UIButtonConfiguration *cCfg = self.coordsPillButton.configuration;
    cCfg.title = self.hasSelection ? wloc_format_coord_display(self.selectedWGS.latitude, self.selectedWGS.longitude) : @"—";
    self.coordsPillButton.configuration = cCfg;

    /* Unified primary action button (Connect VPN / Refresh / Update / Start) */
    BOOL vpnOffRecovery = (self.bridgeState == WLOCBridgeStateOffline &&
                           self.lastBridgeErrorIsVPNOff &&
                           WLOCStorage.shared.hasConnectedBridgeOnce);
    NSString *btnTitle = ml("Start Location", "开始定位");
    NSString *btnSymbol = @"scope";
    UIColor *btnColor = UIColor.systemBlueColor;
    if (vpnOffRecovery) {
        btnTitle = ml("Connect Shadowrocket", "一键连接小火箭");
        btnSymbol = @"bolt.fill";
        btnColor = UIColor.systemTealColor;
    } else if (active && isSameAsActive) {
        btnTitle = ml("Refresh Location", "刷新定位");
        btnSymbol = @"arrow.clockwise";
        btnColor = [self isSystemLocationDriftedFromActive:NULL] ? UIColor.systemOrangeColor : UIColor.systemGreenColor;
    } else if (active && !isSameAsActive) {
        btnTitle = ml("Update Location", "更新定位");
        btnSymbol = @"scope";
        btnColor = UIColor.systemBlueColor;
    }

    UIButtonConfiguration *aCfg = self.primaryActionButton.configuration;
    aCfg.title = btnTitle;
    aCfg.image = [UIImage systemImageNamed:btnSymbol withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIImageSymbolWeightSemibold]];
    aCfg.baseBackgroundColor = btnColor;
    aCfg.baseForegroundColor = btnColor;
    aCfg.showsActivityIndicator = self.primaryBusy;
    self.primaryActionButton.configuration = aCfg;
    self.primaryActionButton.enabled = !self.primaryBusy;
    self.primaryActionButton.layer.borderColor = [btnColor colorWithAlphaComponent:0.35].CGColor;

    /* Single secondary button (Stop & Restore) visible when active */
    UIButtonConfiguration *sCfg = self.stopButton.configuration;
    sCfg.showsActivityIndicator = self.stopBusy;
    self.stopButton.configuration = sCfg;
    self.stopButton.enabled = !self.stopBusy;
    self.stopButton.hidden = (active == nil);
}

- (void)setPrimaryButtonBusy:(BOOL)busy {
    self.primaryBusy = busy;
    [self updateLocatePane];
}

- (void)setStopButtonBusy:(BOOL)busy {
    self.stopBusy = busy;
    [self updateLocatePane];
}

- (void)updateFavoriteItems {
    self.favoriteItems = WLOCStorage.shared.favorites;
    self.recentItems = WLOCStorage.shared.recents;
    self.favCountLabel.text = [NSString stringWithFormat:ml("Saved Spots (%lu)", "收藏位置 (%lu)"), (unsigned long)self.favoriteItems.count];
    self.favClearButton.enabled = (self.favoriteItems.count > 0 || self.recentItems.count > 0);
    [self.favoritesTable reloadData];
}

#pragma mark - Map Selection & Reverse Geocode

- (void)placePinAtDisplay:(CLLocationCoordinate2D)display
                      wgs:(CLLocationCoordinate2D)wgs
                     name:(nullable NSString *)name
                  address:(nullable NSString *)address
                 recenter:(BOOL)recenter
              reverseGeo:(BOOL)reverseGeo {
    self.hasSelection = YES;
    self.selectedWGS = wgs;
    if (name && name.length > 0) self.selectedName = name;
    else self.selectedName = ml("Pinned Location", "已选位置");
    if (address) self.selectedAddress = address;

    if (!self.pinAnnotation) {
        self.pinAnnotation = [MKPointAnnotation new];
        [self.mapView addAnnotation:self.pinAnnotation];
    }
    self.pinAnnotation.coordinate = display;
    self.pinAnnotation.title = self.selectedName;

    if (recenter) {
        MKCoordinateRegion region = MKCoordinateRegionMakeWithDistance(display, 1800, 1800);
        [self.mapView setRegion:region animated:YES];
    }

    [self updateLocatePane];
    [self refreshPinAppearance];

    if (reverseGeo) {
        [self.geocoder cancelGeocode];
        CLLocation *loc = [[CLLocation alloc] initWithLatitude:display.latitude longitude:display.longitude];
        __weak typeof(self) weakSelf = self;
        [self.geocoder reverseGeocodeLocation:loc completionHandler:^(NSArray<CLPlacemark *> *placemarks, NSError *error) {
            if (error || !placemarks.firstObject) return;
            CLPlacemark *pm = placemarks.firstObject;
            NSString *title = pm.name ?: pm.locality ?: @"";
            NSMutableArray<NSString *> *parts = [NSMutableArray array];
            if (pm.country) [parts addObject:pm.country];
            if (pm.administrativeArea) [parts addObject:pm.administrativeArea];
            if (pm.locality && ![pm.locality isEqualToString:pm.administrativeArea]) [parts addObject:pm.locality];
            if (pm.subLocality) [parts addObject:pm.subLocality];
            if (pm.thoroughfare) [parts addObject:pm.thoroughfare];
            if (pm.subThoroughfare) [parts addObject:pm.subThoroughfare];
            NSString *addr = [parts componentsJoinedByString:@" "];
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) s = weakSelf;
                if (!s) return;
                if (fabs(s.selectedWGS.latitude - wgs.latitude) > 1e-5 ||
                    fabs(s.selectedWGS.longitude - wgs.longitude) > 1e-5) {
                    return;
                }
                if (title.length > 0) s.selectedName = title;
                if (addr.length > 0) s.selectedAddress = addr;
                if (s.pinAnnotation) s.pinAnnotation.title = s.selectedName;
                [s updateLocatePane];
            });
        }];
    }
}

- (void)selectCoordinate:(CLLocationCoordinate2D)wgsCoord
                    name:(nullable NSString *)name
                 address:(nullable NSString *)address {
    CLLocationCoordinate2D display = [self displayCoordinateForWGS:wgsCoord];
    BOOL needGeo = (!address || address.length == 0);
    [self placePinAtDisplay:display wgs:wgsCoord name:name address:address recenter:YES reverseGeo:needGeo];
}

- (void)handleMapTap:(UITapGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateEnded) return;
    if (!self.searchDropdownContainer.hidden) {
        self.searchDropdownContainer.hidden = YES;
        [self.view endEditing:YES];
        return;
    }
    [self.view endEditing:YES];
    CGPoint pt = [gesture locationInView:self.mapView];
    CLLocationCoordinate2D tapCoord = [self.mapView convertPoint:pt toCoordinateFromView:self.mapView];
    CLLocationCoordinate2D wgs = [self wgsCoordinateFromMapTap:tapCoord];
    self.userDidManuallySelect = YES;
    wloc_impact_light();
    [self placePinAtDisplay:tapCoord wgs:wgs name:ml("Pinned Location", "已选位置") address:ml("Resolving address…", "正在解析地址…") recenter:NO reverseGeo:YES];
}

#pragma mark - MKMapViewDelegate

- (MKAnnotationView *)mapView:(MKMapView *)mapView viewForAnnotation:(id<MKAnnotation>)annotation {
    if ([annotation isKindOfClass:MKUserLocation.class]) return nil;
    static NSString *const pinId = @"WLOCPin";
    MKAnnotationView *view = [mapView dequeueReusableAnnotationViewWithIdentifier:pinId];
    if (!view) {
        view = [[MKAnnotationView alloc] initWithAnnotation:annotation reuseIdentifier:pinId];
        view.canShowCallout = NO;
    } else {
        view.annotation = annotation;
    }
    BOOL isActivePin = (annotation == self.activePinAnnotation) || self.pinCurrentlyActiveColor;
    view.image = wloc_marker_image(isActivePin);
    view.centerOffset = CGPointZero;
    return view;
}

- (void)mapView:(MKMapView *)mapView didSelectAnnotationView:(MKAnnotationView *)view {
    WLOCActiveLocation *active = WLOCBridgeClient.shared.lastActive;
    if (view.annotation == self.activePinAnnotation && active) {
        [mapView deselectAnnotation:view.annotation animated:NO];
        wloc_impact_light();
        NSString *matchedName = ml("Active Location", "已生效位置");
        NSArray<WLOCFavorite *> *allSaved = [WLOCStorage.shared.favorites arrayByAddingObjectsFromArray:WLOCStorage.shared.recents];
        for (WLOCFavorite *item in allSaved) {
            if (fabs(item.latitude - active.latitude) < 1e-4 && fabs(item.longitude - active.longitude) < 1e-4) {
                if (item.name.length > 0) matchedName = item.name;
                break;
            }
        }
        self.userDidManuallySelect = YES;
        [self selectCoordinate:CLLocationCoordinate2DMake(active.latitude, active.longitude)
                          name:matchedName
                       address:nil];
        self.modeSegment.selectedSegmentIndex = 0;
        [self modeSegmentChanged];
        [self showToast:ml("Focused active location", "已切回当前生效位置")];
    }
}

- (MKOverlayRenderer *)mapView:(MKMapView *)mapView rendererForOverlay:(id<MKOverlay>)overlay {
    (void)mapView;
    if ([overlay isKindOfClass:MKTileOverlay.class]) {
        return [[MKTileOverlayRenderer alloc] initWithTileOverlay:(MKTileOverlay *)overlay];
    }
    return [[MKOverlayRenderer alloc] initWithOverlay:overlay];
}

#pragma mark - Actions

- (void)syncWidgetSnapshot {
    WLOCActiveLocation *active = WLOCBridgeClient.shared.lastActive;
    if (active) {
        CLLocationCoordinate2D wgs = CLLocationCoordinate2DMake(active.latitude, active.longitude);
        CLLocationCoordinate2D display = [self displayCoordinateForWGS:wgs];
        BOOL matchSelected = self.hasSelection &&
            fabs(active.latitude - self.selectedWGS.latitude) < 1e-4 &&
            fabs(active.longitude - self.selectedWGS.longitude) < 1e-4;
        NSString *title = matchSelected ? self.selectedName : nil;
        NSString *address = matchSelected ? self.selectedAddress : nil;
        if (!title.length) {
            for (WLOCFavorite *item in [WLOCStorage.shared.favorites arrayByAddingObjectsFromArray:WLOCStorage.shared.recents]) {
                if (fabs(item.latitude - active.latitude) < 1e-4 &&
                    fabs(item.longitude - active.longitude) < 1e-4) {
                    title = item.name;
                    break;
                }
            }
        }
        BOOL isDrifted = [self isSystemLocationDriftedFromActive:NULL];
        if (isDrifted && !address.length) {
            address = ml("Drifted to real GPS · Tap to refresh", "已漂移回真实定位 · 点击刷新");
        }
        [WLOCWidgetSync updateWithSpoofing:YES
                                   drifted:isDrifted
                                     title:title
                                   address:address
                              displayCoord:display
                                  wgsCoord:wgs];
        return;
    }

    if (self.realUserLocation) {
        CLLocationCoordinate2D realWGS = self.realUserLocation.coordinate;
        CLLocationCoordinate2D display = [self displayCoordinateForWGS:realWGS];
        [WLOCWidgetSync updateWithSpoofing:NO
                                   drifted:NO
                                     title:(self.lastWidgetRealTitle ?: ml("Real GPS", "真实位置"))
                                   address:(self.lastWidgetRealAddress ?: ml("Pass-through · Real GPS", "透传模式 · 真实定位"))
                              displayCoord:display
                                  wgsCoord:realWGS];

        BOOL needGeo = !self.lastWidgetRealGeoLocation ||
            [self.realUserLocation distanceFromLocation:self.lastWidgetRealGeoLocation] > 200.0;
        if (needGeo) {
            self.lastWidgetRealGeoLocation = self.realUserLocation;
            CLGeocoder *realGeo = [CLGeocoder new];
            __weak typeof(self) weakSelf = self;
            [realGeo reverseGeocodeLocation:self.realUserLocation completionHandler:^(NSArray<CLPlacemark *> *placemarks, NSError *error) {
                if (error || !placemarks.firstObject) return;
                CLPlacemark *pm = placemarks.firstObject;
                NSMutableArray<NSString *> *parts = [NSMutableArray array];
                if (pm.locality) [parts addObject:pm.locality];
                if (pm.subLocality) [parts addObject:pm.subLocality];
                if (pm.thoroughfare) [parts addObject:pm.thoroughfare];
                NSString *addr = [parts componentsJoinedByString:@" "];
                NSString *title = pm.name ?: pm.locality ?: ml("Real GPS", "真实位置");
                dispatch_async(dispatch_get_main_queue(), ^{
                    __strong typeof(weakSelf) s = weakSelf;
                    if (!s) return;
                    s.lastWidgetRealTitle = title;
                    if (addr.length > 0) s.lastWidgetRealAddress = addr;
                    if (!WLOCBridgeClient.shared.lastActive && s.realUserLocation) {
                        CLLocationCoordinate2D rw = s.realUserLocation.coordinate;
                        [WLOCWidgetSync updateWithSpoofing:NO
                                                   drifted:NO
                                                     title:title
                                                   address:s.lastWidgetRealAddress
                                              displayCoord:[s displayCoordinateForWGS:rw]
                                                  wgsCoord:rw];
                    }
                });
            }];
        }
        return;
    }

    [WLOCWidgetSync updateWithSpoofing:NO
                               drifted:NO
                                 title:ml("Real GPS", "真实位置")
                               address:ml("Pass-through · Open wloc to refresh", "透传模式 · 打开 wloc 刷新")
                          displayCoord:kCLLocationCoordinate2DInvalid
                              wgsCoord:CLLocationCoordinate2DMake(0, 0)];
}

- (void)refreshActiveLocation {
    [self setBridgeState:WLOCBridgeStateChecking message:ml("Checking Shadowrocket bridge…", "正在检测小火箭桥接…")];
    __weak typeof(self) weakSelf = self;
    [WLOCBridgeClient.shared queryActiveWithCompletion:^(WLOCActiveLocation *active, BOOL hasSaved, NSString *err) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        BOOL wasAwaitingReturn = s.awaitingRocketSetupReturn;
        s.awaitingRocketSetupReturn = NO;
        if (err) {
            [s classifyBridgeError:err];
            [s setBridgeState:WLOCBridgeStateOffline message:err];
            if (wasAwaitingReturn) {
                [s showToast:ml("Bridge still offline — check VPN & MITM", "尚未连上小火箭，请确认已开启 VPN 和 MITM")];
            }
            return;
        }
        s.lastBridgeErrorIsVPNOff = NO;
        s.lastBridgeShortReason = nil;
        WLOCStorage.shared.hasConnectedBridgeOnce = YES;
        [WLOCStorage.shared clearPendingRuleReboot];
        if (s.trustdStatus == WLOCRuleStatusUnlockedNeedReboot) {
            [s checkTrustdRuleStatusPresentingDecision:NO];
        }
        if (hasSaved && active) {
            NSString *msg = [NSString stringWithFormat:ml("Active: %.6f, %.6f", "已生效：%.6f, %.6f"), active.latitude, active.longitude];
            [s setBridgeState:WLOCBridgeStateActive message:msg];
            if (!s.didAutoFocusInitialLocation && !s.userDidManuallySelect) {
                s.didAutoFocusInitialLocation = YES;
                NSString *matchedName = ml("Active Location", "已生效位置");
                NSArray<WLOCFavorite *> *allSaved = [WLOCStorage.shared.favorites arrayByAddingObjectsFromArray:WLOCStorage.shared.recents];
                for (WLOCFavorite *item in allSaved) {
                    if (fabs(item.latitude - active.latitude) < 1e-4 && fabs(item.longitude - active.longitude) < 1e-4) {
                        if (item.name.length > 0) matchedName = item.name;
                        break;
                    }
                }
                [s selectCoordinate:CLLocationCoordinate2DMake(active.latitude, active.longitude)
                               name:matchedName
                            address:nil];
            }
        } else {
            [s setBridgeState:WLOCBridgeStateReady message:ml("Bridge OK · Pass-through (real GPS)", "桥接正常 · 透传真实定位")];
        }
        [s syncWidgetSnapshot];
        if (wasAwaitingReturn) {
            if ([WLOCPiPGuideManager.shared isActive]) {
                [WLOCPiPGuideManager.shared stopGuide];
            }
            s.modeSegment.selectedSegmentIndex = 0;
            [s modeSegmentChanged];
            [s showToast:ml("✓ Shadowrocket connected! Ready to locate.", "✓ 小火箭已连通，可以开始定位了")];
        }
    }];
}

- (void)primaryActionTapped {
    if (self.bridgeState == WLOCBridgeStateOffline &&
        self.lastBridgeErrorIsVPNOff &&
        WLOCStorage.shared.hasConnectedBridgeOnce) {
        [self connectShadowrocketVPN];
        return;
    }
    [self saveLocation];
}

- (void)presentBridgeErrorAlertWithTitle:(NSString *)title
                                 message:(NSString *)message
                        allowPiPFallback:(BOOL)allowPiP {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    if (self.lastBridgeErrorIsVPNOff && WLOCStorage.shared.hasConnectedBridgeOnce) {
        [alert addAction:[UIAlertAction actionWithTitle:ml("Connect Shadowrocket", "一键连接小火箭")
                                                  style:UIAlertActionStyleDefault
                                                handler:^(UIAlertAction *action) {
            (void)action;
            __strong typeof(weakSelf) s = weakSelf;
            if (s) [s connectShadowrocketVPN];
        }]];
    }
    if (allowPiP) {
        [alert addAction:[UIAlertAction actionWithTitle:ml("Refresh PiP Only", "仅弹小窗刷新")
                                                  style:UIAlertActionStyleDefault
                                                handler:^(UIAlertAction *action) {
            (void)action;
            __strong typeof(weakSelf) s = weakSelf;
            if (s) [s launchPiPRefreshGuide];
        }]];
    }
    [alert addAction:[UIAlertAction actionWithTitle:ml("OK", "知道了") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)saveLocation {
    [self.view endEditing:YES];
    if (!self.hasSelection) {
        [self showToast:ml("Tap map first", "请先在地图上选点")];
        return;
    }
    [self setPrimaryButtonBusy:YES];
    NSInteger acc = WLOCStorage.shared.lastAccuracy;
    NSInteger rad = WLOCStorage.shared.lastRandomRadius;
    __weak typeof(self) weakSelf = self;
    [WLOCBridgeClient.shared saveLongitude:self.selectedWGS.longitude
                                  latitude:self.selectedWGS.latitude
                                  accuracy:acc
                              randomRadius:rad
                                completion:^(BOOL success, NSString *err) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        [s setPrimaryButtonBusy:NO];
        if (success) {
            s.lastBridgeErrorIsVPNOff = NO;
            s.lastBridgeShortReason = nil;
            [WLOCStorage.shared addRecentWithName:s.selectedName
                                         latitude:s.selectedWGS.latitude
                                        longitude:s.selectedWGS.longitude
                                         accuracy:acc
                                     randomRadius:rad];
            [s updateFavoriteItems];
            NSString *msg = [NSString stringWithFormat:ml("Active: %.6f, %.6f", "已生效：%.6f, %.6f"),
                             s.selectedWGS.latitude, s.selectedWGS.longitude];
            [s setBridgeState:WLOCBridgeStateActive message:msg];
            [s syncWidgetSnapshot];
            wloc_notify_success();
            if (WLOCStorage.shared.autoShowPiPOnApply) {
                s.verifyLocationAfterReturn = YES;
                s.verifyRetryCount = 0;
                s.verifyRetryToken++;
                [WLOCPiPGuideManager.shared startGuideWithMode:WLOCPiPGuideModeApply
                                                    targetName:s.selectedName
                                          openLocationSettings:YES];
            } else {
                [s showToast:ml("Saved · Toggle Location Services to apply", "已写入小火箭 · 请开关一次定位服务生效")];
            }
        } else {
            wloc_notify_warning();
            [s classifyBridgeError:err ?: @""];
            [s setBridgeState:WLOCBridgeStateOffline message:err];
            [s presentBridgeErrorAlertWithTitle:ml("Save Failed", "写入失败")
                                        message:err ?: @""
                               allowPiPFallback:(WLOCBridgeClient.shared.lastActive != nil)];
        }
    }];
}

- (void)clearLocation {
    [self.view endEditing:YES];
    [self setStopButtonBusy:YES];
    __weak typeof(self) weakSelf = self;
    [WLOCBridgeClient.shared clearLocationWithCompletion:^(BOOL success, NSString *err) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        [s setStopButtonBusy:NO];
        if (success) {
            s.lastBridgeErrorIsVPNOff = NO;
            s.lastBridgeShortReason = nil;
            [s setBridgeState:WLOCBridgeStateReady message:ml("Bridge OK · Pass-through (real GPS)", "桥接正常 · 透传真实定位")];
            [s syncWidgetSnapshot];
            wloc_notify_success();
            if (WLOCStorage.shared.autoShowPiPOnApply) {
                s.verifyLocationAfterReturn = YES;
                s.verifyRetryCount = 0;
                s.verifyRetryToken++;
                [WLOCPiPGuideManager.shared startGuideWithMode:WLOCPiPGuideModeRestore
                                                    targetName:nil
                                          openLocationSettings:YES];
            } else {
                [s showToast:ml("Restored pass-through mode", "已恢复透传真实定位")];
            }
        } else {
            wloc_notify_warning();
            [s classifyBridgeError:err ?: @""];
            [s setBridgeState:WLOCBridgeStateOffline message:err];
            [s presentBridgeErrorAlertWithTitle:ml("Restore Failed", "恢复失败")
                                        message:err ?: @""
                               allowPiPFallback:NO];
        }
    }];
}

- (void)toggleFavorite {
    if (!self.hasSelection) return;
    if ([WLOCStorage.shared isFavoritedAtLatitude:self.selectedWGS.latitude longitude:self.selectedWGS.longitude]) {
        [WLOCStorage.shared removeFavoriteAtLatitude:self.selectedWGS.latitude longitude:self.selectedWGS.longitude];
        [self updateLocatePane];
        [self updateFavoriteItems];
        [self showToast:ml("Moved to Recent", "已取消收藏（已移至最近使用）")];
        return;
    }
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:ml("Add Favorite", "收藏当前位置")
                                                                   message:nil
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = ml("Name (max 30 chars)", "备注名称（最多 30 字）");
        tf.text = self.selectedName;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:ml("Cancel", "取消") style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:ml("Save", "收藏") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        (void)action;
        NSString *name = alert.textFields.firstObject.text ?: self.selectedName;
        [WLOCStorage.shared addFavoriteWithName:name
                                       latitude:self.selectedWGS.latitude
                                      longitude:self.selectedWGS.longitude
                                       accuracy:WLOCStorage.shared.lastAccuracy
                                   randomRadius:WLOCStorage.shared.lastRandomRadius];
        [self updateLocatePane];
        [self updateFavoriteItems];
        [self showToast:ml("Added to Favorites", "已添加到收藏")];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)editParamsTapped {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:ml("Accuracy & Random Drift", "精度与随机扰动")
                                                                   message:ml("Accuracy in meters (default 25). Random radius offsets each WLOC reply (0 = off).",
                                                                              "精度单位：米（默认 25）。扰动半径：每次定位在目标点周围随机偏移（0=关闭）。")
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = ml("Accuracy (m)", "精度 (m)");
        tf.keyboardType = UIKeyboardTypeNumberPad;
        tf.text = [NSString stringWithFormat:@"%ld", (long)WLOCStorage.shared.lastAccuracy];
    }];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = ml("Random radius (m)", "扰动半径 (m)");
        tf.keyboardType = UIKeyboardTypeNumberPad;
        tf.text = [NSString stringWithFormat:@"%ld", (long)WLOCStorage.shared.lastRandomRadius];
    }];
    [alert addAction:[UIAlertAction actionWithTitle:ml("Cancel", "取消") style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:ml("Apply", "确定") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        (void)action;
        NSInteger acc = alert.textFields[0].text.integerValue;
        NSInteger rad = alert.textFields[1].text.integerValue;
        WLOCStorage.shared.lastAccuracy = (acc > 0 ? acc : 25);
        WLOCStorage.shared.lastRandomRadius = MAX(0, rad);
        [self updateParamsPill];
        [self showToast:ml("Parameters updated", "参数已更新")];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)copySelectedCoords {
    if (!self.hasSelection) return;
    NSString *s = [NSString stringWithFormat:@"%.6f, %.6f", self.selectedWGS.latitude, self.selectedWGS.longitude];
    UIPasteboard.generalPasteboard.string = s;
    [self showToast:[NSString stringWithFormat:ml("Copied: %@", "已复制：%@"), s]];
}

- (void)showLayerPicker:(id)sender {
    NSArray<NSString *> *names = @[
        ml("Apple Standard", "苹果标准地图"),
        ml("Apple Satellite", "苹果卫星图"),
        ml("Apple Hybrid", "苹果混合地图"),
        ml("OpenStreetMap (WGS-84)", "OSM 全球街道图 (WGS-84)"),
        ml("Esri Satellite (WGS-84)", "Esri 全球卫星图 (WGS-84)")
    ];
    NSInteger cur = WLOCStorage.shared.mapLayerIndex;
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:ml("Map Layer", "选择地图图层")
                                                                   message:nil
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    for (NSInteger i = 0; i < (NSInteger)names.count; i++) {
        NSString *title = (i == cur) ? [NSString stringWithFormat:@"✓ %@", names[(NSUInteger)i]] : names[(NSUInteger)i];
        [sheet addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            (void)action;
            [self applyMapLayer:i];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:ml("Cancel", "取消") style:UIAlertActionStyleCancel handler:nil]];
    if (sheet.popoverPresentationController) {
        UIView *anchor = [sender isKindOfClass:UIView.class] ? (UIView *)sender : self.view;
        sheet.popoverPresentationController.sourceView = anchor;
        sheet.popoverPresentationController.sourceRect = (anchor == self.view)
            ? CGRectMake(CGRectGetMidX(anchor.bounds), CGRectGetMidY(anchor.bounds), 1, 1)
            : anchor.bounds;
    }
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)openSetupSheet {
    WLOCSetupViewController *vc = [WLOCSetupViewController new];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)checkTrustdRuleStatusPresentingDecision:(BOOL)presentDecision {
    [self applyTrustdCheckingState];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL ok = NO;
        NSString *log = wloc_run_root_helper(@"check", &ok);
        WLOCRuleDiagnosis *diag = wloc_diagnose_rules_log(@"check", ok, log);
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) s = weakSelf;
            if (!s) return;
            [s applyRuleDiagnosis:diag];
            if (presentDecision) {
                [s presentRuleDecisionAlert:diag];
            }
        });
    });
}

- (void)runApplyRuleWithDecision {
    [self applyTrustdCheckingState];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL ok = NO;
        NSString *log = wloc_run_root_helper(@"apply", &ok);
        WLOCRuleDiagnosis *diag = wloc_diagnose_rules_log(@"apply", ok, log);
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) s = weakSelf;
            if (!s) return;
            [s applyRuleDiagnosis:diag];
            [s presentRuleDecisionAlert:diag];
        });
    });
}

- (void)presentRuleDecisionAlert:(WLOCRuleDiagnosis *)diag {
    if (diag.status == WLOCRuleStatusLocked) {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:diag.summaryTitle
                                                                       message:diag.summaryDetail
                                                                preferredStyle:UIAlertControllerStyleAlert];
        __weak typeof(self) weakSelf = self;
        [alert addAction:[UIAlertAction actionWithTitle:ml("Remove Now", "立即移除")
                                                  style:UIAlertActionStyleDestructive
                                                handler:^(UIAlertAction *action) {
            (void)action;
            __strong typeof(weakSelf) s = weakSelf;
            if (s) [s runApplyRuleWithDecision];
        }]];
        [alert addAction:[UIAlertAction actionWithTitle:ml("Open Full Logs", "查看完整日志")
                                                  style:UIAlertActionStyleDefault
                                                handler:^(UIAlertAction *action) {
            (void)action;
            __strong typeof(weakSelf) s = weakSelf;
            if (s) [s openSetupSheet];
        }]];
        [alert addAction:[UIAlertAction actionWithTitle:ml("Later", "稍后")
                                                  style:UIAlertActionStyleCancel
                                                handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
        return;
    }

    if (diag.needsReboot) {
        [self presentPowerPromptWithTitle:diag.summaryTitle message:diag.summaryDetail];
        return;
    }

    if (diag.status == WLOCRuleStatusUnlockedReady) {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:diag.summaryTitle
                                                                       message:diag.summaryDetail
                                                                preferredStyle:UIAlertControllerStyleAlert];
        __weak typeof(self) weakSelf = self;
        [alert addAction:[UIAlertAction actionWithTitle:ml("Got It", "知道了")
                                                  style:UIAlertActionStyleDefault
                                                handler:nil]];
        [alert addAction:[UIAlertAction actionWithTitle:ml("Open Full Logs", "查看完整日志")
                                                  style:UIAlertActionStyleDefault
                                                handler:^(UIAlertAction *action) {
            (void)action;
            __strong typeof(weakSelf) s = weakSelf;
            if (s) [s openSetupSheet];
        }]];
        [self presentViewController:alert animated:YES completion:nil];
        return;
    }

    UIAlertController *alert = [UIAlertController alertControllerWithTitle:diag.summaryTitle
                                                                   message:diag.summaryDetail
                                                            preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:ml("Open Full Logs", "查看完整日志")
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        (void)action;
        __strong typeof(weakSelf) s = weakSelf;
        if (s) [s openSetupSheet];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:ml("OK", "知道了")
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)presentPowerPromptWithTitle:(NSString *)title message:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:ml("Reboot Now", "立即重启")
                                              style:UIAlertActionStyleDestructive
                                            handler:^(UIAlertAction *action) {
        (void)action;
        if (!wloc_trigger_device_power(NO)) {
            [self showAlert:ml("Reboot Failed", "自动重启失败")
                    message:ml("Please reboot manually via Settings -> General -> Shut Down.",
                               "请手动前往 设置 -> 通用 -> 关机 后再开机。")];
        }
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:ml("Shut Down", "立即关机")
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        (void)action;
        if (!wloc_trigger_device_power(YES)) {
            [self showAlert:ml("Shut Down Failed", "自动关机失败")
                    message:ml("Please shut down manually via Settings -> General -> Shut Down.",
                               "请手动前往 设置 -> 通用 -> 关机。")];
        }
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:ml("Later", "稍后手动") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)connectShadowrocketVPN {
    self.awaitingRocketSetupReturn = YES;
    [self showToast:ml("Connecting Shadowrocket VPN…", "正在拉起小火箭连接 VPN…")];
    NSURL *connectURL = [NSURL URLWithString:@"shadowrocket://connect"];
    NSURL *fallbackURL = [NSURL URLWithString:@"shadowrocket://"];
    if ([UIApplication.sharedApplication canOpenURL:connectURL]) {
        [UIApplication.sharedApplication openURL:connectURL options:@{} completionHandler:nil];
    } else if ([UIApplication.sharedApplication canOpenURL:fallbackURL]) {
        [UIApplication.sharedApplication openURL:fallbackURL options:@{} completionHandler:nil];
    } else {
        [self launchRocketSetupPiP];
    }
}

- (void)launchRocketSetupPiP {
    self.awaitingRocketSetupReturn = YES;
    UIPasteboard.generalPasteboard.string = kWLOCModuleURL;
    [self showToast:ml("Module URL copied · Starting Setup PiP", "已复制模块链接 · 正在打开配置小窗")];
    [WLOCPiPGuideManager.shared startRocketSetupGuideAndOpenShadowrocket:YES];
}

- (void)launchPiPRefreshGuide {
    self.verifyLocationAfterReturn = YES;
    self.verifyRetryCount = 0;
    self.verifyRetryToken++;
    WLOCPiPGuideMode mode = WLOCBridgeClient.shared.lastActive ? WLOCPiPGuideModeApply : WLOCPiPGuideModeRestore;
    [WLOCPiPGuideManager.shared startGuideWithMode:mode
                                        targetName:self.selectedName
                              openLocationSettings:YES];
}

- (void)handleFavoritesLongPress:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateBegan) return;
    CGPoint pt = [gesture locationInView:self.favoritesTable];
    NSIndexPath *indexPath = [self.favoritesTable indexPathForRowAtPoint:pt];
    if (!indexPath || indexPath.section != 0 || self.favoriteItems.count == 0) return;
    NSUInteger row = (NSUInteger)indexPath.row;
    if (row >= self.favoriteItems.count) return;
    WLOCFavorite *fav = self.favoriteItems[row];
    wloc_impact_light();

    UIAlertController *alert = [UIAlertController alertControllerWithTitle:ml("Rename Favorite", "重命名收藏")
                                                                   message:nil
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = ml("Name (max 30 chars)", "备注名称（最多 30 字）");
        tf.text = fav.name;
        tf.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:ml("Cancel", "取消") style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:ml("Save", "保存") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        (void)action;
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        NSString *newName = alert.textFields.firstObject.text ?: @"";
        NSString *trimmed = [newName stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (trimmed.length == 0) return;
        if (trimmed.length > 30) trimmed = [trimmed substringToIndex:30];
        [WLOCStorage.shared renameFavoriteAtIndex:row toName:trimmed];
        if (s.hasSelection &&
            fabs(s.selectedWGS.latitude - fav.latitude) < 1e-4 &&
            fabs(s.selectedWGS.longitude - fav.longitude) < 1e-4) {
            s.selectedName = trimmed;
            if (s.pinAnnotation) s.pinAnnotation.title = trimmed;
        }
        [s updateFavoriteItems];
        [s updateLocatePane];
        [s syncWidgetSnapshot];
        wloc_notify_success();
        [s showToast:ml("Renamed", "已重命名")];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)openLocationSettings {
    [WLOCPiPGuideManager openLocationServicesSettings];
}

- (void)clearAllFavorites:(id)sender {
    BOOL hasFavs = self.favoriteItems.count > 0;
    BOOL hasRecents = self.recentItems.count > 0;
    if (!hasFavs && !hasRecents) return;

    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:ml("Clear Saved Locations", "清理已保存位置")
                                                                   message:nil
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    __weak typeof(self) weakSelf = self;
    if (hasFavs) {
        [sheet addAction:[UIAlertAction actionWithTitle:ml("Clear Favorites", "清空收藏")
                                                  style:UIAlertActionStyleDestructive
                                                handler:^(UIAlertAction *action) {
            (void)action;
            __strong typeof(weakSelf) s = weakSelf;
            if (!s) return;
            [WLOCStorage.shared clearFavorites];
            [s updateFavoriteItems];
            [s updateLocatePane];
            [s showToast:ml("Favorites cleared", "已清空收藏")];
        }]];
    }
    if (hasRecents) {
        [sheet addAction:[UIAlertAction actionWithTitle:ml("Clear Recent History", "清空最近使用")
                                                  style:UIAlertActionStyleDestructive
                                                handler:^(UIAlertAction *action) {
            (void)action;
            __strong typeof(weakSelf) s = weakSelf;
            if (!s) return;
            [WLOCStorage.shared clearRecents];
            [s updateFavoriteItems];
            [s showToast:ml("Recent history cleared", "已清空最近使用")];
        }]];
    }
    if (hasFavs && hasRecents) {
        [sheet addAction:[UIAlertAction actionWithTitle:ml("Clear Both", "全部清空")
                                                  style:UIAlertActionStyleDestructive
                                                handler:^(UIAlertAction *action) {
            (void)action;
            __strong typeof(weakSelf) s = weakSelf;
            if (!s) return;
            [WLOCStorage.shared clearFavorites];
            [WLOCStorage.shared clearRecents];
            [s updateFavoriteItems];
            [s updateLocatePane];
            [s showToast:ml("All cleared", "已全部清空")];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:ml("Cancel", "取消") style:UIAlertActionStyleCancel handler:nil]];
    if (sheet.popoverPresentationController) {
        UIView *anchor = [sender isKindOfClass:UIView.class] ? (UIView *)sender : self.view;
        sheet.popoverPresentationController.sourceView = anchor;
        sheet.popoverPresentationController.sourceRect = (anchor == self.view)
            ? CGRectMake(CGRectGetMidX(anchor.bounds), CGRectGetMidY(anchor.bounds), 1, 1)
            : anchor.bounds;
    }
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)showAlert:(NSString *)title message:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:ml("OK", "知道了") style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

#pragma mark - Search, Clipboard & Manual Coordinate Input

- (void)pasteOrManualInput {
    NSString *clip = [UIPasteboard.generalPasteboard.string stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"";
    if (clip.length > 0 &&
        ([clip containsString:@"http"] || [clip containsString:@","] || [clip containsString:@"map"] || [clip containsString:@"amap"])) {
        self.searchField.text = clip;
        [self submitSearch];
        return;
    }

    UIAlertController *alert = [UIAlertController alertControllerWithTitle:ml("Input Coordinates", "手动输入坐标")
                                                                   message:ml("Enter WGS-84 latitude and longitude (or paste a map share link in the search bar).",
                                                                              "输入 WGS-84 纬度与经度（也可直接在搜索框粘贴地图分享链接）。")
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = ml("Latitude (e.g. 22.544577)", "纬度（如 22.544577）");
        tf.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
    }];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = ml("Longitude (e.g. 113.941140)", "经度（如 113.941140）");
        tf.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:ml("Cancel", "取消") style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:ml("Go", "定位到此处") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        (void)action;
        double lat = [alert.textFields[0].text stringByReplacingOccurrencesOfString:@"," withString:@"."].doubleValue;
        double lon = [alert.textFields[1].text stringByReplacingOccurrencesOfString:@"," withString:@"."].doubleValue;
        if (!wloc_in_range(lat, lon)) {
            [self showToast:ml("Invalid coordinates", "坐标超出有效范围")];
            return;
        }
        self.userDidManuallySelect = YES;
        [self selectCoordinate:CLLocationCoordinate2DMake(lat, lon) name:ml("Manual Coordinate", "手动坐标") address:nil];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)searchTextChanged:(UITextField *)field {
    NSString *trimmed = [field.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"";
    if (trimmed.length == 0 || [trimmed containsString:@"http"] || [trimmed containsString:@","]) {
        self.completerResults = @[];
        self.searchResults = @[];
        [self.searchDropdownTable reloadData];
        self.searchDropdownContainer.hidden = YES;
        return;
    }
    self.searchCompleter.queryFragment = trimmed;
}

- (void)completerDidUpdateResults:(MKLocalSearchCompleter *)completer {
    NSArray<MKLocalSearchCompletion *> *raw = completer.results ?: @[];
    NSUInteger limit = MIN(raw.count, (NSUInteger)6);
    self.completerResults = (limit > 0) ? [raw subarrayWithRange:NSMakeRange(0, limit)] : @[];
    self.searchResults = @[];
    [self.searchDropdownTable reloadData];
    self.searchDropdownContainer.hidden = (!self.searchField.isFirstResponder || self.completerResults.count == 0);
}

- (void)completer:(MKLocalSearchCompleter *)completer didFailWithError:(NSError *)error {
    (void)completer;
    (void)error;
}

- (void)resolveSearchCompletion:(MKLocalSearchCompletion *)completion {
    [self.view endEditing:YES];
    self.searchDropdownContainer.hidden = YES;
    self.searchField.text = completion.title ?: @"";
    MKLocalSearchRequest *req = [[MKLocalSearchRequest alloc] initWithCompletion:completion];
    MKLocalSearch *search = [[MKLocalSearch alloc] initWithRequest:req];
    __weak typeof(self) weakSelf = self;
    [search startWithCompletionHandler:^(MKLocalSearchResponse *response, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) s = weakSelf;
            if (!s) return;
            MKMapItem *first = (!error && response.mapItems.count > 0) ? response.mapItems.firstObject : nil;
            if (first) {
                WLOCSearchResult *r = [WLOCSearchResult new];
                r.name = first.name ?: completion.title ?: ml("Target", "目标位置");
                r.address = first.placemark.title ?: completion.subtitle ?: @"";
                r.latitude = first.placemark.coordinate.latitude;
                r.longitude = first.placemark.coordinate.longitude;
                r.isPureWGS84 = NO;
                [s applySearchResult:r];
                return;
            }
            NSString *fallbackText = completion.title ?: @"";
            if (wloc_contains_cjk(fallbackText)) {
                [s fallbackGeocodeChineseQuery:fallbackText];
            } else {
                [s fallbackNominatimSearchQuery:fallbackText];
            }
        });
    }];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    if (textField == self.searchField) {
        [self submitSearch];
        return YES;
    }
    [textField resignFirstResponder];
    return YES;
}

- (void)submitSearch {
    [self.view endEditing:YES];
    self.searchDropdownContainer.hidden = YES;
    NSString *text = [self.searchField.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (text.length == 0) return;

    [self showToast:ml("Searching…", "正在解析 / 搜索…")];
    __weak typeof(self) weakSelf = self;
    [WLOCBridgeClient.shared parseInputText:text completion:^(WLOCParsedLocation *parsed, NSString *err) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        if (parsed) {
            s.userDidManuallySelect = YES;
            [s selectCoordinate:CLLocationCoordinate2DMake(parsed.latitude, parsed.longitude)
                           name:(parsed.name.length > 0 ? parsed.name : ml("Parsed Location", "解析位置"))
                        address:nil];
            [s showToast:ml("Location parsed (WGS-84)", "已解析为 WGS-84 坐标")];
            return;
        }
        if (err) {
            [s showAlert:ml("Parse Failed", "解析失败") message:err];
            return;
        }
        MKLocalSearchRequest *req = [MKLocalSearchRequest new];
        req.naturalLanguageQuery = text;
        /* Global search without restricting req.region to the zoomed-in 1.8km map viewport */
        MKLocalSearch *search = [[MKLocalSearch alloc] initWithRequest:req];
        [search startWithCompletionHandler:^(MKLocalSearchResponse *response, NSError *searchErr) {
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) s2 = weakSelf;
                if (!s2) return;
                if (!searchErr && response.mapItems.count > 0) {
                    NSMutableArray<WLOCSearchResult *> *items = [NSMutableArray arrayWithCapacity:response.mapItems.count];
                    for (MKMapItem *mi in response.mapItems) {
                        WLOCSearchResult *r = [WLOCSearchResult new];
                        r.name = mi.name ?: ml("Target", "目标位置");
                        r.address = mi.placemark.title ?: @"";
                        r.latitude = mi.placemark.coordinate.latitude;
                        r.longitude = mi.placemark.coordinate.longitude;
                        r.isPureWGS84 = NO;
                        [items addObject:r];
                    }
                    [s2 presentSearchResults:items];
                    return;
                }
                if (wloc_contains_cjk(text)) {
                    [s2 fallbackGeocodeChineseQuery:text];
                } else {
                    [s2 fallbackNominatimSearchQuery:text];
                }
            });
        }];
    }];
}

- (void)fallbackGeocodeChineseQuery:(NSString *)query {
    [self.geocoder cancelGeocode];
    NSLocale *zhLocale = [NSLocale localeWithLocaleIdentifier:@"zh_CN"];
    __weak typeof(self) weakSelf = self;
    [self.geocoder geocodeAddressString:query
                               inRegion:nil
                        preferredLocale:zhLocale
                      completionHandler:^(NSArray<CLPlacemark *> *placemarks, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) s = weakSelf;
            if (!s) return;
            if (!error && placemarks.count > 0) {
                NSMutableArray<WLOCSearchResult *> *items = [NSMutableArray arrayWithCapacity:placemarks.count];
                for (CLPlacemark *pm in placemarks) {
                    if (!pm.location) continue;
                    NSMutableArray<NSString *> *parts = [NSMutableArray array];
                    if (pm.administrativeArea) [parts addObject:pm.administrativeArea];
                    if (pm.locality && ![pm.locality isEqualToString:pm.administrativeArea]) [parts addObject:pm.locality];
                    if (pm.subLocality) [parts addObject:pm.subLocality];
                    if (pm.thoroughfare) [parts addObject:pm.thoroughfare];
                    NSString *addr = [parts componentsJoinedByString:@" "];
                    WLOCSearchResult *r = [WLOCSearchResult new];
                    r.name = pm.name ?: (pm.locality ?: query);
                    r.address = addr.length > 0 ? addr : query;
                    r.latitude = pm.location.coordinate.latitude;
                    r.longitude = pm.location.coordinate.longitude;
                    r.isPureWGS84 = NO;
                    [items addObject:r];
                }
                if (items.count > 0) {
                    [s presentSearchResults:items];
                    return;
                }
            }
            [s fallbackNominatimSearchQuery:query];
        });
    }];
}

- (void)fallbackNominatimSearchQuery:(NSString *)query {
    NSURLComponents *comps = [NSURLComponents componentsWithString:@"https://nominatim.openstreetmap.org/search"];
    comps.queryItems = @[
        [NSURLQueryItem queryItemWithName:@"q" value:query],
        [NSURLQueryItem queryItemWithName:@"format" value:@"jsonv2"],
        [NSURLQueryItem queryItemWithName:@"addressdetails" value:@"1"],
        [NSURLQueryItem queryItemWithName:@"limit" value:@"8"],
        [NSURLQueryItem queryItemWithName:@"accept-language" value:@"zh-CN,zh,en"]
    ];
    NSURL *url = comps.URL;
    if (!url) {
        [self showToast:ml("No results found", "未找到相关地点")];
        return;
    }
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url
                                                       cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                                   timeoutInterval:6.0];
    NSString *appVersion = NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"] ?: @"1.8.2";
    [req setValue:[NSString stringWithFormat:@"wloc/%@ (iOS)", appVersion] forHTTPHeaderField:@"User-Agent"];

    __weak typeof(self) weakSelf = self;
    NSURLSessionDataTask *task = [NSURLSession.sharedSession dataTaskWithRequest:req
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSMutableArray<WLOCSearchResult *> *items = [NSMutableArray array];
        NSHTTPURLResponse *httpResp = [response isKindOfClass:NSHTTPURLResponse.class] ? (NSHTTPURLResponse *)response : nil;
        if (!error && httpResp && httpResp.statusCode >= 200 && httpResp.statusCode < 300 && data.length > 0) {
            id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if ([obj isKindOfClass:NSArray.class]) {
                for (id entry in (NSArray *)obj) {
                    if (![entry isKindOfClass:NSDictionary.class]) continue;
                    NSDictionary *dict = (NSDictionary *)entry;
                    NSString *latStr = [dict[@"lat"] isKindOfClass:NSString.class] ? dict[@"lat"] : nil;
                    NSString *lonStr = [dict[@"lon"] isKindOfClass:NSString.class] ? dict[@"lon"] : nil;
                    if (!latStr || !lonStr) continue;
                    double lat = latStr.doubleValue;
                    double lon = lonStr.doubleValue;
                    if (!wloc_in_range(lat, lon)) continue;
                    NSString *displayName = [dict[@"display_name"] isKindOfClass:NSString.class] ? dict[@"display_name"] : @"";
                    NSString *rawName = [dict[@"name"] isKindOfClass:NSString.class] ? dict[@"name"] : @"";
                    if (rawName.length == 0 && displayName.length > 0) {
                        rawName = [[displayName componentsSeparatedByString:@","].firstObject
                            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: query;
                    }
                    WLOCSearchResult *r = [WLOCSearchResult new];
                    r.name = rawName.length > 0 ? rawName : query;
                    r.address = displayName;
                    r.latitude = lat;
                    r.longitude = lon;
                    r.isPureWGS84 = YES;
                    [items addObject:r];
                }
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) s = weakSelf;
            if (s) [s presentSearchResults:items];
        });
    }];
    [task resume];
}

- (void)presentSearchResults:(NSArray<WLOCSearchResult *> *)results {
    self.completerResults = @[];
    if (results.count == 0) {
        [self showToast:ml("No results found", "未找到相关地点")];
        return;
    }
    if (results.count == 1) {
        [self applySearchResult:results.firstObject];
        return;
    }
    NSUInteger count = MIN(results.count, (NSUInteger)8);
    self.searchResults = [results subarrayWithRange:NSMakeRange(0, count)];
    [self.searchDropdownTable reloadData];
    self.searchDropdownContainer.hidden = NO;
}

- (void)applySearchResult:(WLOCSearchResult *)res {
    self.searchDropdownContainer.hidden = YES;
    self.userDidManuallySelect = YES;
    CLLocationCoordinate2D wgs = CLLocationCoordinate2DMake(res.latitude, res.longitude);
    if (!res.isPureWGS84 && WLOCStorage.shared.autoConvertChinaMapTap) {
        double wLat = 0.0, wLon = 0.0;
        wloc_to_wgs84(res.latitude, res.longitude, WLOC_SRC_APPLE, &wLat, &wLon);
        wgs = CLLocationCoordinate2DMake(wLat, wLon);
    }
    NSString *addr = res.address ?: @"";
    [self placePinAtDisplay:[self displayCoordinateForWGS:wgs]
                        wgs:wgs
                       name:(res.name.length > 0 ? res.name : ml("Target", "目标位置"))
                    address:addr
                   recenter:YES
                 reverseGeo:(addr.length == 0)];
}

#pragma mark - CLLocationManagerDelegate

- (void)locateMe {
    CLAuthorizationStatus status = self.locationManager.authorizationStatus;
    if (status == kCLAuthorizationStatusNotDetermined) {
        self.pendingLocate = YES;
        [self.locationManager requestWhenInUseAuthorization];
        return;
    }
    if (status == kCLAuthorizationStatusDenied || status == kCLAuthorizationStatusRestricted) {
        [self showToast:ml("Enable Location Services for wloc in Settings", "请在设置中允许 wloc 使用定位权限")];
        return;
    }
    self.pendingLocate = YES;
    self.userDidManuallySelect = YES;
    [self.locationManager requestLocation];
}

- (void)locationManagerDidChangeAuthorization:(CLLocationManager *)manager {
    if (self.pendingLocate &&
        (manager.authorizationStatus == kCLAuthorizationStatusAuthorizedWhenInUse ||
         manager.authorizationStatus == kCLAuthorizationStatusAuthorizedAlways)) {
        [manager requestLocation];
    }
}

- (void)locationManager:(CLLocationManager *)manager didUpdateLocations:(NSArray<CLLocation *> *)locations {
    (void)manager;
    CLLocation *loc = locations.lastObject;
    if (!loc) return;
    self.realUserLocation = loc;
    if (self.pendingLocate) {
        self.pendingLocate = NO;
        self.didAutoFocusInitialLocation = YES;
        [self selectCoordinate:loc.coordinate name:ml("Current Location", "当前位置") address:nil];
    } else if (!self.didAutoFocusInitialLocation &&
               !self.userDidManuallySelect &&
               self.bridgeState == WLOCBridgeStateReady &&
               !WLOCBridgeClient.shared.lastActive) {
        self.didAutoFocusInitialLocation = YES;
        [self selectCoordinate:loc.coordinate name:ml("Current Location", "当前位置") address:nil];
    }
    [self updateLocatePane];
    [self updateTopStatusCapsule];
    [self syncWidgetSnapshot];
    if (self.verifyLocationAfterReturn) {
        if (WLOCBridgeClient.shared.lastActive) {
            if ([self isSystemLocationDriftedFromActive:NULL]) {
                if (self.verifyRetryCount == 0) {
                    self.verifyRetryCount = 1;
                    NSInteger token = ++self.verifyRetryToken;
                    [self showToast:ml("Verifying new location…", "正在等待系统定位刷新…")];
                    __weak typeof(self) weakSelf = self;
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                        __strong typeof(weakSelf) s = weakSelf;
                        if (!s || !s.verifyLocationAfterReturn || s.verifyRetryToken != token) return;
                        [s.locationManager requestLocation];
                    });
                } else {
                    self.verifyLocationAfterReturn = NO;
                    wloc_notify_warning();
                    [self showToast:ml("Still real GPS — indoor Wi-Fi works best, try Refresh", "仍为真实定位（室外 GPS 易覆盖，建议室内重试刷新）")];
                }
            } else {
                self.verifyLocationAfterReturn = NO;
                wloc_notify_success();
                [self showToast:ml("✓ Location locked at target!", "✓ 定位已锁定到目标位置")];
            }
        } else {
            self.verifyLocationAfterReturn = NO;
            wloc_notify_success();
            [self showToast:ml("✓ Real GPS restored", "✓ 已恢复真实定位")];
        }
    }
}

- (void)locationManager:(CLLocationManager *)manager didFailWithError:(NSError *)error {
    (void)manager;
    (void)error;
    self.pendingLocate = NO;
    if (self.verifyLocationAfterReturn && self.verifyRetryCount > 0) {
        self.verifyLocationAfterReturn = NO;
    }
}

#pragma mark - UITableViewDataSource / Delegate (Search Dropdown + Favorites Pane)

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    if (tableView == self.searchDropdownTable) return 1;
    return (self.recentItems.count > 0) ? 2 : 1;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (tableView == self.searchDropdownTable) return nil;
    if (section == 1 && self.recentItems.count > 0) {
        return [NSString stringWithFormat:ml("Recent (%lu)", "最近使用 (%lu)"), (unsigned long)self.recentItems.count];
    }
    return nil;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (tableView == self.searchDropdownTable) {
        if (self.completerResults.count > 0) return (NSInteger)self.completerResults.count;
        return (NSInteger)self.searchResults.count;
    }
    if (section == 1) return (NSInteger)self.recentItems.count;
    return MAX((NSInteger)self.favoriteItems.count, 1);
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (tableView == self.searchDropdownTable) {
        static NSString *const sid = @"SearchCell";
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:sid];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:sid];
            cell.backgroundColor = UIColor.clearColor;
        }
        if (self.completerResults.count > 0 && (NSUInteger)indexPath.row < self.completerResults.count) {
            MKLocalSearchCompletion *comp = self.completerResults[(NSUInteger)indexPath.row];
            cell.textLabel.text = comp.title ?: @"";
            cell.textLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
            cell.detailTextLabel.text = comp.subtitle ?: @"";
            cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
            cell.detailTextLabel.font = [UIFont systemFontOfSize:12];
            return cell;
        }
        WLOCSearchResult *item = self.searchResults[(NSUInteger)indexPath.row];
        cell.textLabel.text = item.name ?: @"";
        cell.textLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
        cell.detailTextLabel.text = item.isPureWGS84
            ? [NSString stringWithFormat:@"[OSM] %@", item.address ?: @""]
            : (item.address ?: @"");
        cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
        cell.detailTextLabel.font = [UIFont systemFontOfSize:12];
        return cell;
    }

    static NSString *const fid = @"FavCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:fid];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:fid];
        cell.backgroundColor = UIColor.clearColor;
    }
    if (indexPath.section == 0 && self.favoriteItems.count == 0) {
        cell.textLabel.text = ml("No favorites yet", "暂无收藏位置");
        cell.textLabel.textColor = UIColor.secondaryLabelColor;
        cell.detailTextLabel.text = ml("Tap the star button in Locate to save a spot.", "在「定位」页点击五角星即可收藏。");
        cell.detailTextLabel.textColor = UIColor.tertiaryLabelColor;
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }

    NSArray<WLOCFavorite *> *source = (indexPath.section == 1) ? self.recentItems : self.favoriteItems;
    WLOCFavorite *fav = source[(NSUInteger)indexPath.row];
    WLOCActiveLocation *active = WLOCBridgeClient.shared.lastActive;
    BOOL isActive = active && fabs(active.latitude - fav.latitude) < 1e-4 && fabs(active.longitude - fav.longitude) < 1e-4;
    cell.textLabel.text = fav.name;
    cell.textLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
    cell.textLabel.textColor = isActive ? UIColor.systemGreenColor : UIColor.labelColor;
    cell.detailTextLabel.text = [NSString stringWithFormat:@"%.5f, %.5f · %ldm / r %ldm",
                                 fav.latitude, fav.longitude, (long)fav.accuracy, (long)fav.randomRadius];
    cell.detailTextLabel.font = [UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightRegular];
    cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
    cell.accessoryType = isActive ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryDisclosureIndicator;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    return cell;
}

- (nullable UISwipeActionsConfiguration *)swipeActionsForFavoritesTableAtIndexPath:(NSIndexPath *)indexPath
                                                                     includeDelete:(BOOL)includeDelete {
    BOOL isRecent = (indexPath.section == 1);
    if (!isRecent && self.favoriteItems.count == 0) return nil;
    if (isRecent && self.recentItems.count == 0) return nil;
    NSArray<WLOCFavorite *> *source = isRecent ? self.recentItems : self.favoriteItems;
    if ((NSUInteger)indexPath.row >= source.count) return nil;

    NSString *title = isRecent ? ml("Favorite", "收藏") : ml("Unfavorite", "取消收藏");
    NSString *symbol = isRecent ? @"star.fill" : @"star.slash";
    UIColor *bgColor = isRecent
        ? [UIColor colorWithRed:0.95 green:0.62 blue:0.08 alpha:1.0]
        : UIColor.systemOrangeColor;
    NSUInteger rowIndex = (NSUInteger)indexPath.row;
    __weak typeof(self) weakSelf = self;
    UIContextualAction *toggleAction = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleNormal
                                                                               title:title
                                                                             handler:^(UIContextualAction *action, UIView *sourceView, void (^completionHandler)(BOOL)) {
        (void)action;
        (void)sourceView;
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) {
            completionHandler(NO);
            return;
        }
        wloc_impact_light();
        if (isRecent) {
            [WLOCStorage.shared favoriteRecentAtIndex:rowIndex];
            [s updateFavoriteItems];
            [s updateLocatePane];
            [s showToast:ml("Added to Favorites", "已加入收藏")];
        } else {
            [WLOCStorage.shared unfavoriteAtIndex:rowIndex];
            [s updateFavoriteItems];
            [s updateLocatePane];
            [s showToast:ml("Moved to Recent", "已移至最近使用")];
        }
        completionHandler(YES);
    }];
    toggleAction.backgroundColor = bgColor;
    toggleAction.image = [UIImage systemImageNamed:symbol];

    NSMutableArray<UIContextualAction *> *actions = [NSMutableArray arrayWithObject:toggleAction];
    if (includeDelete) {
        UIContextualAction *deleteAction = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive
                                                                                   title:ml("Delete", "删除")
                                                                                 handler:^(UIContextualAction *action, UIView *sourceView, void (^completionHandler)(BOOL)) {
            (void)action;
            (void)sourceView;
            __strong typeof(weakSelf) s = weakSelf;
            if (!s) {
                completionHandler(NO);
                return;
            }
            wloc_impact_light();
            if (isRecent) {
                [WLOCStorage.shared deleteRecentAtIndex:rowIndex];
            } else {
                [WLOCStorage.shared deleteFavoriteAtIndex:rowIndex];
            }
            [s updateFavoriteItems];
            [s updateLocatePane];
            [s showToast:ml("Deleted", "已删除")];
            completionHandler(YES);
        }];
        deleteAction.image = [UIImage systemImageNamed:@"trash"];
        [actions addObject:deleteAction];
    }

    UISwipeActionsConfiguration *cfg = [UISwipeActionsConfiguration configurationWithActions:actions];
    cfg.performsFirstActionWithFullSwipe = YES;
    return cfg;
}

- (nullable UISwipeActionsConfiguration *)tableView:(UITableView *)tableView
leadingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (tableView != self.favoritesTable) return nil;
    return [self swipeActionsForFavoritesTableAtIndexPath:indexPath includeDelete:NO];
}

- (nullable UISwipeActionsConfiguration *)tableView:(UITableView *)tableView
trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (tableView != self.favoritesTable) return nil;
    return [self swipeActionsForFavoritesTableAtIndexPath:indexPath includeDelete:YES];
}

- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)indexPath {
    if (tableView != self.favoritesTable) return NO;
    if (indexPath.section == 0) return (self.favoriteItems.count > 0);
    if (indexPath.section == 1) return (self.recentItems.count > 0);
    return NO;
}

- (void)tableView:(UITableView *)tableView
commitEditingStyle:(UITableViewCellEditingStyle)editingStyle
forRowAtIndexPath:(NSIndexPath *)indexPath {
    if (tableView != self.favoritesTable || editingStyle != UITableViewCellEditingStyleDelete) return;
    if (indexPath.section == 0 && (NSUInteger)indexPath.row < self.favoriteItems.count) {
        [WLOCStorage.shared unfavoriteAtIndex:(NSUInteger)indexPath.row];
        [self updateFavoriteItems];
        [self updateLocatePane];
    } else if (indexPath.section == 1 && (NSUInteger)indexPath.row < self.recentItems.count) {
        [WLOCStorage.shared favoriteRecentAtIndex:(NSUInteger)indexPath.row];
        [self updateFavoriteItems];
        [self updateLocatePane];
    }
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (tableView == self.searchDropdownTable) {
        if (self.completerResults.count > 0 && (NSUInteger)indexPath.row < self.completerResults.count) {
            [self resolveSearchCompletion:self.completerResults[(NSUInteger)indexPath.row]];
            return;
        }
        [self applySearchResult:self.searchResults[(NSUInteger)indexPath.row]];
        return;
    }
    BOOL isRecent = (indexPath.section == 1);
    if (!isRecent && self.favoriteItems.count == 0) return;
    NSArray<WLOCFavorite *> *source = isRecent ? self.recentItems : self.favoriteItems;
    if ((NSUInteger)indexPath.row >= source.count) return;
    WLOCFavorite *fav = source[(NSUInteger)indexPath.row];
    self.userDidManuallySelect = YES;
    WLOCStorage.shared.lastAccuracy = fav.accuracy;
    WLOCStorage.shared.lastRandomRadius = fav.randomRadius;
    [self updateParamsPill];
    [self selectCoordinate:CLLocationCoordinate2DMake(fav.latitude, fav.longitude) name:fav.name address:nil];
    self.modeSegment.selectedSegmentIndex = 0;
    [self modeSegmentChanged];
}

@end
