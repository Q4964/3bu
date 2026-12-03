#import <Foundation/Foundation.h>
#import <CoreMotion/CoreMotion.h>
#import <HealthKit/HealthKit.h>
#import <objc/runtime.h>

static BOOL IsLedongliApp(void) {
    NSString *bundleID = [[NSBundle mainBundle] bundleIdentifier];
    return [bundleID isEqualToString:@"cn.ledongli.ledongli"];
}

@implementation CMPedometer (ThreeBuPlugin)

+ (void)load {
    if (!IsLedongliApp()) return;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Class pedClass = [CMPedometer class];
        
        // 1. 拦截历史步数查询（后台同步主要走此接口）
        Method origQuery = class_getInstanceMethod(pedClass, @selector(queryPedometerDataFromDate:toDate:withHandler:));
        Method swizQuery = class_getInstanceMethod(pedClass, @selector(threebu_queryPedometerDataFromDate:toDate:withHandler:));
        if (origQuery && swizQuery) {
            method_exchangeImplementations(origQuery, swizQuery);
        }

        // 2. 拦截实时步数更新（前台界面刷新走此接口）
        Method origStart = class_getInstanceMethod(pedClass, @selector(startPedometerUpdatesFromDate:withHandler:));
        Method swizStart = class_getInstanceMethod(pedClass, @selector(threebu_startPedometerUpdatesFromDate:withHandler:));
        if (origStart && swizStart) {
            method_exchangeImplementations(origStart, swizStart);
        }

        // 3. 拦截苹果健康统计查询（防兜底读取）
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
            NSInteger tripledSteps = realSteps * 3;
            @try {
                [data setValue:@(tripledSteps) forKey:@"numberOfSteps"];
            } @catch (NSException *e) {}
        }
        if (handler) handler(data, error);
    }];
}

- (void)threebu_startPedometerUpdatesFromDate:(NSDate *)start withHandler:(CMPedometerHandler)handler {
    [self threebu_startPedometerUpdatesFromDate:start withHandler:^(CMPedometerData * _Nullable data, NSError * _Nullable error) {
        if (data && !error && data.numberOfSteps) {
            NSInteger realSteps = [data.numberOfSteps integerValue];
            NSInteger tripledSteps = realSteps * 3;
            @try {
                [data setValue:@(tripledSteps) forKey:@"numberOfSteps"];
            } @catch (NSException *e) {}
        }
        if (handler) handler(data, error);
    }];
}

@end

@implementation HKStatistics (ThreeBuPlugin)

- (HKQuantity *)threebu_sumQuantity {
    HKQuantity *orig = [self threebu_sumQuantity];
    if (IsLedongliApp() && orig && [self.quantityType.identifier isEqualToString:HKQuantityTypeIdentifierStepCount]) {
        double val = [orig doubleValueForUnit:[HKUnit countUnit]];
        return [HKQuantity quantityWithUnit:[HKUnit countUnit] doubleValue:round(val * 3.0)];
    }
    return orig;
}

@end
