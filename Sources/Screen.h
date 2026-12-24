#import <Cocoa/Cocoa.h>
NS_ASSUME_NONNULL_BEGIN
@interface FilmView : NSView
- (instancetype)init;
@property(nonatomic, readonly) BOOL available;
@property(nonatomic, readonly) BOOL extendedOutput;
@property(nonatomic, readonly) NSInteger surfaceBits;
- (BOOL)configureOutput:(NSString *)primaries;
- (BOOL)send:(NSArray<NSString *> *)args;
- (nullable NSString *)read:(NSString *)prop;
- (BOOL)write:(NSString *)key value:(NSString *)value;
- (NSArray<NSString *> *)poll;
- (void)shutdown;
@end
FOUNDATION_EXPORT BOOL FilmThumbnail(NSString *source, NSString *target);
NS_ASSUME_NONNULL_END
