#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

@interface SpingMenuController : NSObject <UIGestureRecognizerDelegate>
@property (nonatomic, strong) NSMutableDictionary *cfg;
@property (nonatomic, copy) NSString *cfgPath;
@property (nonatomic, strong) UILabel *hudLabel;
@property (nonatomic, strong) NSTimer *hudTimer;
@property (nonatomic, assign) NSTimeInterval simBaseTs;
@property (nonatomic, strong) NSArray<NSDictionary *> *sampleOrders;
- (void)attachToWindows;
- (void)handleLongPress:(UILongPressGestureRecognizer *)gr;
- (void)refreshHud;
@end

static SpingMenuController *sharedMenuController(void) {
    static SpingMenuController *inst = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        inst = [SpingMenuController new];
    });
    return inst;
}

@implementation SpingMenuController

- (instancetype)init {
    self = [super init];
    if (self) {
        NSArray<NSString *> *paths = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
        NSString *docDir = paths.firstObject ?: NSTemporaryDirectory();
        _cfgPath = [docDir stringByAppendingPathComponent:@"sping_helper_cfg.json"];
        [self loadConfig];

        _simBaseTs = [[NSDate date] timeIntervalSince1970] - 4.0;
        _sampleOrders = @[
            @{@"kind": @"FOOD", @"id": @"301", @"money": @38000, @"km": @1.6, @"offset": @0.0},
            @{@"kind": @"TRANSPORT", @"id": @"302", @"money": @52000, @"km": @2.9, @"offset": @2.0},
            @{@"kind": @"DELIVERY", @"id": @"303", @"money": @29000, @"km": @6.4, @"offset": @5.0}
        ];

        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(attachToWindows)
                                                     name:UIWindowDidBecomeVisibleNotification
                                                   object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(attachToWindows)
                                                     name:UIWindowDidBecomeKeyNotification
                                                   object:nil];

        _hudTimer = [NSTimer scheduledTimerWithTimeInterval:0.5
                                                   target:self
                                                 selector:@selector(refreshHud)
                                                 userInfo:nil
                                                  repeats:YES];
        [[NSRunLoop mainRunLoop] addTimer:_hudTimer forMode:NSRunLoopCommonModes];
    }
    return self;
}

- (void)loadConfig {
    NSDictionary *defaults = @{
        @"write_lock": @YES,
        @"queue_enabled": @YES,
        @"accept_delay_sec": @7.0,
        @"swipe_threshold": @0.0,
        @"default_radius_km": @5.0,
        @"alert_on_new_order": @YES,
        @"preserve_busy_free_check": @YES
    };
    _cfg = [defaults mutableCopy];
    if ([[NSFileManager defaultManager] fileExistsAtPath:_cfgPath]) {
        NSData *raw = [NSData dataWithContentsOfFile:_cfgPath];
        NSDictionary *saved = raw ? [NSJSONSerialization JSONObjectWithData:raw options:0 error:nil] : nil;
        if ([saved isKindOfClass:[NSDictionary class]]) {
            [_cfg addEntriesFromDictionary:saved];
        }
    }
    [self saveConfig];
}

- (void)saveConfig {
    NSData *data = [NSJSONSerialization dataWithJSONObject:_cfg
                                                  options:NSJSONWritingPrettyPrinted
                                                    error:nil];
    [data writeToFile:_cfgPath atomically:YES];
    [self refreshHud];
}

- (UIWindow *)primaryWindow {
    if (@available(iOS 13.0, *)) {
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if ([scene isKindOfClass:[UIWindowScene class]] && scene.activationState == UISceneActivationStateForegroundActive) {
                for (UIWindow *w in ((UIWindowScene *)scene).windows) {
                    if (w.isKeyWindow) return w;
                }
                UIWindow *first = ((UIWindowScene *)scene).windows.firstObject;
                if (first) return first;
            }
        }
    }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    return [UIApplication sharedApplication].keyWindow ?: [UIApplication sharedApplication].windows.firstObject;
#pragma clang diagnostic pop
}

- (void)ensureHudOnWindow:(UIWindow *)win {
    if (!win) return;
    if (!_hudLabel) {
        UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectMake(12, 54, 340, 56)];
        lbl.numberOfLines = 3;
        lbl.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightMedium];
        lbl.textColor = [UIColor colorWithWhite:1.0 alpha:0.95];
        lbl.backgroundColor = [UIColor colorWithWhite:0.06 alpha:0.82];
        lbl.layer.cornerRadius = 8.0;
        lbl.layer.masksToBounds = YES;
        lbl.userInteractionEnabled = NO;
        _hudLabel = lbl;
    }
    if (_hudLabel.superview != win) {
        [_hudLabel removeFromSuperview];
        [win addSubview:_hudLabel];
    }
    [win bringSubviewToFront:_hudLabel];
}

- (void)refreshHud {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *win = [self primaryWindow];
        [self ensureHudOnWindow:win];
        if (!self->_hudLabel) return;

        BOOL lockOn = [self->_cfg[@"write_lock"] boolValue];
        BOOL queueOn = [self->_cfg[@"queue_enabled"] boolValue];
        double delaySec = [self->_cfg[@"accept_delay_sec"] doubleValue];
        double swipeTh = [self->_cfg[@"swipe_threshold"] doubleValue];
        NSTimeInterval now = [[NSDate date] timeIntervalSince1970];

        NSArray<NSDictionary *> *sorted = [self->_sampleOrders sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            double ta = self->_simBaseTs + [a[@"offset"] doubleValue];
            double tb = self->_simBaseTs + [b[@"offset"] doubleValue];
            if (ta < tb) return NSOrderedAscending;
            if (ta > tb) return NSOrderedDescending;
            return NSOrderedSame;
        }];

        NSMutableArray<NSString *> *parts = [NSMutableArray array];
        NSInteger limit = queueOn ? MIN((NSInteger)2, (NSInteger)sorted.count) : MIN((NSInteger)1, (NSInteger)sorted.count);
        for (NSInteger i = 0; i < limit; i++) {
            NSDictionary *item = sorted[i];
            double createdTs = self->_simBaseTs + [item[@"offset"] doubleValue];
            double rem = MAX(0.0, delaySec - (now - createdTs));
            NSString *cdText = rem <= 0.0 ? @"READY" : [NSString stringWithFormat:@"%.1fs", rem];
            NSString *seqLabel = queueOn ? [NSString stringWithFormat:@"#%02ld", (long)(i + 1)] : @"#01";
            [parts addObject:[NSString stringWithFormat:@"%@ %@ %.1fkm [%@]", seqLabel, item[@"kind"], [item[@"km"] doubleValue], cdText]];
        }

        NSString *line1 = [NSString stringWithFormat:@" LOCK:%@ | Đếm:%.1fs | Vuốt:%.2f | BUSY/FREE:OK",
                           lockOn ? @"ON" : @"OFF", delaySec, swipeTh];
        NSString *line2 = [NSString stringWithFormat:@" Hàng đợi(%@): %@",
                           queueOn ? @"GỘP" : @"ĐƠN", [parts componentsJoinedByString:@" | "]];
        NSString *line3 = [NSString stringWithFormat:@" Cảnh báo:%@ | Giữ 2 ngón 3s để mở menu",
                           [self->_cfg[@"alert_on_new_order"] boolValue] ? @"ON" : @"OFF"];

        self->_hudLabel.text = [NSString stringWithFormat:@"%@\n%@\n%@", line1, line2, line3];
    });
}

- (void)attachToWindows {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSMutableArray<UIWindow *> *windows = [NSMutableArray array];
        if (@available(iOS 13.0, *)) {
            for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
                if ([scene isKindOfClass:[UIWindowScene class]]) {
                    UIWindowScene *ws = (UIWindowScene *)scene;
                    for (UIWindow *w in ws.windows) {
                        if (w) [windows addObject:w];
                    }
                }
            }
        }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        for (UIWindow *w in [UIApplication sharedApplication].windows) {
            if (w && ![windows containsObject:w]) [windows addObject:w];
        }
#pragma clang diagnostic pop

        for (UIWindow *win in windows) {
            BOOL alreadyAdded = NO;
            for (UIGestureRecognizer *gr in win.gestureRecognizers) {
                if ([gr.name isEqualToString:@"SpingHiddenMenuGesture"]) {
                    alreadyAdded = YES;
                    break;
                }
            }
            if (!alreadyAdded) {
                UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc]
                                                    initWithTarget:self
                                                    action:@selector(handleLongPress:)];
                lp.name = @"SpingHiddenMenuGesture";
                lp.numberOfTouchesRequired = 2;
                lp.minimumPressDuration = 3.0;
                lp.allowableMovement = 35.0;
                lp.cancelsTouchesInView = NO;
                lp.delegate = self;
                [win addGestureRecognizer:lp];
            }
        }
        [self refreshHud];
    });
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    return YES;
}

- (UIViewController *)topViewController {
    UIViewController *top = nil;
    if (@available(iOS 13.0, *)) {
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if ([scene isKindOfClass:[UIWindowScene class]] && scene.activationState == UISceneActivationStateForegroundActive) {
                for (UIWindow *w in ((UIWindowScene *)scene).windows) {
                    if (w.isKeyWindow) {
                        top = w.rootViewController;
                        break;
                    }
                }
            }
        }
    }
    while (top.presentedViewController) {
        top = top.presentedViewController;
    }
    return top;
}

- (void)presentFilterAndQueueSubmenuOn:(UIViewController *)vc {
    BOOL queueOn = [_cfg[@"queue_enabled"] boolValue];
    BOOL alertOn = [_cfg[@"alert_on_new_order"] boolValue];
    double radiusKm = [_cfg[@"default_radius_km"] doubleValue];

    NSString *msg = [NSString stringWithFormat:
                     @"Hàng đợi #01/#02: %@\nCảnh báo đơn mới: %@\nBán kính chuẩn: %.1f km",
                     queueOn ? @"BẬT (FIFO)" : @"TẮT",
                     alertOn ? @"BẬT" : @"TẮT",
                     radiusKm];

    UIAlertController *sub = [UIAlertController alertControllerWithTitle:@"Lọc & Hàng Đợi"
                                                                message:msg
                                                         preferredStyle:UIAlertControllerStyleActionSheet];

    [sub addAction:[UIAlertAction actionWithTitle:(queueOn ? @"Tắt Hàng đợi gộp #01/#02" : @"Bật Hàng đợi gộp #01/#02")
                                            style:UIAlertActionStyleDefault
                                          handler:^(__unused UIAlertAction *action) {
        self->_cfg[@"queue_enabled"] = @(!queueOn);
        [self saveConfig];
    }]];

    [sub addAction:[UIAlertAction actionWithTitle:(alertOn ? @"Tắt Cảnh báo đơn mới" : @"Bật Cảnh báo đơn mới")
                                            style:UIAlertActionStyleDefault
                                          handler:^(__unused UIAlertAction *action) {
        self->_cfg[@"alert_on_new_order"] = @(!alertOn);
        [self saveConfig];
    }]];

    [sub addAction:[UIAlertAction actionWithTitle:@"Reset lại mốc test đơn mẫu"
                                            style:UIAlertActionStyleDefault
                                          handler:^(__unused UIAlertAction *action) {
        self->_simBaseTs = [[NSDate date] timeIntervalSince1970];
        [self refreshHud];
    }]];

    [sub addAction:[UIAlertAction actionWithTitle:@"Quay lại Menu chính"
                                            style:UIAlertActionStyleDefault
                                          handler:^(__unused UIAlertAction *action) {
        [self presentMainMenuOn:vc];
    }]];

    [sub addAction:[UIAlertAction actionWithTitle:@"Đóng"
                                            style:UIAlertActionStyleCancel
                                          handler:nil]];

    if (sub.popoverPresentationController) {
        sub.popoverPresentationController.sourceView = vc.view;
        sub.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(vc.view.bounds), CGRectGetMidY(vc.view.bounds), 1, 1);
    }
    [vc presentViewController:sub animated:YES completion:nil];
}

- (void)presentMainMenuOn:(UIViewController *)vc {
    BOOL lockOn = [_cfg[@"write_lock"] boolValue];
    BOOL queueOn = [_cfg[@"queue_enabled"] boolValue];
    double delaySec = [_cfg[@"accept_delay_sec"] doubleValue];
    double swipeTh = [_cfg[@"swipe_threshold"] doubleValue];

    NSString *msg = [NSString stringWithFormat:
                     @"Khóa ghi: %@ | Hàng đợi #01/#02: %@\nĐếm ngược: %.1fs | Ngưỡng vuốt: %.2f\nCheck BUSY/FREE: Giữ nguyên",
                     lockOn ? @"BẬT" : @"TẮT",
                     queueOn ? @"BẬT" : @"TẮT",
                     delaySec, swipeTh];

    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Menu Ẩn Sping Helper"
                                                                  message:msg
                                                           preferredStyle:UIAlertControllerStyleActionSheet];

    [alert addAction:[UIAlertAction actionWithTitle:(lockOn ? @"Tắt Khóa ghi (Mở ghi)" : @"Bật Khóa ghi (Khóa)")
                                              style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        self->_cfg[@"write_lock"] = @(!lockOn);
        [self saveConfig];
    }]];

    [alert addAction:[UIAlertAction actionWithTitle:@"Đếm ngược: 7.0s (Mặc định)"
                                              style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        self->_cfg[@"accept_delay_sec"] = @7.0;
        [self saveConfig];
    }]];

    [alert addAction:[UIAlertAction actionWithTitle:@"Đếm ngược: 0.0s (Bỏ chờ)"
                                              style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        self->_cfg[@"accept_delay_sec"] = @0.0;
        [self saveConfig];
    }]];

    [alert addAction:[UIAlertAction actionWithTitle:(swipeTh == 0.0 ? @"Ngưỡng vuốt: 1.0 (Vuốt đầy)" : @"Ngưỡng vuốt: 0.0 (Kích hoạt ngay)")
                                              style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        self->_cfg[@"swipe_threshold"] = (swipeTh == 0.0) ? @1.0 : @0.0;
        [self saveConfig];
    }]];

    [alert addAction:[UIAlertAction actionWithTitle:@"Lọc & Hàng đợi (#01/#02)"
                                              style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        [self presentFilterAndQueueSubmenuOn:vc];
    }]];

    [alert addAction:[UIAlertAction actionWithTitle:@"Đóng"
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];

    if (alert.popoverPresentationController) {
        alert.popoverPresentationController.sourceView = vc.view;
        alert.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(vc.view.bounds), CGRectGetMidY(vc.view.bounds), 1, 1);
    }

    [vc presentViewController:alert animated:YES completion:nil];
}

- (void)handleLongPress:(UILongPressGestureRecognizer *)gr {
    if (gr.state != UIGestureRecognizerStateBegan) return;
    UIViewController *vc = [self topViewController];
    if (!vc) return;
    [self presentMainMenuOn:vc];
}

@end

__attribute__((constructor))
static void SpingHelperInit(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        SpingMenuController *ctrl = sharedMenuController();
        [ctrl attachToWindows];
    });
}
