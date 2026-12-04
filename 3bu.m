#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <CoreMotion/CoreMotion.h>
#import <HealthKit/HealthKit.h>
#import <objc/runtime.h>

static BOOL IsTargetStepApp(void) {
    NSString *bundleID = [[NSBundle mainBundle] bundleIdentifier];
    if (!bundleID) return NO;
    
    static NSSet *allowedBundleIDs = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        allowedBundleIDs = [NSSet setWithArray:@[
            @"cc.fenzi.xiaoqin",         // 乐动力
            @"cn.ledongli.ledongli",     // 乐动力(备用)
            @"com.noodum.Wokamon",       // Wokamon (走星人)
            @"com.streaksapp.streak",    // Streaks
            @"com.fourdesire.spacewalk", // Walkr
            @"com.pacer.pacerapp",       // Pacer (动动)
            @"com.crossforward.pedometer",// Pedometer++
            @"HM.wristband"              // Zepp Life (原小米运动)
        ]];
    });
    
    return [allowedBundleIDs containsObject:bundleID];
}

// 获取当前设置的倍数（默认 3.0 倍）
static double GetCurrentMultiplier(void) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if ([defaults objectForKey:@"ThreeBu_Multiplier"] == nil) {
        return 3.0;
    }
    double m = [defaults doubleForKey:@"ThreeBu_Multiplier"];
    return (m > 0) ? m : 3.0;
}

// 核心智能基线算法：保留已有步数不变，仅对新增步数按自定义倍数放大；次日自动从 0 开始全天放大
static NSInteger CalculateSmartMultipliedSteps(NSInteger realSteps, NSDate *queryStartDate) {
    if (realSteps <= 0) return 0;

    NSDate *now = [NSDate date];
    NSCalendar *calendar = [NSCalendar currentCalendar];
    NSDate *startOfToday = [calendar startOfDayForDate:now];

    // 历史日期查询直接返回真实步数
    if (queryStartDate && [queryStartDate compare:startOfToday] == NSOrderedAscending) {
        NSTimeInterval diff = [startOfToday timeIntervalSinceDate:queryStartDate];
        if (diff > 60) {
            return realSteps;
        }
    }

    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.dateFormat = @"yyyy-MM-dd";
    NSString *todayKey = [formatter stringFromDate:now];

    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSString *savedDate = [defaults stringForKey:@"ThreeBu_SavedDate"];
    NSInteger baseline = [defaults integerForKey:@"ThreeBu_BaselineSteps"];

    // 记录最新真实步数，供修改倍数时重置基线使用
    [defaults setInteger:realSteps forKey:@"ThreeBu_LastRealSteps"];

    if (![todayKey isEqualToString:savedDate]) {
        baseline = (realSteps < 50) ? 0 : realSteps;
        [defaults setObject:todayKey forKey:@"ThreeBu_SavedDate"];
        [defaults setInteger:baseline forKey:@"ThreeBu_BaselineSteps"];
        [defaults synchronize];
    }

    if (realSteps < baseline) {
        baseline = realSteps;
        [defaults setInteger:baseline forKey:@"ThreeBu_BaselineSteps"];
        [defaults synchronize];
    }

    double multiplier = GetCurrentMultiplier();
    NSInteger deltaSteps = realSteps - baseline;
    return baseline + (NSInteger)round(deltaSteps * multiplier);
}

#pragma mark - 隐藏三指双击设置面板

@interface ThreeBuMenuManager : NSObject
+ (void)setupGesture;
+ (void)showSettingsAlert;
@end

@implementation ThreeBuMenuManager

+ (void)setupGesture {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIWindow *keyWindow = nil;
        for (UIWindowScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if (scene.activationState == UISceneActivationStateForegroundActive && [scene isKindOfClass:[UIWindowScene class]]) {
                for (UIWindow *w in scene.windows) {
                    if (w.isKeyWindow) { keyWindow = w; break; }
                }
            }
        }
        if (!keyWindow) {
            keyWindow = [UIApplication sharedApplication].windows.firstObject;
        }
        if (keyWindow) {
            UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(showSettingsAlert)];
            tap.numberOfTouchesRequired = 3; // 三根手指
            tap.numberOfTapsRequired = 2;    // 双击
            [keyWindow addGestureRecognizer:tap];
        }
    });
}

+ (void)showSettingsAlert {
    UIWindow *keyWindow = [UIApplication sharedApplication].windows.firstObject;
    for (UIWindow *w in [UIApplication sharedApplication].windows) {
        if (w.isKeyWindow) { keyWindow = w; break; }
    }
    UIViewController *topVC = keyWindow.rootViewController;
    while (topVC.presentedViewController) {
        topVC = topVC.presentedViewController;
    }
    if (!topVC) return;

    double currentMult = GetCurrentMultiplier();
    NSString *msg = [NSString stringWithFormat:@"当前步数放大倍数：%.2f 倍\n输入新倍数（支持小数，如 1.5 或 3）：", currentMult];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"3bu 步数倍增设置"
                                                                   message:msg
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField * _Nonnull textField) {
        textField.keyboardType = UIKeyboardTypeDecimalPad;
        textField.text = [NSString stringWithFormat:@"%.1f", currentMult];
        textField.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];

    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"保存并生效" style:UIAlertActionStyleDefault handler:^(UIAlertAction * _Nonnull action) {
        NSString *input = alert.textFields.firstObject.text;
        double newVal = [input doubleValue];
        if (newVal >= 0.1 && newVal <= 20.0) {
            NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
            [defaults setDouble:newVal forKey:@"ThreeBu_Multiplier"];
            NSInteger lastReal = [defaults integerForKey:@"ThreeBu_LastRealSteps"];
            if (lastReal > 0) {
                [defaults setInteger:lastReal forKey:@"ThreeBu_BaselineSteps"];
            }
            [defaults synchronize];
        }
    }]];

    [topVC presentViewController:alert animated:YES completion:nil];
}

@end

#pragma mark - 计步与健康接口拦截

@implementation CMPedometer (ThreeBuPlugin)

+ (void)load {
    if (!IsTargetStepApp()) return;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        [ThreeBuMenuManager setupGesture];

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
            NSInteger finalSteps = CalculateSmartMultipliedSteps(realSteps, start);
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
            NSInteger finalSteps = CalculateSmartMultipliedSteps(realSteps, start);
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
    HKQuantity *orig = [self threebu_sumQuantity];
    if (IsTargetStepApp() && orig && [self.quantityType.identifier isEqualToString:HKQuantityTypeIdentifierStepCount]) {
        double val = [orig doubleValueForUnit:[HKUnit countUnit]];
        NSInteger finalSteps = CalculateSmartMultipliedSteps((NSInteger)round(val), self.startDate);
        return [HKQuantity quantityWithUnit:[HKUnit countUnit] doubleValue:(double)finalSteps];
    }
    return orig;
}

@end
