#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN
@interface Reader : NSObject
@property(copy,nullable) void (^update)(NSString *, NSArray<NSString *> *, long long, double, BOOL);
- (void)scan;
- (void)stop;
- (void)run:(NSInteger)index;
- (NSString *)inspect;
@end
NS_ASSUME_NONNULL_END
