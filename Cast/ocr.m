#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#import <Vision/Vision.h>
#include "ocr.h"

// One line per piece of text: top, height, left, text. Fractions of the picture.
char *lumaRecognize(const void *gray, int width, int height, const char *languages) {
  @autoreleasepool {
    NSData *data = [NSData dataWithBytes:gray length:(NSUInteger)width * height];
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)data);
    CGColorSpaceRef space = CGColorSpaceCreateDeviceGray();
    CGImageRef image = CGImageCreate(width, height, 8, 8, width, space, (CGBitmapInfo)kCGImageAlphaNone,
                                     provider, NULL, false, kCGRenderingIntentDefault);
    CGColorSpaceRelease(space);
    CGDataProviderRelease(provider);
    if (!image) return NULL;
    VNRecognizeTextRequest *request = [VNRecognizeTextRequest new];
    request.recognitionLevel = VNRequestTextRecognitionLevelAccurate;
    request.recognitionLanguages = [@(languages) componentsSeparatedByString:@","];
    request.usesLanguageCorrection = YES;
    VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCGImage:image options:@{}];
    BOOL done = [handler performRequests:@[ request ] error:nil];
    CGImageRelease(image);
    if (!done) return NULL;
    NSMutableString *lines = [NSMutableString string];
    for (VNRecognizedTextObservation *found in request.results) {
      NSString *text = [found topCandidates:1].firstObject.string;
      if (!text.length) continue;
      CGRect box = found.boundingBox;
      text = [[text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]
          componentsJoinedByString:@" "];
      [lines appendFormat:@"%f %f %f %@\n", 1 - CGRectGetMaxY(box), box.size.height, box.origin.x, text];
    }
    return strdup(lines.UTF8String);
  }
}
