#import "BTBProtocol.h"
#import "BTBCommon.h"

/*
 * 注意（arm64e + Linux clang 工具链的硬约束）：
 * 这里刻意不使用 completionHandler 形式的 block 接口，改用 NSURLSessionDataDelegate
 * 回调类。把自建 block 当对象交给系统（NSURLSession/UIKit）会在 arm64e 上因
 * 栈 block 的 isa 未签名而 SIGBUS，历史真机崩溃已验证过。
 */

static NSString *const kBTBHandledKey = @"com.ps.baidutbad.handled";

@class BTBProtocol;

@interface BTBInnerLoader : NSObject <NSURLSessionDataDelegate>
@property (nonatomic, weak) BTBProtocol *owner;
@property (nonatomic, strong) NSMutableData *buffer;
@property (nonatomic, strong) NSURLResponse *response;
@end

@interface BTBProtocol ()
- (void)innerDidFinishWithData:(NSData *)data response:(NSURLResponse *)response;
- (void)innerDidFail:(NSError *)error;
@end

@implementation BTBProtocol {
    NSURLSession *_innerSession;
    NSURLSessionDataTask *_innerTask;
    BTBInnerLoader *_loader;
    BOOL _completed;
}

#pragma mark - 拦截判定

+ (BOOL)canInitWithRequest:(NSURLRequest *)request {
    if (!BTBEnabled) return NO;
    if ([NSURLProtocol propertyForKey:kBTBHandledKey inRequest:request] != nil) return NO;
    NSURL *url = request.URL;
    NSString *scheme = url.scheme.lowercaseString;
    if (![scheme isEqualToString:@"http"] && ![scheme isEqualToString:@"https"]) return NO;
    BTBRule r = BTBRuleForURL(url);
    if (r == BTBRuleNone) return NO;
    if (!BTBCloseADRuleAllowed(r)) return NO;   /* 广告设置里关掉「超级会员去广告」→ 广告类请求整条放行 */
    return YES;
}

+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request {
    return request;
}

+ (BOOL)requestIsCacheEquivalent:(NSURLRequest *)a toRequest:(NSURLRequest *)b {
    return NO;
}

#pragma mark - 生命周期

static NSData *BTBReadStream(NSInputStream *stream) {
    if (!stream) return nil;
    [stream open];
    NSMutableData *out = [NSMutableData data];
    uint8_t buf[4096];
    while (stream.hasBytesAvailable) {
        NSInteger n = [stream read:buf maxLength:sizeof(buf)];
        if (n <= 0) break;
        [out appendBytes:buf length:(NSUInteger)n];
    }
    [stream close];
    return out;
}

- (void)startLoading {
    NSURL *url = self.request.URL;
    BTBRule rule = BTBRuleForURL(url);
    BTBLogEvent(@"[net] %@ rule=%ld %@", self.request.HTTPMethod ?: @"GET", (long)rule,
                url.absoluteString);

    NSData *canned = BTBCannedBodyForRule(rule);
    if (canned) {
        BTBLogEvent(@"[canned] rule=%ld len=%lu", (long)rule, (unsigned long)canned.length);
        [self finishWithData:canned statusCode:200 sourceHeaders:nil url:url];
        return;
    }

    NSMutableURLRequest *req = [self.request mutableCopy];
    [NSURLProtocol setProperty:@YES forKey:kBTBHandledKey inRequest:req];
    if (req.HTTPBody == nil && req.HTTPBodyStream != nil) {
        req.HTTPBody = BTBReadStream(req.HTTPBodyStream);
        req.HTTPBodyStream = nil;
    }

    NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    cfg.HTTPCookieStorage = [NSHTTPCookieStorage sharedHTTPCookieStorage];
    cfg.HTTPShouldSetCookies = YES;
    cfg.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    cfg.URLCache = nil;
    if (self.request.timeoutInterval > 0) {
        cfg.timeoutIntervalForRequest = self.request.timeoutInterval;
    }

    /* 内部会话不带 BTBProtocol，天然不会自我递归 */
    BTBShouldBypassInjection = YES;
    _loader = [[BTBInnerLoader alloc] init];
    _loader.owner = self;
    _loader.buffer = [NSMutableData data];
    NSOperationQueue *queue = [[NSOperationQueue alloc] init];
    queue.maxConcurrentOperationCount = 1;
    queue.name = @"BaiduTBad.Inner";
    _innerSession = [NSURLSession sessionWithConfiguration:cfg delegate:_loader delegateQueue:queue];
    BTBShouldBypassInjection = NO;

    _innerTask = [_innerSession dataTaskWithRequest:req];
    [_innerTask resume];
}

- (void)stopLoading {
    if (_completed) return;
    _completed = YES;
    [_innerTask cancel];
    _innerTask = nil;
    [_innerSession invalidateAndCancel];
    _innerSession = nil;
    _loader.owner = nil;
    _loader = nil;
}

#pragma mark - 内部回调

- (void)innerDidFinishWithData:(NSData *)data response:(NSURLResponse *)response {
    if (_completed) return;
    NSHTTPURLResponse *http = [response isKindOfClass:[NSHTTPURLResponse class]]
                              ? (NSHTTPURLResponse *)response : nil;
    NSData *body = data ?: [NSData data];
    NSURL *url = self.request.URL;
    BTBRule rule = BTBRuleForURL(url);
    if (!http || http.statusCode == 200) {
        NSData *rewritten = BTBRewriteBodyForRule(rule, body, url);
        if (rewritten) body = rewritten;
    }
    [self finishWithData:body statusCode:(http ? http.statusCode : 200)
           sourceHeaders:(http ? http.allHeaderFields : nil) url:url];
}

- (void)innerDidFail:(NSError *)error {
    if (_completed) return;
    _completed = YES;
    BTBLog(@"[err] %@ %@", self.request.URL.host, error.localizedDescription);
    [self.client URLProtocol:self didFailWithError:error];
    [_innerSession finishTasksAndInvalidate];
    _innerSession = nil;
    _innerTask = nil;
    _loader.owner = nil;
    _loader = nil;
}

#pragma mark - 回写

static BOOL BTBIsHopHeader(NSString *k) {
    NSString *l = k.lowercaseString;
    return [l isEqualToString:@"content-length"] ||
           [l isEqualToString:@"content-encoding"] ||
           [l isEqualToString:@"transfer-encoding"];
}

- (void)finishWithData:(NSData *)data
            statusCode:(NSInteger)status
         sourceHeaders:(NSDictionary *)headers
                   url:(NSURL *)url {
    if (_completed) return;
    _completed = YES;

    NSMutableDictionary *h = [NSMutableDictionary dictionary];
    if ([headers isKindOfClass:[NSDictionary class]]) {
        for (id k in headers) {
            NSString *key = [k description];
            if (BTBIsHopHeader(key)) continue;
            h[key] = headers[k];
        }
    }
    BOOL hasType = NO;
    for (NSString *k in h) {
        if ([k.lowercaseString isEqualToString:@"content-type"]) { hasType = YES; break; }
    }
    if (!hasType) h[@"Content-Type"] = @"application/json";
    h[@"Content-Length"] = [NSString stringWithFormat:@"%lu", (unsigned long)data.length];

    NSHTTPURLResponse *resp = [[NSHTTPURLResponse alloc] initWithURL:url
                                                          statusCode:status
                                                         HTTPVersion:@"HTTP/1.1"
                                                        headerFields:h];
    [self.client URLProtocol:self didReceiveResponse:resp
           cacheStoragePolicy:NSURLCacheStorageNotAllowed];
    if (data.length) [self.client URLProtocol:self didLoadData:data];
    [self.client URLProtocolDidFinishLoading:self];

    [_innerSession finishTasksAndInvalidate];
    _innerSession = nil;
    _innerTask = nil;
    _loader.owner = nil;
    _loader = nil;
}

@end

#pragma mark - 内部会话的 delegate

@implementation BTBInnerLoader

- (void)URLSession:(NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
didReceiveResponse:(NSURLResponse *)response
 completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler {
    self.response = response;
    self.buffer = [NSMutableData data];
    if (completionHandler) completionHandler(NSURLSessionResponseAllow);
}

- (void)URLSession:(NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
    didReceiveData:(NSData *)data {
    if (data.length) [self.buffer appendData:data];
}

- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
didCompleteWithError:(NSError *)error {
    BTBProtocol *owner = self.owner;
    if (!owner) return;
    if (error) {
        [owner innerDidFail:error];
    } else {
        [owner innerDidFinishWithData:self.buffer response:self.response];
    }
}

@end
