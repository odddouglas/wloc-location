#import "WLOCBridgeClient.h"
#include "coords.h"
#include "localization.h"

NSNotificationName const WLOCActiveLocationDidChangeNotification = @"WLOCActiveLocationDidChangeNotification";

static NSString *const kBridgeBaseURL = @"https://gs-loc.apple.com/wloc-settings/save";
static NSString *const kMobileUA = @"Mozilla/5.0 (iPhone; CPU iPhone OS 16_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.6 Mobile/15E148 Safari/604.1";
static const NSUInteger kMaxRedirectHops = 5;
static const NSUInteger kMaxBodyBytes = 512 * 1024;

static NSString *wl(const char *en, const char *zh) {
    return [NSString stringWithUTF8String:wloc_text(en, zh)];
}

@implementation WLOCActiveLocation
@end

@implementation WLOCParsedLocation
@end

@interface WLOCNoRedirectDelegate : NSObject <NSURLSessionTaskDelegate>
@end

@implementation WLOCNoRedirectDelegate
- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
willPerformHTTPRedirection:(NSHTTPURLResponse *)response
        newRequest:(NSURLRequest *)request
 completionHandler:(void (^)(NSURLRequest * _Nullable))completionHandler {
    (void)session;
    (void)task;
    (void)response;
    (void)request;
    completionHandler(nil);
}
@end

@interface WLOCBridgeClient ()
@property(nonatomic, strong) NSURLSession *bridgeSession;
@end

@implementation WLOCBridgeClient

+ (instancetype)shared {
    static WLOCBridgeClient *instance;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [WLOCBridgeClient new];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        NSURLSessionConfiguration *config = NSURLSessionConfiguration.ephemeralSessionConfiguration;
        config.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
        config.timeoutIntervalForRequest = 10.0;
        config.timeoutIntervalForResource = 15.0;
        _bridgeSession = [NSURLSession sessionWithConfiguration:config];
    }
    return self;
}

- (NSString *)describeBridgeError:(NSError *)error response:(NSHTTPURLResponse *)httpResp rawBody:(NSData *)data {
    if (error) {
        NSInteger code = error.code;
        if (code == NSURLErrorServerCertificateUntrusted ||
            code == NSURLErrorServerCertificateHasBadDate ||
            code == NSURLErrorServerCertificateNotYetValid ||
            code == NSURLErrorServerCertificateHasUnknownRoot ||
            code == NSURLErrorClientCertificateRejected ||
            code == NSURLErrorSecureConnectionFailed) {
            return [NSString stringWithFormat:wl(
                "TLS certificate rejected (%ld).\n1) Open Setup tab -> Apply (Remove trustd rule) & reboot iPhone.\n2) Trust Shadowrocket CA in Settings -> General -> About -> Certificate Trust Settings.",
                "TLS 证书校验被拒绝（%ld）。\n1) 请先在「配置」页移除 trustd 规则并完整重启手机。\n2) 在 设置 -> 通用 -> 关于本机 -> 证书信任设置 中开启小火箭 CA 完全信任。"), (long)code];
        }
        return [NSString stringWithFormat:wl(
            "Network error (%ld): %@\nMake sure Shadowrocket VPN is connected.",
            "网络错误（%ld）：%@\n请确认小火箭 VPN 已开启并连接。"), (long)code, error.localizedDescription];
    }
    if (httpResp && httpResp.statusCode != 200) {
        return [NSString stringWithFormat:wl(
            "Bridge returned HTTP %ld.\nShadowrocket MITM / wloc.module is not intercepting gs-loc.apple.com.",
            "小火箭未拦截请求（HTTP %ld）。\n请确认已启用 wloc.module 且开启了 MITM（包含 gs-loc.apple.com）。"),
                (long)httpResp.statusCode];
    }
    if (!data || data.length == 0) {
        return wl(
            "Empty response. Check Shadowrocket MITM and wloc.module.",
            "返回内容为空，请检查小火箭 MITM 与 wloc.module 是否已启用。");
    }
    return wl(
        "Unexpected non-JSON response. Shadowrocket wloc-settings.js did not intercept this request.",
        "返回格式异常（非 JSON），wloc-settings.js 未成功拦截此请求。");
}

- (void)performBridgeRequest:(NSString *)urlString
                  completion:(void (^)(NSDictionary * _Nullable json, NSString * _Nullable errorMessage))completion {
    NSURL *url = [NSURL URLWithString:urlString];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url
                                                       cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                                   timeoutInterval:10.0];
    req.HTTPMethod = @"GET";
    [req setValue:@"no-cache" forHTTPHeaderField:@"Cache-Control"];

    NSURLSessionDataTask *task = [self.bridgeSession dataTaskWithRequest:req
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            NSHTTPURLResponse *httpResp = [response isKindOfClass:NSHTTPURLResponse.class] ? (NSHTTPURLResponse *)response : nil;
            if (error || !httpResp || httpResp.statusCode != 200 || !data || data.length == 0) {
                NSString *msg = [self describeBridgeError:error response:httpResp rawBody:data];
                dispatch_async(dispatch_get_main_queue(), ^{ completion(nil, msg); });
                return;
            }
            NSError *jsonErr = nil;
            id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:&jsonErr];
            if (jsonErr || ![obj isKindOfClass:NSDictionary.class]) {
                NSString *msg = [self describeBridgeError:nil response:httpResp rawBody:nil];
                dispatch_async(dispatch_get_main_queue(), ^{ completion(nil, msg); });
                return;
            }
            dispatch_async(dispatch_get_main_queue(), ^{ completion((NSDictionary *)obj, nil); });
        }];
    [task resume];
}

- (void)notifyActiveChanged {
    [NSNotificationCenter.defaultCenter postNotificationName:WLOCActiveLocationDidChangeNotification object:self];
}

- (void)queryActiveWithCompletion:(void (^)(WLOCActiveLocation * _Nullable, BOOL, NSString * _Nullable))completion {
    NSString *urlStr = [NSString stringWithFormat:@"%@?action=query", kBridgeBaseURL];
    [self performBridgeRequest:urlStr completion:^(NSDictionary *json, NSString *errorMessage) {
        if (errorMessage) {
            completion(nil, NO, errorMessage);
            return;
        }
        BOOL ok = [json[@"success"] boolValue];
        if (!ok) {
            self.lastActive = nil;
            [self notifyActiveChanged];
            completion(nil, NO, nil);
            return;
        }
        WLOCActiveLocation *active = [WLOCActiveLocation new];
        active.latitude = [json[@"latitude"] doubleValue];
        active.longitude = [json[@"longitude"] doubleValue];
        active.accuracy = [json[@"accuracy"] isKindOfClass:NSNumber.class] ? [json[@"accuracy"] integerValue] : 25;
        active.randomRadius = [json[@"randomRadius"] isKindOfClass:NSNumber.class] ? [json[@"randomRadius"] integerValue] : 0;
        active.updatedAt = [json[@"updatedAt"] isKindOfClass:NSString.class] ? json[@"updatedAt"] : nil;
        self.lastActive = active;
        [self notifyActiveChanged];
        completion(active, YES, nil);
    }];
}

- (void)saveLongitude:(double)longitude
             latitude:(double)latitude
             accuracy:(NSInteger)accuracy
         randomRadius:(NSInteger)randomRadius
           completion:(void (^)(BOOL, NSString * _Nullable))completion {
    NSString *urlStr = [NSString stringWithFormat:@"%@?lon=%.6f&lat=%.6f&acc=%ld&randomRadius=%ld",
                        kBridgeBaseURL, longitude, latitude, (long)MAX(1, accuracy), (long)MAX(0, randomRadius)];
    [self performBridgeRequest:urlStr completion:^(NSDictionary *json, NSString *errorMessage) {
        if (errorMessage) {
            completion(NO, errorMessage);
            return;
        }
        if ([json[@"success"] boolValue]) {
            WLOCActiveLocation *active = [WLOCActiveLocation new];
            active.latitude = latitude;
            active.longitude = longitude;
            active.accuracy = MAX(1, accuracy);
            active.randomRadius = MAX(0, randomRadius);
            self.lastActive = active;
            [self notifyActiveChanged];
            completion(YES, nil);
        } else {
            NSString *err = [json[@"error"] isKindOfClass:NSString.class] ? json[@"error"] : wl("Save failed", "写入失败");
            completion(NO, err);
        }
    }];
}

- (void)clearLocationWithCompletion:(void (^)(BOOL, NSString * _Nullable))completion {
    NSString *urlStr = [NSString stringWithFormat:@"%@?action=clear", kBridgeBaseURL];
    [self performBridgeRequest:urlStr completion:^(NSDictionary *json, NSString *errorMessage) {
        if (errorMessage) {
            completion(NO, errorMessage);
            return;
        }
        if ([json[@"success"] boolValue]) {
            self.lastActive = nil;
            [self notifyActiveChanged];
            completion(YES, nil);
        } else {
            NSString *err = [json[@"error"] isKindOfClass:NSString.class] ? json[@"error"] : wl("Clear failed", "清除失败");
            completion(NO, err);
        }
    }];
}

#pragma mark - On-device URL & Coordinate Parsing

- (WLOCParsedLocation *)parsedFromHit:(const wloc_coord_hit_t *)hit {
    double wgsLat = 0.0, wgsLon = 0.0;
    wloc_to_wgs84(hit->lat, hit->lon, hit->src, &wgsLat, &wgsLon);
    if (!wloc_in_range(wgsLat, wgsLon)) return nil;
    WLOCParsedLocation *res = [WLOCParsedLocation new];
    res.latitude = round(wgsLat * 1e6) / 1e6;
    res.longitude = round(wgsLon * 1e6) / 1e6;
    res.name = [NSString stringWithUTF8String:hit->name] ?: @"";
    return res;
}

- (BOOL)isFetchableURL:(NSURL *)url {
    if (!url) return NO;
    NSString *scheme = url.scheme.lowercaseString;
    if (![scheme isEqualToString:@"http"] && ![scheme isEqualToString:@"https"]) return NO;
    NSString *host = url.host.lowercaseString;
    if (!host || host.length == 0) return NO;
    if ([host isEqualToString:@"localhost"] || [host hasSuffix:@".local"] || [host hasSuffix:@".internal"]) return NO;
    if ([host hasPrefix:@"["]) return NO;
    NSRegularExpression *ipRe = [NSRegularExpression regularExpressionWithPattern:@"^\\d{1,3}(\\.\\d{1,3}){3}$" options:0 error:nil];
    if ([ipRe numberOfMatchesInString:host options:0 range:NSMakeRange(0, host.length)] > 0) return NO;
    return YES;
}

- (BOOL)isBaiduHost:(NSURL *)url {
    NSString *host = url.host.lowercaseString ?: @"";
    return [host isEqualToString:@"baidu.com"] || [host hasSuffix:@".baidu.com"];
}

- (void)expandURL:(NSURL *)curURL
          session:(NSURLSession *)session
         hopsLeft:(NSUInteger)hopsLeft
        originalIsBaidu:(BOOL)origIsBaidu
       completion:(void (^)(WLOCParsedLocation * _Nullable parsed, NSString * _Nullable errorMessage))completion {
    if (hopsLeft == 0 || ![self isFetchableURL:curURL]) {
        [session finishTasksAndInvalidate];
        NSString *msg = origIsBaidu
            ? wl("Baidu link requires web script. Open in browser until URL shows /poi/name/@x,y and paste that URL.",
                 "百度该链接需网页脚本取坐标，请在浏览器打开至地址栏含 /poi/名称/@数字,数字 后再复制粘贴。")
            : wl("Could not extract coordinates from link.", "未能从链接中解析出经纬度。");
        dispatch_async(dispatch_get_main_queue(), ^{ completion(nil, msg); });
        return;
    }

    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:curURL
                                                       cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                                   timeoutInterval:8.0];
    [req setValue:kMobileUA forHTTPHeaderField:@"User-Agent"];
    [req setValue:@"text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8" forHTTPHeaderField:@"Accept"];
    [req setValue:@"zh-CN,zh-Hans;q=0.9" forHTTPHeaderField:@"Accept-Language"];

    NSURLSessionDataTask *task = [session dataTaskWithRequest:req
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            if (error) {
                [session finishTasksAndInvalidate];
                dispatch_async(dispatch_get_main_queue(), ^{
                    completion(nil, [NSString stringWithFormat:wl("Link fetch failed: %@", "链接展开失败：%@"), error.localizedDescription]);
                });
                return;
            }
            NSHTTPURLResponse *httpResp = [response isKindOfClass:NSHTTPURLResponse.class] ? (NSHTTPURLResponse *)response : nil;
            NSString *loc = httpResp.allHeaderFields[@"Location"] ?: httpResp.allHeaderFields[@"location"];
            if (loc && loc.length > 0) {
                wloc_coord_hit_t hit;
                if (wloc_extract_from_string(loc.UTF8String, true, &hit)) {
                    [session finishTasksAndInvalidate];
                    WLOCParsedLocation *parsed = [self parsedFromHit:&hit];
                    dispatch_async(dispatch_get_main_queue(), ^{ completion(parsed, parsed ? nil : wl("Invalid coordinate range.", "坐标超出有效范围。")); });
                    return;
                }
                NSURL *nextURL = [NSURL URLWithString:loc relativeToURL:curURL].absoluteURL;
                if (nextURL && nextURL.absoluteString.length > 0 &&
                    wloc_extract_from_string(nextURL.absoluteString.UTF8String, true, &hit)) {
                    [session finishTasksAndInvalidate];
                    WLOCParsedLocation *parsed = [self parsedFromHit:&hit];
                    dispatch_async(dispatch_get_main_queue(), ^{ completion(parsed, parsed ? nil : wl("Invalid coordinate range.", "坐标超出有效范围。")); });
                    return;
                }
                [self expandURL:nextURL session:session hopsLeft:hopsLeft - 1 originalIsBaidu:origIsBaidu completion:completion];
                return;
            }

            if (response.URL.absoluteString.length > 0) {
                wloc_coord_hit_t hit;
                if (wloc_extract_from_string(response.URL.absoluteString.UTF8String, true, &hit)) {
                    [session finishTasksAndInvalidate];
                    WLOCParsedLocation *parsed = [self parsedFromHit:&hit];
                    dispatch_async(dispatch_get_main_queue(), ^{ completion(parsed, parsed ? nil : wl("Invalid coordinate range.", "坐标超出有效范围。")); });
                    return;
                }
            }

            if (data && data.length > 0) {
                NSUInteger cappedLen = MIN(data.length, kMaxBodyBytes);
                NSData *slice = (data.length > cappedLen) ? [data subdataWithRange:NSMakeRange(0, cappedLen)] : data;
                NSString *body = [[NSString alloc] initWithData:slice encoding:NSUTF8StringEncoding];
                if (!body) body = [[NSString alloc] initWithData:slice encoding:NSISOLatin1StringEncoding];
                if (body && body.length > 0) {
                    wloc_coord_hit_t hit;
                    if (wloc_extract_from_string(body.UTF8String, false, &hit)) {
                        [session finishTasksAndInvalidate];
                        WLOCParsedLocation *parsed = [self parsedFromHit:&hit];
                        dispatch_async(dispatch_get_main_queue(), ^{ completion(parsed, parsed ? nil : wl("Invalid coordinate range.", "坐标超出有效范围。")); });
                        return;
                    }
                    if ([self isBaiduHost:curURL] && wloc_extract_baidu_from_body(body.UTF8String, &hit)) {
                        [session finishTasksAndInvalidate];
                        WLOCParsedLocation *parsed = [self parsedFromHit:&hit];
                        dispatch_async(dispatch_get_main_queue(), ^{ completion(parsed, parsed ? nil : wl("Invalid coordinate range.", "坐标超出有效范围。")); });
                        return;
                    }
                }
            }

            [session finishTasksAndInvalidate];
            NSString *msg = origIsBaidu
                ? wl("Baidu link requires web script. Open in browser until URL shows /poi/name/@x,y and paste that URL.",
                     "百度该链接需网页脚本取坐标，请在浏览器打开至地址栏含 /poi/名称/@数字,数字 后再复制粘贴。")
                : wl("Could not extract coordinates from link.", "未能从链接中解析出经纬度。");
            dispatch_async(dispatch_get_main_queue(), ^{ completion(nil, msg); });
        }];
    [task resume];
}

- (void)parseInputText:(NSString *)input
            completion:(void (^)(WLOCParsedLocation * _Nullable, NSString * _Nullable))completion {
    NSString *trimmed = [input stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (trimmed.length == 0) {
        completion(nil, wl("Input is empty.", "输入为空。"));
        return;
    }

    NSRegularExpression *urlRe = [NSRegularExpression regularExpressionWithPattern:@"https?://[^\\s'\"<>]+"
                                                                           options:NSRegularExpressionCaseInsensitive
                                                                             error:nil];
    NSTextCheckingResult *match = [urlRe firstMatchInString:trimmed options:0 range:NSMakeRange(0, trimmed.length)];
    NSString *target = match ? [trimmed substringWithRange:match.range] : trimmed;

    wloc_coord_hit_t hit;
    if (wloc_extract_from_string(target.UTF8String, true, &hit)) {
        WLOCParsedLocation *parsed = [self parsedFromHit:&hit];
        completion(parsed, parsed ? nil : wl("Coordinates out of range.", "解析出的坐标超出合法范围。"));
        return;
    }

    if (match) {
        NSURL *startURL = [NSURL URLWithString:target];
        if (startURL) {
            NSURLSessionConfiguration *config = NSURLSessionConfiguration.ephemeralSessionConfiguration;
            config.timeoutIntervalForRequest = 8.0;
            NSURLSession *session = [NSURLSession sessionWithConfiguration:config
                                                                  delegate:[WLOCNoRedirectDelegate new]
                                                             delegateQueue:nil];
            [self expandURL:startURL
                    session:session
                   hopsLeft:kMaxRedirectHops
            originalIsBaidu:[self isBaiduHost:startURL]
                 completion:completion];
            return;
        }
    }

    completion(nil, nil);
}

@end
