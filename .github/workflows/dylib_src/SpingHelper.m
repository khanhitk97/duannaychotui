#import <Foundation/Foundation.h>

static NSString *SpingConfigPath(void) {
    NSArray<NSString *> *paths = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    NSString *docDir = paths.firstObject ?: NSTemporaryDirectory();
    return [docDir stringByAppendingPathComponent:@"sping_helper_cfg.json"];
}

static NSDictionary *SpingDefaultConfig(void) {
    return @{
        @"write_lock": @YES,
        @"accept_delay_sec": @7.0,
        @"swipe_threshold": @0.0,
        @"preserve_busy_free_check": @YES,
        @"alert_on_new_order": @YES
    };
}

__attribute__((constructor))
static void SpingHelperInit(void) {
    NSString *path = SpingConfigPath();
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:path]) {
        NSData *data = [NSJSONSerialization dataWithJSONObject:SpingDefaultConfig()
                                                      options:NSJSONWritingPrettyPrinted
                                                        error:nil];
        [data writeToFile:path atomically:YES];
    }
    NSLog(@"[SpingHelper] Step 1 loaded. Config path: %@", path);
}
