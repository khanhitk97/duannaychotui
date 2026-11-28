#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

@interface SpingMenuController : NSObject <UIGestureRecognizerDelegate>
@property (nonatomic, strong) NSMutableDictionary *cfg;
@property (nonatomic, copy) NSString *cfgPath;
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
        UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectMake(12, 98, w, 54)];
        lbl.numberOfLines = 3;
        lbl.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightMedium];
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

- (NSString *)textFromView:(UIView *)view {
    if ([view isKindOfClass:[UILabel class]]) {
        NSString *t = ((UILabel *)view).text;
        if (t.length > 0) return t;
    }
    NSString *acc = view.accessibilityLabel;
    if (acc.length > 0) return acc;
    return nil;
}

- (void)collectTextViewsIn:(UIView *)view into:(NSMutableArray<UIView *> *)outViews depth:(NSInteger)depth {
    if (!view || view.hidden || view.alpha <= 0.01 || depth > 32) return;
    if (view == _hudLabel || [_badgePool containsObject:(UILabel *)view]) return;
    NSString *txt = [self textFromView:view];
    if (txt.length > 0 && !CGRectIsEmpty(view.bounds)) {
        [outViews addObject:view];
    }
    for (UIView *sub in view.subviews) {
        [self collectTextViewsIn:sub into:outViews depth:depth + 1];
    }
}

- (NSString *)extractOrderCodeFromText:(NSString *)text {
    if (!text.length) return nil;
    NSRange r = [text rangeOfString:@"#OD[A-Za-z0-9]+" options:NSRegularExpressionSearch];
    if (r.location != NSNotFound) {
        return [text substringWithRange:r];
    }
    if ([text containsString:@"Lấy hàng tại:"]) {
        return @"ORDER_PICKUP";
    }
    return nil;
}

- (UIView *)findOrderCardForView:(UIView *)leaf inWindow:(UIWindow *)win {
    UIView *cur = leaf.superview;
    UIView *best = nil;
    for (int i = 0; i < 10 && cur && cur != win; i++) {
        CGRect rectInWin = [cur convertRect:cur.bounds toView:win];
        CGFloat h = CGRectGetHeight(rectInWin);
        CGFloat w = CGRectGetWidth(rectInWin);
        if (w >= 220.0 && h >= 70.0 && h <= 260.0) {
            best = cur;
            break;
        }
        cur = cur.superview;
    }
    return best ?: leaf;
}

- (UIView *)findOrderCodeAnchorViewForCard:(UIView *)card inWindow:(UIWindow *)win fallback:(UIView *)fallback {
    NSMutableArray<UIView *> *innerViews = [NSMutableArray array];
    [self collectTextViewsIn:card into:innerViews depth:0];
    for (UIView *v in innerViews) {
        NSString *txt = [self textFromView:v];
        if ([txt rangeOfString:@"#OD[A-Za-z0-9]+" options:NSRegularExpressionSearch].location != NSNotFound ||
            [txt containsString:@"Đơn hàng #"]) {
            CGRect r = [v convertRect:v.bounds toView:win];
            if (!CGRectIsEmpty(r)) {
                return v;
            }
        }
    }
    return fallback;
}

- (void)hideAllBadges {
    for (UILabel *b in _badgePool) {
        b.hidden = YES;
    }
}

- (UILabel *)badgeAtIndex:(NSInteger)idx onWindow:(UIWindow *)win {
    while ((NSInteger)_badgePool.count <= idx) {
        UILabel *b = [[UILabel alloc] initWithFrame:CGRectMake(0, 0, 108, 20)];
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

- (NSArray<NSDictionary *> *)detectVisibleOrderCardsOnWindow:(UIWindow *)win now:(NSTimeInterval)now {
    NSMutableArray<UIView *> *textViews = [NSMutableArray array];
    [self collectTextViewsIn:win into:textViews depth:0];

    NSMutableArray<NSDictionary *> *detected = [NSMutableArray array];
    NSMutableArray<UIView *> *seenCards = [NSMutableArray array];

    for (UIView *tv in textViews) {
        NSString *txt = [self textFromView:tv];
        NSString *code = [self extractOrderCodeFromText:txt];
        if (!code) continue;

        UIView *card = [self findOrderCardForView:tv inWindow:win];
        if (!card || [seenCards containsObject:card]) continue;

        CGRect cardRect = [card convertRect:card.bounds toView:win];
        if (!CGRectIntersectsRect(cardRect, win.bounds) || cardRect.origin.y < 140.0) continue;

        UIView *codeAnchor = [self findOrderCodeAnchorViewForCard:card inWindow:win fallback:tv];
        CGRect anchorRect = [codeAnchor convertRect:codeAnchor.bounds toView:win];

        [seenCards addObject:card];
        NSString *key = [code isEqualToString:@"ORDER_PICKUP"]
            ? [NSString stringWithFormat:@"CARD_%.0f", cardRect.origin.y]
            : code;

        NSNumber *seenTs = _firstSeenTsByOrder[key];
        if (!seenTs) {
            seenTs = @(now);
            _firstSeenTsByOrder[key] = seenTs;
        }

        [detected addObject:@{
            @"card": card,
            @"cardRect": [NSValue valueWithCGRect:cardRect],
            @"anchorRect": [NSValue valueWithCGRect:anchorRect],
            @"code": code,
            @"key": key,
            @"firstSeen": seenTs,
            @"y": @(cardRect.origin.y)
        }];
    }

    [detected sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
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

    return detected;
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

        NSArray<NSDictionary *> *cards = [self detectVisibleOrderCardsOnWindow:win now:now];

        if (!queueOn || cards.count == 0) {
            [self hideAllBadges];
        } else {
            for (NSInteger i = 0; i < (NSInteger)cards.count; i++) {
                NSDictionary *entry = cards[i];
                CGRect cardRect = [entry[@"cardRect"] CGRectValue];
                CGRect anchorRect = [entry[@"anchorRect"] CGRectValue];
                double seenTs = [entry[@"firstSeen"] doubleValue];
                double rem = MAX(0.0, delaySec - (now - seenTs));
                NSString *cdText = rem <= 0.0 ? @"READY" : [NSString stringWithFormat:@"%.1fs", rem];

                UILabel *badge = [self badgeAtIndex:i onWindow:win];
                badge.text = [NSString stringWithFormat:@"#%02ld • %@", (long)(i + 1), cdText];

                CGFloat badgeW = 104.0;
                CGFloat badgeH = 20.0;
                CGFloat desiredX = CGRectGetMaxX(anchorRect) + 6.0;
                CGFloat maxAllowedX = CGRectGetMaxX(cardRect) - badgeW - 8.0;
                CGFloat badgeX = MIN(desiredX, maxAllowedX);
                badgeX = MAX(CGRectGetMinX(cardRect) + 8.0, badgeX);

                CGFloat badgeY = CGRectGetMidY(anchorRect) - (badgeH * 0.5);
                badgeY = MAX(CGRectGetMinY(cardRect) + 6.0, badgeY);

                badge.frame = CGRectMake(badgeX, badgeY, badgeW, badgeH);
            }
            for (NSInteger j = (NSInteger)cards.count; j < (NSInteger)self->_badgePool.count; j++) {
                self->_badgePool[j].hidden = YES;
            }
        }

        NSMutableArray<NSString *> *summary = [NSMutableArray array];
        for (NSInteger i = 0; i < (NSInteger)cards.count; i++) {
            NSDictionary *entry = cards[i];
            double seenTs = [entry[@"firstSeen"] doubleValue];
            double rem = MAX(0.0, delaySec - (now - seenTs));
            NSString *cdText = rem <= 0.0 ? @"READY" : [NSString stringWithFormat:@"%.1fs", rem];
            [summary addObject:[NSString stringWithFormat:@"#%02ld %@ [%@]", (long)(i + 1), entry[@"code"], cdText]];
        }

        NSString *line1 = [NSString stringWithFormat:@" LOCK:%@ | Đếm:%.1fs | Vuốt:%.2f | BUSY/FREE:OK",
                           lockOn ? @"ON" : @"OFF", delaySec, swipeTh];
        NSString *line2 = cards.count > 0
            ? [NSString stringWithFormat:@" Đơn trên màn (%lu): %@", (unsigned long)cards.count, [summary componentsJoinedByString:@" | "]]
            : @" Đơn trên màn (0): Chưa thấy thẻ đơn";
        NSString *line3 = [NSString stringWithFormat:@" Cảnh báo:%@ | Giữ 2 ngón 3s mở menu",
                           [self->_cfg[@"alert_on_new_order"] boolValue] ? @"ON" : @"OFF"];

        self->_hudLabel.text = [NSString stringWithFormat:@"%@\n%@\n%@", line1, line2, line3];
        [win bringSubviewToFront:self->_hudLabel];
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

    [sub addAction:[UIAlertAction actionWithTitle:(queueOn ? @"Tắt Hàng đợi #01/#02" : @"Bật Hàng đợi #01/#02")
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

    [sub addAction:[UIAlertAction actionWithTitle:@"Reset mốc đếm các đơn hiện tại"
                                            style:UIAlertActionStyleDefault
                                          handler:^(__unused UIAlertAction *action) {
        [self->_firstSeenTsByOrder removeAllObjects];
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
