#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

@interface SpingMenuController : NSObject <UIGestureRecognizerDelegate>
@property (nonatomic, strong) NSMutableDictionary *cfg;
@property (nonatomic, copy) NSString *cfgPath;
@property (nonatomic, copy) NSString *treeDumpPath;
@property (nonatomic, strong) UILabel *hudLabel;
@property (nonatomic, strong) NSTimer *hudTimer;
@property (nonatomic, assign) NSTimeInterval baseTs;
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
        _baseTs = [[NSDate date] timeIntervalSince1970];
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
        UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectMake(12, 98, w, 46)];
        lbl.numberOfLines = 2;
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

- (void)refreshHud {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *win = [self primaryWindow];
        [self ensureHudOnWindow:win];
        if (!self->_hudLabel || !win) return;

        BOOL lockOn = [self->_cfg[@"write_lock"] boolValue];
        BOOL queueOn = [self->_cfg[@"queue_enabled"] boolValue];
        double delaySec = [self->_cfg[@"accept_delay_sec"] doubleValue];
        double swipeTh = [self->_cfg[@"swipe_threshold"] doubleValue];
        double elapsed = MAX(0.0, [[NSDate date] timeIntervalSince1970] - self->_baseTs);
        double rem = MAX(0.0, delaySec - elapsed);
        NSString *cd = rem <= 0.0 ? @"READY" : [NSString stringWithFormat:@"%.1fs", rem];

        NSString *l1 = [NSString stringWithFormat:@" LOCK:%@ | Đếm:%.1fs (%@) | Vuốt:%.2f | BUSY/FREE:OK",
                        lockOn ? @"ON" : @"OFF", delaySec, cd, swipeTh];
        NSString *l2 = [NSString stringWithFormat:@" Hàng đợi(%@) | Cảnh báo:%@ | Giữ 2 ngón 3s mở menu",
                        queueOn ? @"ON" : @"OFF",
                        [self->_cfg[@"alert_on_new_order"] boolValue] ? @"ON" : @"OFF"];

        self->_hudLabel.text = [NSString stringWithFormat:@"%@\n%@", l1, l2];
        [win bringSubviewToFront:self->_hudLabel];
    });
}

- (void)collectNodesFromView:(UIView *)view
                    inWindow:(UIWindow *)win
                       depth:(NSInteger)depth
                        into:(NSMutableArray<NSDictionary *> *)outNodes {
    if (!view || view == _hudLabel || depth > 40) return;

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
                for
