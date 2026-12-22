#import "VisionOCREngine.h"
#import "ScreenManager.h"
#import "MCPLogger.h"
#import <UIKit/UIKit.h>
#import "MCPOCRWorker.h"
#import <ImageIO/ImageIO.h>
#import <math.h>

#define OCR_LOG(fmt, ...) [MCPLogger log:@"[OCR] engine=vision " fmt, ##__VA_ARGS__]

@implementation VisionOCREngine

+ (instancetype)sharedInstance {
    static VisionOCREngine *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[VisionOCREngine alloc] init];
    });
    return instance;
}

static BOOL OCRParseRegion(NSDictionary *region, CGRect *outRect, NSString **error) {
    if (error) *error = nil;
    if (!region) return YES;
    if (![region isKindOfClass:[NSDictionary class]]) {
        if (error) *error = @"Invalid region: expected an object with x, y, width and height";
        return NO;
    }
    NSArray<NSString *> *keys = @[@"x", @"y", @"width", @"height"];
    double values[4];
    for (NSUInteger i = 0; i < keys.count; i++) {
        id value = region[keys[i]];
        if (![value isKindOfClass:[NSNumber class]] ||
            CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID() ||
            !isfinite([value doubleValue])) {
            if (error) *error = [NSString stringWithFormat:@"Invalid region.%@: expected a finite number", keys[i]];
            return NO;
        }
        values[i] = [value doubleValue];
    }
    if (values[2] <= 0 || values[3] <= 0) {
        if (error) *error = @"Invalid region: width and height must be greater than 0";
        return NO;
    }
    if (!isfinite(values[0] + values[2]) || !isfinite(values[1] + values[3])) {
        if (error) *error = @"Invalid region: x + width and y + height must be finite";
        return NO;
    }
    if (outRect) *outRect = CGRectMake(values[0], values[1], values[2], values[3]);
    return YES;
}

+ (BOOL)validateRegion:(NSDictionary *)region error:(NSString **)error {
    return OCRParseRegion(region, NULL, error);
}

- (NSDictionary *)recognizeTextWithLanguages:(NSArray<NSString *> *)languages
                               minConfidence:(double)minConfidence
                                      region:(NSDictionary *)region
                                        fast:(BOOL)fast
                                       error:(NSString **)error {
    if (error) *error = nil;
    CGRect requestedRegion = CGRectZero;
    if (!OCRParseRegion(region, &requestedRegion, error)) return nil;

    static NSLock *gate;
    static MCPOCRWorker *worker;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ gate = [NSLock new]; worker = [MCPOCRWorker new]; });
    if (![gate tryLock]) { if (error) *error = @"Vision busy"; return nil; }
    @try {
        MCPOCRRequestContext *context = [MCPOCRRequestContext current];
        if (!context) {
            context = [MCPOCRRequestContext new];
            context.clientSocket = -1;
            context.deadline = NSProcessInfo.processInfo.systemUptime + 30;
        }
        MCPScreenGeometry g = {0};
        UIImage *image = [[ScreenManager sharedInstance] captureScreenImageWithGeometry:&g];
        NSData *png = image.CGImage ? UIImagePNGRepresentation(image) : nil;
        if (!png.length || png.length > 24*1024*1024 || [context shouldStop]) {
            if (error) *error = @"Vision capture failed or cancelled";
            return nil;
        }
        NSDictionary *payload = @{
            @"geometry": [[NSData dataWithBytes:&g length:sizeof(g)] base64EncodedStringWithOptions:0],
            @"image": [png base64EncodedStringWithOptions:0], @"fast": @(fast),
            @"confidence": @(minConfidence), @"languages": languages ?: @[], @"region": region ?: @{}
        };
        return [worker exchange:payload worker:@"mcp-vision-worker" context:context error:error];
    } @finally {
        [gate unlock];
    }
}
@end
