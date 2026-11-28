#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

@interface SpingMenuController : NSObject <UIGestureRecognizerDelegate>
@property (nonatomic, strong) NSMutableDictionary *cfg;
@property (nonatomic, copy) NSString *cfgPath;
@property (nonatomic, copy) NSString *treeDumpPath;
@property (nonatomic, strong) UILabel *hudLabel;
@property (nonatomic, strong) NSTimer *hudTimer;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *firstSeenTsByOrder;
@property (nonatomic, strong) NSMutableArray<UILabel *> *badgePool;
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
        _treeDumpPath = [docDir stringByAppendingPathComponent:@"sping_view_tree.json"];
        _badgePool = [NSMutableArray array];
        _firstSeenTsByOrder = [NSMutableDictionary dictionary];
        [self loadConfig];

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
        CGFloat w = MAX(280.0, CGRectGetWidth(win.bounds) - 24.0);
        UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectMake(12, 96, w, 46)];
        lbl.numberOfLines = 2;
        lbl.font = [UIFont monospacedSystemFontOfSize:10.5 weight:UIFontWeightMedium];
        lbl.textColor = [UIColor colorWithWhite:1.0 alpha:0.95];
        lbl.backgroundColor = [UIColor colorWithWhite:0.06 alpha:0.84];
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

- (NSString *)labelTextOfView:(UIView *)view {
    if ([view isKindOfClass:[UILabel class]]) {
        NSString *t = ((UILabel *)view).text;
        if (t.length > 0) return t;
    }
    NSString *acc = view.accessibilityLabel;
    if (acc.length > 0) return acc;
    return nil;
}

- (void)collectVisibleViewsIn:(UIView *)view
                    inWindow:(UIWindow *)win
                       depth:(NSInteger)depth
                        into:(NSMutableArray<UIView *> *)outViews {
    if (!view || view.hidden || view.alpha <= 0.01 || depth > 45) return;
    if (view == _hudLabel || [_badgePool containsObject:(UILabel *)view]) return;

    CGRect r = [view convertRect:view.bounds toView:win];
    if (CGRectIntersectsRect(r, win.bounds) && r.origin.x >= -10.0 && CGRectGetMaxX(r) <= CGRectGetWidth(win.bounds) + 10.0) {
        NSString *txt = [self labelTextOfView:view];
        if (txt.length > 0 && !CGRectIsEmpty(r)) {
            [outViews addObject:view];
        }
    }

    for (UIView *sub in view.subviews) {
        [self collectVisibleViewsIn:sub inWindow:win depth:depth + 1 into:outViews];
    }
}

- (NSString *)extractOrderCodeFromText:(NSString *)text {
    if (!text.length) return nil;
    NSRange r = [text rangeOfString:@"#OD[A-Za-z0-9]+" options:NSRegularExpressionSearch];
    if (r.location != NSNotFound) {
        return [text substringWithRange:r];
    }
    return nil;
}

- (UIView *)findCardContainerForView:(UIView *)codeView inWindow:(UIWindow *)win {
    UIView *cur = codeView.superview;
    UIView *best = nil;
    for (int i = 0; i < 8 && cur && cur != win; i++) {
        CGRect r = [cur convertRect:cur.bounds toView:win];
        CGFloat w = CGRectGetWidth(r);
        CGFloat h = CGRectGetHeight(r);
        if (w >= 260.0 && w < CGRectGetWidth(win.bounds) && h >= 80.0 && h <= 240.0) {
            best = cur;
            break;
        }
        cur = cur.superview;
    }
    return best ?: codeView.superview ?: codeView;
}

- (void)hideAllBadges {
    for (UILabel *b in _badgePool) {
        b.hidden = YES;
    }
}

- (UILabel *)badgeAtIndex:(NSInteger)idx onWindow:(UIWindow *)win {
    while ((NSInteger)_badgePool.count <= idx) {
        UILabel *b = [[UILabel alloc] initWithFrame:CGRectMake(0, 0, 106, 20)];
        b.font = [UIFont monospacedSystemFontOfSize:10.5 weight:UIFontWeightBold];
        b.textAlignment = NSTextAlignmentCenter;
        b.textColor = [UIColor whiteColor];
        b.backgroundColor = [UIColor colorWithRed:0.88 green:0.24 blue:0.04 alpha:0.95];
        b.layer.cornerRadius = 5.0;
        b.layer.masksToBounds = YES;
        b.userInteractionEnabled = NO;
        [_badgePool addObject:b];
    }
    UILabel *b = _badgePool[idx];
    if (b.superview != win) {
        [b removeFromSuperview];
        [win addSubview:b];
    }
    b.hidden = NO;
    [win bringSubviewToFront:b];
    return b;
}

- (NSArray<NSDictionary *> *)detectVisibleOrdersOnWindow:(UIWindow *)win now:(NSTimeInterval)now {
    NSMutableArray<UIView *> *views = [NSMutableArray array];
    [self collectVisibleViewsIn:win inWindow:win depth:0 into:views];

    NSMutableArray<NSDictionary *> *orders = [NSMutableArray array];
    NSMutableSet<NSString *> *seenCodes = [NSMutableSet set];

    for (UIView *v in views) {
        NSString *txt = [self labelTextOfView:v];
        NSString *code = [self extractOrderCodeFromText:txt];
        if (!code || [seenCodes containsObject:code]) continue;

        CGRect codeRect = [v convertRect:v.bounds toView:win];
        if (codeRect.size.height > 45.0) continue;

        UIView *card = [self findCardContainerForView:v inWindow:win];
        CGRect cardRect = [card convertRect:card.bounds toView:win];

        [seenCodes addObject:code];
        NSNumber *firstSeen = _firstSeenTsByOrder[code];
        if (!firstSeen) {
            firstSeen = @(now);
            _firstSeenTsByOrder[code] = firstSeen;
        }

        [orders addObject:@{
            @"code": code,
            @"firstSeen": firstSeen,
            @"codeRect": [NSValue valueWithCGRect:codeRect],
            @"cardRect": [NSValue valueWithCGRect:cardRect],
            @"y": @(cardRect.origin.y)
        }];
    }

    [orders sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        double ta = [a[@"firstSeen"] doubleValue];
        double tb = [b[@"firstSeen"] doubleValue];
        if (ta < tb) return NSOrderedAscending;
        if (ta > tb) return NSOrderedDescending;
        double ya = [a[@"y"] doubleValue];
        double yb = [b[@"y"] doubleValue];
        if (ya < yb) return NSOrderedAscending;
        if (ya > yb) return NSOrderedDescending;
        return NSOrderedSame;
    }];

    return orders;
}

- (void)refreshHud {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *win = [self primaryWindow];
        [self ensureHudOnWindow:win];
        if (!self->_hudLabel || !win) return;

        BOOL lockOn = [self->_cfg[@"write_lock"] boolValue];
        BOOL queueOn = [self->_cfg[@"queue_enabled"] boolValue];
        double delaySec = [self->_cfg[@"accept_delay_sec"] doubleValue];
        double swipeTh = [self->_cfg[@"swipe_threshold"] doubleValue];
        NSTimeInterval now = [[NSDate date] timeIntervalSince1970];

        NSArray<NSDictionary *> *orders = [self detectVisibleOrdersOnWindow:win now:now];

        if (!queueOn || orders.count == 0) {
            [self hideAllBadges];
        } else {
            for (NSInteger i = 0; i < (NSInteger)orders.count; i++) {
                NSDictionary *entry = orders[i];
                CGRect codeRect = [entry[@"codeRect"] CGRectValue];
                CGRect cardRect = [entry[@"cardRect"] CGRectValue];
                double seenTs = [entry[@"firstSeen"] doubleValue];
                double rem = MAX(0.0, delaySec - (now - seenTs));
                NSString *cd = rem <= 0.0 ? @"READY" : [NSString stringWithFormat:@"%.1fs", rem];

                UILabel *badge = [self badgeAtIndex:i onWindow:win];
                badge.text = [NSString stringWithFormat:@"#%02ld • %@", (long)(i + 1), cd];

                CGFloat bw = 104.0;
                CGFloat bh = 20.0;
                CGFloat maxX = CGRectGetMaxX(cardRect) - bw - 10.0;
                CGFloat minX = CGRectGetMinX(cardRect) + 10.0;
                CGFloat bx = MIN(maxX, MAX(minX, CGRectGetMaxX(codeRect) + 6.0));
                CGFloat by = CGRectGetMidY(codeRect) - (bh * 0.5);
                badge.frame = CGRectMake(bx, by, bw, bh);
            }
            for (NSInteger j = (NSInteger)orders.count; j < (NSInteger)self->_badgePool.count; j++) {
                self->_badgePool[j].hidden = YES;
            }
        }

        NSMutableArray<NSString *> *summary = [NSMutableArray array];
        for (NSInteger i = 0; i < (NSInteger)orders.count; i++) {
            NSDictionary *entry = orders[i];
            double seenTs = [entry[@"firstSeen"] doubleValue];
            double rem = MAX(0.0, delaySec - (now - seenTs));
            NSString *cd = rem <= 0.0 ? @"READY" : [NSString stringWithFormat:@"%.1fs", rem];
            [summary addObject:[NSString stringWithFormat:@"#%02ld %@ [%@]", (long)(i + 1), entry[@"code"], cd]];
        }

        NSString *l1 = [NSString stringWithFormat:@" LOCK:%@ | Đếm:%.1fs | Vuốt:%.2f | BUSY/FREE:OK",
                        lockOn ? @"ON" : @"OFF", delaySec, swipeTh];
        NSString *l2 = orders.count > 0
            ? [NSString stringWithFormat:@" Đơn (%lu): %@", (unsigned long)orders.count, [summary componentsJoinedByString:@" | "]]
            : @" Đơn (0): Không có đơn hiển thị trên tab hiện tại";

        self->_hudLabel.text = [NSString stringWithFormat:@"%@\n%@", l1, l2];
        [win bringSubviewToFront:self->_hudLabel];
    });
}

- (void)collectNodesFromView:(UIView *)view
                    inWindow:(UIWindow *)win
                       depth:(NSInteger)depth
                        into:(NSMutableArray<NSDictionary *> *)outNodes {
    if (!view || view == _hudLabel || [_badgePool containsObject:(UILabel *)view] || depth > 45) return;

    CGRect r = [view convertRect:view.bounds toView:win];
    NSString *txt = [view isKindOfClass:[UILabel class]] ? (((UILabel *)view).text ?: @"") : @"";
    NSString *acc = view.accessibilityLabel ?: @"";

    if (txt.length > 0 || acc.length > 0) {
        [outNodes addObject:@{
            @"depth": @(depth),
            @"class": NSStringFromClass([view class]),
            @"hidden": @(view.hidden),
            @"alpha": @(view.alpha),
            @"text": txt,
            @"accLabel": acc,
            @"frame": @{
                @"x": @(round(r.origin.x)),
                @"y": @(round(r.origin.y)),
                @"w": @(round(r.size.width)),
                @"h": @(round(r.size.height))
            }
        }];
    }

    for (UIView *sub in view.subviews) {
        [self collectNodesFromView:sub inWindow:win depth:depth + 1 into:outNodes];
    }
}

- (void)exportAndShareViewTreeFrom:(UIViewController *)vc {
    UIWindow *win = [self primaryWindow];
    if (!win || !vc) return;

    NSMutableArray<NSDictionary *> *nodes = [NSMutableArray array];
    [self collectNodesFromView:win inWindow:win depth:0 into:nodes];

    NSDictionary *payload = @{
        @"dumpedAt": @([[NSDate date] timeIntervalSince1970]),
        @"nodeCount": @(nodes.count),
        @"nodes": nodes
    };

    NSData *data = [NSJSONSerialization dataWithJSONObject:payload
                                                  options:NSJSONWritingPrettyPrinted
                                                    error:nil];
    BOOL ok = [data writeToFile:_treeDumpPath atomically:YES];
    if (!ok) {
        UIAlertController *err = [UIAlertController alertControllerWithTitle:@"Lỗi xuất file"
                                                                     message:@"Không ghi được sping_view_tree.json"
                                                              preferredStyle:UIAlertControllerStyleAlert];
        [err addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
        [vc presentViewController:err animated:YES completion:nil];
        return;
    }

    NSURL *fileURL = [NSURL fileURLWithPath:_treeDumpPath];
    UIActivityViewController *activityVC = [[UIActivityViewController alloc] initWithActivityItems:@[fileURL]
                                                                           applicationActivities:nil];
    if (activityVC.popoverPresentationController) {
        activityVC.popoverPresentationController.sourceView = vc.view;
        activityVC.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(vc.view.bounds), CGRectGetMidY(vc.view.bounds), 1, 1);
    }
    [vc presentViewController:activityVC animated:YES completion:nil];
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

    UIAlertController *sub = [UIAlertController alertControllerWithTitle:@"Lọc & Hàng Đợi"
                                                                message:@"Tùy chọn hàng đợi & xuất chia sẻ cây view"
                                                         preferredStyle:UIAlertControllerStyleActionSheet];

    [sub addAction:[UIAlertAction actionWithTitle:(queueOn ? @"Tắt Hàng đợi" : @"Bật Hàng đợi")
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

    [sub addAction:[UIAlertAction actionWithTitle:@"Reset mốc đếm đơn hiện tại"
                                            style:UIAlertActionStyleDefault
                                          handler:^(__unused UIAlertAction *action) {
        [self->_firstSeenTsByOrder removeAllObjects];
        [self refreshHud];
    }]];

    [sub addAction:[UIAlertAction actionWithTitle:@"Xuất & Chia sẻ cây view (.json)"
                                            style:UIAlertActionStyleDefault
                                          handler:^(__unused UIAlertAction *action) {
        [self exportAndShareViewTreeFrom:vc];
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
                     @"Khóa ghi: %@ | Hàng đợi: %@\nĐếm ngược: %.1fs | Ngưỡng vuốt: %.2f\nCheck BUSY/FREE: Giữ nguyên",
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
        [self->_firstSeenTsByOrder removeAllObjects];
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

    [alert addAction:[UIAlertAction actionWithTitle:@"Lọc & Hàng đợi / Xuất cây view"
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
