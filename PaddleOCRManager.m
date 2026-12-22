#import "MCPOCRWorker.h"
#import "PaddleOCRManager.h"
#import "ScreenManager.h"
#import "MCPProcessUtil.h"
#import "MCPLogger.h"
#import "MCPOCRRequestContext.h"
#import <ImageIO/ImageIO.h>
#include <arpa/inet.h>
#include <fcntl.h>
#include <poll.h>
#include <spawn.h>
#include <signal.h>
#include <sys/socket.h>
#include <sys/select.h>
#include <sys/wait.h>
#include <unistd.h>
#include <math.h>

@implementation PaddleOCRManager {
    NSLock *_gate;
    MCPOCRWorker *_worker;
}
+ (instancetype)sharedInstance {
    static PaddleOCRManager *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ instance = [self new]; });
    return instance;
}
- (instancetype)init {
    if ((self = [super init])) { _gate = [NSLock new]; _worker = [MCPOCRWorker new]; }
    return self;
}
- (NSDictionary *)recognizeTextWithLanguages:(NSArray<NSString *> *)languages minConfidence:(double)minConfidence
                                      region:(NSDictionary *)region fast:(BOOL)fast error:(NSString **)error {
    if (error) *error = nil;
    if (NSThread.isMainThread) { if (error) *error = @"PaddleOCR: call from a background thread"; return nil; }
    for (NSString *language in languages) {
        NSString *tag = [[language stringByReplacingOccurrencesOfString:@"_" withString:@"-"] lowercaseString];
        if (![@[@"zh", @"zh-hans", @"zh-hant", @"zh-cn", @"zh-tw", @"en", @"en-us", @"en-gb"] containsObject:tag]) {
            if (error) *error = [NSString stringWithFormat:@"PaddleOCR: unsupported recognition language %@ (model supports Chinese and English)", language];
            return nil;
        }
    }
    if (![_gate tryLock]) { if (error) *error = @"PaddleOCR: busy (1 active request, queue limit 0); retry later"; return nil; }
    @try {
        MCPOCRRequestContext *context = [MCPOCRRequestContext current];
        if (!context) { context = [MCPOCRRequestContext new]; context.clientSocket = -1; context.deadline = NSProcessInfo.processInfo.systemUptime + 30; }
        if ([context shouldStop]) { if (error) *error = @"PaddleOCR: request cancelled or timed out"; return nil; }
        MCPScreenGeometry geometry;
        UIImage *image = [[ScreenManager sharedInstance] captureScreenImageWithGeometry:&geometry];
        if (!image.CGImage) { if (error) *error = @"PaddleOCR: screen capture failed"; return nil; }
        size_t pw = CGImageGetWidth(image.CGImage), ph = CGImageGetHeight(image.CGImage);
        if (!pw || !ph || pw > 8192 || ph > 8192 || pw * ph > 16000000) {
            if (error) *error = @"PaddleOCR: screenshot exceeds 16 megapixel / 8192 edge limit"; return nil;
        }
        double W = geometry.interfaceBounds.size.width, H = geometry.interfaceBounds.size.height;
        if (W < 1 || H < 1) { if (error) *error = @"PaddleOCR: invalid screen geometry"; return nil; }
        CGRect fixedRegion = geometry.fixedBounds;
        if (region) fixedRegion = CGRectIntersection(fixedRegion, CGRectMake([region[@"x"] doubleValue], [region[@"y"] doubleValue],
                                                            [region[@"width"] doubleValue], [region[@"height"] doubleValue]));
        NSMutableDictionary *recognition = [@{@"engine": @"paddleocr", @"provider": @"CPUExecutionProvider",
            @"runtime": @"onnxruntime-1.20.1", @"model": @"PP-OCRv5_mobile", @"uses_cpu_only": @YES,
            @"requested_level": fast ? @"fast" : @"accurate", @"level": @"mobile", @"languages": @[@"zh-Hans", @"en-US"],
            @"revision": @5, @"adjustments": @[@"fixed_mobile_model"], @"confidence_metric": @"mean_ctc_probability"} mutableCopy];
        NSDictionary *screen = @{@"width": @((int)round(geometry.fixedBounds.size.width)),
            @"height": @((int)round(geometry.fixedBounds.size.height)), @"coordinate_space": @"fixed"};
        if (CGRectIsNull(fixedRegion) || CGRectIsEmpty(fixedRegion))
            return @{@"texts": @[], @"count": @0, @"recognition": recognition, @"screen": screen};
        CGRect oriented = CGRectApplyAffineTransform(fixedRegion, CGAffineTransformInvert(geometry.interfaceToFixed));
        oriented = CGRectIntersection(oriented, CGRectMake(0, 0, W, H));
        int orientation = 1;
        if (geometry.interfaceOrientation == UIInterfaceOrientationLandscapeLeft) orientation = 8;
        else if (geometry.interfaceOrientation == UIInterfaceOrientationLandscapeRight) orientation = 6;
        else if (geometry.interfaceOrientation == UIInterfaceOrientationPortraitUpsideDown) orientation = 3;
        NSData *png = UIImagePNGRepresentation(image);
        if (!png || png.length > 24 * 1024 * 1024) { if (error) *error = @"PaddleOCR: image encoding failed or exceeds 24 MB"; return nil; }
        NSDictionary *payload = @{@"image": [png base64EncodedStringWithOptions:0], @"orientation": @(orientation),
            @"min_confidence": @(minConfidence), @"roi": @[@(oriented.origin.x / W), @(oriented.origin.y / H),
            @(oriented.size.width / W), @(oriented.size.height / H)]};
        NSDictionary *result = [_worker exchange:payload worker:@"mcp-ocr-worker" context:context error:error];
        if (!result) return nil;
        recognition[@"worker_pid"] = result[@"worker_pid"];
        NSMutableArray *texts = [NSMutableArray array];
        for (NSDictionary *item in result[@"texts"]) {
            NSArray *b = item[@"box"];
            if (![b isKindOfClass:NSArray.class] || b.count != 4) { [_worker stopWorker]; if (error) *error = @"PaddleOCR: malformed box"; return nil; }
            CGRect rect = CGRectApplyAffineTransform(CGRectMake([b[0] doubleValue] * W, [b[1] doubleValue] * H,
                                         [b[2] doubleValue] * W, [b[3] doubleValue] * H), geometry.interfaceToFixed);
            rect = CGRectIntersection(rect, fixedRegion);
            if (CGRectIsEmpty(rect) || CGRectIsNull(rect)) continue;
            int x = round(rect.origin.x), y = round(rect.origin.y), w = round(rect.size.width), h = round(rect.size.height);
            [texts addObject:@{@"text": item[@"text"], @"confidence": @(round([item[@"confidence"] doubleValue] * 100) / 100),
                @"rect": @{@"x": @(x), @"y": @(y), @"width": @(w), @"height": @(h)}, @"tap": @{@"x": @(x + w / 2), @"y": @(y + h / 2)}}];
        }
        [MCPLogger log:@"[OCR] engine=paddleocr provider=CPUExecutionProvider pid=%d count=%lu", [result[@"worker_pid"] intValue], (unsigned long)texts.count];
        return @{@"texts": texts, @"count": @(texts.count), @"recognition": recognition, @"screen": screen};
    } @catch (NSException *exception) {
        [_worker stopWorker];
        if (error) *error = [NSString stringWithFormat:@"PaddleOCR: %@", exception.reason];
        return nil;
    } @finally { [_gate unlock]; }
}
@end
