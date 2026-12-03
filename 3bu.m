#import <Foundation/Foundation.h>
#import <CoreMotion/CoreMotion.h>
#import <HealthKit/HealthKit.h>
#import <objc/runtime.h>

static BOOL IsLedongliApp(void) {
    NSString *bundleID = [[NSBundle mainBundle] bundleIdentifier];
    return [bundleID isEqualToString:@"cn.ledongli.ledongli"];
}

// 核心智能基线算法：保留今日启用前已走步数不变，仅对新增步数按 3 倍放大；次日自动从 0 开始全天 3 倍
static NSInteger CalculateSmartTripledSteps(NSInteger realSteps, NSDate *queryStartDate) {
    if (realSteps <= 0) return 0;

    NSDate *now = [NSDate date];
    NSCalendar *calendar = [NSCalendar currentCalendar];
    NSDate *startOfToday = [calendar startOfDayForDate:now];

    // 1. 如果是查询昨天或更早的历史天数，直接返回真实步数不篡改
    if (queryStartDate && [queryStartDate compare:startOfToday] == NSOrderedAscending) {
        NSTimeInterval diff = [startOfToday timeIntervalSinceDate:queryStartDate];
        if (diff > 60) { // 允许1分钟误差，超过则视为历史日期查询
            return realSteps;
        }
    }

    // 2. 获取今天的日期字符串 (例如 "2026-12-03")
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.dateFormat = @"yyyy-MM-dd";
    NSString *todayKey = [formatter stringFromDate:now];

    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSString *savedDate = [defaults stringForKey:@"ThreeBu_SavedDate"];
    NSInteger baseline = [defaults integerForKey:@"ThreeBu_BaselineSteps"];

    // 3. 如果是新的一天（跨过凌晨0点）或首次安装启用
    if (![todayKey isEqualToString:savedDate]) {
        // 若当前真实步数小于 50 步（说明是凌晨刚过新的一天），基线设为 0，实现全天 3 倍
        // 若当前已有较多步数（如今天中途刚装插件的 7000 步），将其设为基线，保留不变
        baseline = (realSteps < 50) ? 0 : realSteps;
        [defaults setObject:todayKey forKey:@"ThreeBu_SavedDate"];
        [defaults setInteger:baseline forKey:@"ThreeBu_BaselineSteps"];
        [defaults synchronize];
    }

    // 4. 防御性保护：若真实步数因传感器校准略微回退，修正基线
    if (realSteps < baseline) {
        baseline = realSteps;
        [defaults setInteger:baseline forKey:@"ThreeBu_BaselineSteps"];
        [defaults synchronize];
    }

    // 5. 计算最终步数 = 基线步数(1倍) + 新增步数 * 3
    NSInteger deltaSteps = realSteps - baseline;
    return baseline + (deltaSteps * 3);
}

@implementation CMPedometer (ThreeBuPlugin)

+ (void)load {
    if (!IsLedongliApp()) return;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Class pedClass = [CMPedometer class];
        
        Method origQuery = class_getInstanceMethod(pedClass, @selector(queryPedometerDataFromDate:toDate:withHandler:));
        Method swizQuery = class_getInstanceMethod(pedClass, @selector(threebu_queryPedometerDataFromDate:toDate:withHandler:));
        if (origQuery && swizQuery) {
            method_exchangeImplementations(origQuery, swizQuery);
        }

        Method origStart = class_getInstanceMethod(pedClass, @selector(startPedometerUpdatesFromDate:withHandler:));
        Method swizStart = class_getInstanceMethod(pedClass, @selector(threebu_startPedometerUpdatesFromDate:withHandler:));
        if (origStart && swizStart) {
            method_exchangeImplementations(origStart, swizStart);
        }

        Class statClass = [HKStatistics class];
        Method origSum = class_getInstanceMethod(statClass, @selector(sumQuantity));
        Method swizSum = class_getInstanceMethod(statClass, @selector(threebu_sumQuantity));
        if (origSum && swizSum) {
            method_exchangeImplementations(origSum, swizSum);
        }
    });
}

- (void)threebu_queryPedometerDataFromDate:(NSDate *)start toDate:(NSDate *)end withHandler:(CMPedometerHandler)handler {
    [self threebu_queryPedometerDataFromDate:start toDate:end withHandler:^(CMPedometerData * _Nullable data, NSError * _Nullable error) {
        if (data && !error && data.numberOfSteps) {
            NSInteger realSteps = [data.numberOfSteps integerValue];
            NSInteger finalSteps = CalculateSmartTripledSteps(realSteps, start);
            @try {
                [data setValue:@(finalSteps) forKey:@"numberOfSteps"];
            } @catch (NSException *e) {}
        }
        if (handler) handler(data, error);
    }];
}

- (void)threebu_startPedometerUpdatesFromDate:(NSDate *)start withHandler:(CMPedometerHandler)handler {
    [self threebu_startPedometerUpdatesFromDate:start withHandler:^(CMPedometerData * _Nullable data, NSError * _Nullable error) {
        if (data && !error && data.numberOfSteps) {
            NSInteger realSteps = [data.numberOfSteps integerValue];
            NSInteger finalSteps = CalculateSmartTripledSteps(realSteps, start);
            @try {
                [data setValue:@(finalSteps) forKey:@"numberOfSteps"];
            } @catch (NSException *e) {}
        }
        if (handler) handler(data, error);
    }];
}

@end

@implementation HKStatistics (ThreeBuPlugin)

- (HKQuantity *)threebu_sumQuantity {
    HKQuantity *orig = [self hook_or_threebu_sumQuantity_helper];
    return orig;
}

- (HKQuantity *)hook_or_threebu_sumQuantity_helper {
    HKQuantity *orig = [self threebu_sumQuantity];
    if (IsLedongliApp() && orig && [self.quantityType.identifier isEqualToString:HKQuantityTypeIdentifierStepCount]) {
        double val = [orig doubleValueForUnit:[HKUnit countUnit]];
        NSInteger finalSteps = CalculateSmartTripledSteps((NSInteger)round(val), self.startDate);
        return [HKQuantity quantityWithUnit:[HKUnit countUnit] doubleValue:(double)finalSteps];
    }
    return orig;
}

@end
