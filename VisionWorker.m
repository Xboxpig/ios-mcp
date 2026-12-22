#import "ScreenManager.h"
#import <Vision/Vision.h>
#import <ImageIO/ImageIO.h>
#include <unistd.h>
#include <arpa/inet.h>
#define OCR_LOG(...) ((void)0)

static NSArray<NSString *> *OCRSupportedLanguages(VNRecognizeTextRequest *request, NSError **error) API_AVAILABLE(ios(13.0)) {
    if (@available(iOS 15.0, *)) {
        return [request supportedRecognitionLanguagesAndReturnError:error];
    }
    return [VNRecognizeTextRequest supportedRecognitionLanguagesForTextRecognitionLevel:request.recognitionLevel
                                                                               revision:request.revision error:error];
}

// Preserve priority order. Accept case/underscore variations and bare language codes such as
// "en", but never silently drop an unsupported language (notably Chinese in the fast path).
static NSArray<NSString *> *OCRResolveLanguages(NSArray<NSString *> *languages, NSArray<NSString *> *supported) {
    NSMutableArray *resolved = [NSMutableArray array];
    for (NSString *language in languages) {
        NSString *tag = [language stringByReplacingOccurrencesOfString:@"_" withString:@"-"];
        NSString *match = nil;
        for (NSString *candidate in supported) {
            if ([tag caseInsensitiveCompare:candidate] == NSOrderedSame) { match = candidate; break; }
        }
        if (!match && tag.length && ![tag containsString:@"-"]) {
            NSString *prefix = [[tag lowercaseString] stringByAppendingString:@"-"];
            for (NSString *candidate in supported) {
                if ([[candidate lowercaseString] hasPrefix:prefix]) { match = candidate; break; }
            }
        }
        if (!match) return nil;
        if (![resolved containsObject:match]) [resolved addObject:match];
    }
    return resolved;
}

static NSString *OCRErrorDescription(NSError *error) {
    NSMutableArray *parts = [NSMutableArray array];
    // Keep the Core ML cause, not just Vision's generic "internal error" message.
    for (NSUInteger depth = 0; error && depth < 4; depth++) {
        [parts addObject:[NSString stringWithFormat:@"%@ (%@:%ld)", error.localizedDescription,
                          error.domain, (long)error.code]];
        error = error.userInfo[NSUnderlyingErrorKey];
    }
    return parts.count ? [parts componentsJoinedByString:@"; "] : @"Vision OCR failed";
}

// Vision should see upright text even though the framebuffer remains in fixed orientation.
static CGImagePropertyOrientation OCROrientation(UIInterfaceOrientation orientation) {
    switch (orientation) {
        case UIInterfaceOrientationLandscapeLeft: return kCGImagePropertyOrientationLeft;
        case UIInterfaceOrientationLandscapeRight: return kCGImagePropertyOrientationRight;
        case UIInterfaceOrientationPortraitUpsideDown: return kCGImagePropertyOrientationDown;
        default: return kCGImagePropertyOrientationUp;
    }
}

// Downsample a CGImage so its longest edge is at most maxEdge pixels, via CoreGraphics.
// Vision text recognition does not need full-resolution input; shrinking a large iPad
// capture (e.g. 1620x2160) cuts recognition time several fold. Returns NULL if no
// downsample is needed or on failure (caller then keeps the original). Coordinate mapping is
// unaffected: Vision reports normalized boxes, which are mapped back onto the screen point size.
static CGImageRef OCRCreateDownsampled(CGImageRef src, CGFloat maxEdge) CF_RETURNS_RETAINED {
    if (!src) return NULL;
    size_t w = CGImageGetWidth(src);
    size_t h = CGImageGetHeight(src);
    size_t longEdge = MAX(w, h);
    if (longEdge == 0 || longEdge <= (size_t)maxEdge) return NULL;

    double scale = maxEdge / (double)longEdge;
    size_t nw = (size_t)(w * scale);
    size_t nh = (size_t)(h * scale);
    if (nw == 0 || nh == 0) return NULL;

    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(NULL, nw, nh, 8, 0, cs,
                                             kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(cs);
    if (!ctx) return NULL;
    CGContextSetInterpolationQuality(ctx, kCGInterpolationMedium);
    CGContextDrawImage(ctx, CGRectMake(0, 0, nw, nh), src);
    CGImageRef out = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    return out;
}

static NSDictionary *recognize(UIImage *image, MCPScreenGeometry geometry, NSArray<NSString *> *languages,
                               double minConfidence,
                                      NSDictionary *region,
                                        BOOL fast,
                                       NSString **error) {
    if (error) *error = nil;
    CGRect requestedRegion = CGRectZero;
    if (region) requestedRegion = CGRectMake([region[@"x"] doubleValue], [region[@"y"] doubleValue],
                                            [region[@"width"] doubleValue], [region[@"height"] doubleValue]);

    if (@available(iOS 13.0, *)) {

        if (!image || !image.CGImage) {
            if (error) *error = @"Failed to capture screen for OCR";
            return nil;
        }

        // Vision's oriented image uses interface coordinates. Public regions/results use fixed
        // screenshot points. Do not derive either from UIImage.scale (Display Zoom differs).
        CGSize pointSize = geometry.interfaceBounds.size;
        CGFloat W = pointSize.width;
        CGFloat H = pointSize.height;
        if (W < 1.0 || H < 1.0) {
            if (error) *error = @"Failed to determine screen point size for OCR";
            return nil;
        }

        __block NSArray<VNRecognizedTextObservation *> *observations = nil;
        __block NSError *visionError = nil;

        VNRecognizeTextRequest *request = [[VNRecognizeTextRequest alloc] initWithCompletionHandler:^(VNRequest *req, NSError *err) {
            visionError = err;
            observations = (NSArray<VNRecognizedTextObservation *> *)req.results;
        }];
        request.recognitionLevel = fast ? VNRequestTextRecognitionLevelFast : VNRequestTextRecognitionLevelAccurate;
        NSArray *requestedLanguages = languages.count ? languages : @[@"en-US"];
        // iOS 13 / revision 1 cannot recognize Chinese. Never force a newer revision.
        // Prefer Chinese+English only if THIS revision's accurate path supports both.
        if (!languages.count) {
            if (@available(iOS 14.0, *)) {
                VNRequestTextRecognitionLevel selectedLevel = request.recognitionLevel;
                request.recognitionLevel = VNRequestTextRecognitionLevelAccurate;
                NSArray *accurateLanguages = OCRSupportedLanguages(request, nil);
                if (OCRResolveLanguages(@[@"zh-Hans", @"en-US"], accurateLanguages))
                    requestedLanguages = @[@"zh-Hans", @"en-US"];
                request.recognitionLevel = selectedLevel;
            }
        }
        NSMutableArray *adjustments = [NSMutableArray array];
        NSError *languageError = nil;
        NSArray *supported = OCRSupportedLanguages(request, &languageError);
        NSArray *resolved = supported ? OCRResolveLanguages(requestedLanguages, supported) : nil;
        if (supported && !resolved && fast) {
            // fast is a speed preference, not permission to switch to a Latin-only recognizer.
            request.recognitionLevel = VNRequestTextRecognitionLevelAccurate;
            languageError = nil;
            supported = OCRSupportedLanguages(request, &languageError);
            resolved = supported ? OCRResolveLanguages(requestedLanguages, supported) : nil;
            [adjustments addObject:@"fast_unsupported_languages"];
        }
        if (!resolved) {
            if (error) *error = languageError ? OCRErrorDescription(languageError) :
                [NSString stringWithFormat:@"OCR languages %@ are not supported by Vision revision %lu on this device. Supported languages: %@",
                 requestedLanguages, (unsigned long)request.revision, supported ?: @[]];
            return nil;
        }
        request.recognitionLanguages = resolved;
        request.usesLanguageCorrection = request.recognitionLevel == VNRequestTextRecognitionLevelAccurate;
        // Run accurate recognition on CPU from the first attempt. This avoids the failing
        // default compute path seen on some devices without changing language/model support.
        request.usesCPUOnly = YES;

        NSDictionary *recognition = @{
            @"engine": @"vision", @"worker_pid": @(getpid()),
            @"requested_level": fast ? @"fast" : @"accurate",
            @"level": request.recognitionLevel == VNRequestTextRecognitionLevelFast ? @"fast" : @"accurate",
            @"languages": request.recognitionLanguages,
            @"revision": @(request.revision),
            @"uses_cpu_only": @(request.usesCPUOnly),
            @"adjustments": adjustments
        };
        NSDictionary *screen = @{@"width": @((int)round(geometry.fixedBounds.size.width)),
                                 @"height": @((int)round(geometry.fixedBounds.size.height)),
                                 @"coordinate_space": @"fixed"};

        // Limit OCR to a region of interest if provided (Vision uses normalized, origin bottom-left).
        // The ROI is kept so observation boxes, which Vision normalizes against the ROI rather than
        // the full image, can be mapped back to full-image space below.
        CGRect roi = CGRectMake(0, 0, 1, 1);
        if (region) {
            // Clip before rotating so even very large finite inputs cannot overflow the transform.
            CGRect clippedRegion = CGRectIntersection(requestedRegion, geometry.fixedBounds);
            if (CGRectIsNull(clippedRegion) || CGRectIsEmpty(clippedRegion)) {
                // Do not leave Vision's default full-screen ROI in place for an empty intersection.
                OCR_LOG(@"empty region: no intersection with screen");
                return @{@"texts": @[], @"count": @0, @"recognition": recognition, @"screen": screen};
            }
            CGRect orientedRegion = CGRectApplyAffineTransform(clippedRegion,
                                             CGAffineTransformInvert(geometry.interfaceToFixed));
            double left = MAX(0.0, MIN(CGRectGetMinX(orientedRegion), W));
            double top = MAX(0.0, MIN(CGRectGetMinY(orientedRegion), H));
            double right = MAX(left, MIN(CGRectGetMaxX(orientedRegion), W));
            double bottom = MAX(top, MIN(CGRectGetMaxY(orientedRegion), H));
            if (right <= left || bottom <= top) {
                return @{@"texts": @[], @"count": @0, @"recognition": recognition, @"screen": screen};
            }
            roi = CGRectMake(left / W,
                             (H - bottom) / H,  // flip Y to bottom-left origin
                             (right - left) / W,
                             (bottom - top) / H);
            request.regionOfInterest = roi;
        }

        // Downsample large captures before OCR (longest edge cap). Speeds up Vision on
        // high-res iPad screens; coordinates still map back via the captured screen geometry.
        CGImageRef ocrImage = image.CGImage;
        CGImageRef downsampled = OCRCreateDownsampled(image.CGImage, 1600.0);
        if (downsampled) ocrImage = downsampled;

        CGImagePropertyOrientation orientation = OCROrientation(geometry.interfaceOrientation);
        // Create the full-range bi-planar buffer in CPU memory. CLI workers may
        // lack an IOSurface allocator even though ordinary CV buffers work.
        size_t width = CGImageGetWidth(ocrImage) & ~(size_t)1;
        size_t height = CGImageGetHeight(ocrImage) & ~(size_t)1;
        CVPixelBufferRef pixel = NULL;
        BOOL prepared = NO;
        if (width && height && CVPixelBufferCreate(NULL, width, height,
                kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, NULL, &pixel) == kCVReturnSuccess &&
                CVPixelBufferLockBaseAddress(pixel,0) == kCVReturnSuccess) {
            CGColorSpaceRef gray = CGColorSpaceCreateDeviceGray();
            CGContextRef ctx = CGBitmapContextCreate(CVPixelBufferGetBaseAddressOfPlane(pixel,0),
                width,height,8,CVPixelBufferGetBytesPerRowOfPlane(pixel,0),gray,kCGImageAlphaNone);
            CGColorSpaceRelease(gray);
            if (ctx) {
                CGContextDrawImage(ctx,CGRectMake(0,0,width,height),ocrImage);
                CGContextRelease(ctx);
                memset(CVPixelBufferGetBaseAddressOfPlane(pixel,1),128,
                       CVPixelBufferGetBytesPerRowOfPlane(pixel,1)*CVPixelBufferGetHeightOfPlane(pixel,1));
                prepared = YES;
            }
            CVPixelBufferUnlockBaseAddress(pixel,0);
        }
        VNImageRequestHandler *handler = prepared ?
            [[VNImageRequestHandler alloc] initWithCVPixelBuffer:pixel orientation:orientation options:@{}] :
            [[VNImageRequestHandler alloc] initWithCGImage:ocrImage orientation:orientation options:@{}];
        NSError *performError = nil;
        BOOL ok = [handler performRequests:@[request] error:&performError];
        if (pixel) CVPixelBufferRelease(pixel);
        if (downsampled) CGImageRelease(downsampled);
        if (!ok || visionError) {
            NSString *msg = OCRErrorDescription(performError ?: visionError);
            if (error) *error = msg;
            OCR_LOG(@"failed: %@", msg);
            return nil;
        }

        NSMutableArray<NSDictionary *> *texts = [NSMutableArray array];
        for (VNRecognizedTextObservation *obs in observations) {
            VNRecognizedText *top = [[obs topCandidates:1] firstObject];
            if (!top) continue;
            double conf = top.confidence;
            if (conf < minConfidence) continue;

            NSString *str = top.string ?: @"";
            if (str.length == 0) continue;

            // boundingBox is normalized (0..1), origin bottom-left, and relative to the ROI rather
            // than the whole image. Compose it back into full-image space before scaling to points;
            // roi is the full unit rect when no region was requested, making this a no-op then.
            CGRect bb = obs.boundingBox;
            double fx = roi.origin.x + bb.origin.x * roi.size.width;
            double fy = roi.origin.y + bb.origin.y * roi.size.height;
            double fw = bb.size.width * roi.size.width;
            double fh = bb.size.height * roi.size.height;

            double x = fx * W;
            double w = fw * W;
            double h = fh * H;
            double y = (1.0 - fy - fh) * H; // flip Y to top-left origin

            CGRect fixedRect = CGRectApplyAffineTransform(CGRectMake(x, y, w, h), geometry.interfaceToFixed);
            int ix = (int)round(fixedRect.origin.x), iy = (int)round(fixedRect.origin.y);
            int iw = (int)round(fixedRect.size.width), ih = (int)round(fixedRect.size.height);

            [texts addObject:@{
                @"text": str,
                @"confidence": @(round(conf * 100) / 100.0),
                @"rect": @{@"x": @(ix), @"y": @(iy), @"width": @(iw), @"height": @(ih)},
                @"tap": @{@"x": @(ix + iw / 2), @"y": @(iy + ih / 2)}
            }];
        }

        OCR_LOG(@"ok count=%lu recognition=%@", (unsigned long)texts.count, recognition);
        return @{
            @"texts": texts,
            @"count": @(texts.count),
            @"recognition": recognition,
            @"screen": screen
        };
    }

    if (error) *error = @"OCR requires iOS 13 or later";
    return nil;
}

static BOOL transferBytes(void *bytes, size_t length, BOOL sending) {
    while (length) {
        ssize_t n = sending ? write(1,bytes,length) : read(0,bytes,length);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return NO;
        bytes = (char *)bytes+n;
        length -= n;
    }
    return YES;
}

int main(void) {
    for (;;) @autoreleasepool {
        uint32_t length;
        if (!transferBytes(&length,4,NO)) return 0;
        length = ntohl(length);
        if (!length || length > 32*1024*1024) return 1;
        NSMutableData *body = [NSMutableData dataWithLength:length];
        if (!transferBytes(body.mutableBytes,length,NO)) return 1;
        NSDictionary *args = [NSJSONSerialization JSONObjectWithData:body options:0 error:NULL];
        if (![args isKindOfClass:NSDictionary.class]) return 1;
        NSData *geometry = [[NSData alloc] initWithBase64EncodedString:args[@"geometry"] options:0];
        MCPScreenGeometry g;
        if (geometry.length != sizeof(g)) return 1;
        [geometry getBytes:&g length:sizeof(g)];
        NSData *png = [[NSData alloc] initWithBase64EncodedString:args[@"image"] options:0];
        NSString *error = nil;
        NSDictionary *result = recognize([UIImage imageWithData:png],g,args[@"languages"],
            [args[@"confidence"] doubleValue],[args[@"region"] count] ? args[@"region"] : nil,
            [args[@"fast"] boolValue],&error);
        NSData *out = [NSJSONSerialization dataWithJSONObject:result ?: @{@"error":error ?: @"Vision failed"}
                                                      options:0 error:NULL];
        if (!out.length || out.length > 1024*1024) return 1;
        length = htonl((uint32_t)out.length);
        if (!transferBytes(&length,4,YES) || !transferBytes((void *)out.bytes,out.length,YES)) return 1;
    }
}
