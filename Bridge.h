#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN
@interface Reader : NSObject
@property(copy,nullable) void (^update)(NSString *, NSArray<NSString *> *, long long, double, BOOL);
@property(nonatomic) long long blockBytes;
@property(nonatomic) long long limitBytes;
@property(nonatomic) long long offsetBytes;
@property(nonatomic,readonly) long long plannedBytes;
- (long long)lengthAt:(NSInteger)i NS_SWIFT_NAME(lengthAt(_:));
- (void)scan;
- (void)stop;
- (void)run:(NSInteger)index;
- (NSString *)inspect;
@end
NS_ASSUME_NONNULL_END
