//
//  ZJTEntry.m — dylib 入口（纯 runtime，不依赖 Logos/substrate）
//
//  注入后 2 秒在 keyWindow 上挂一个悬浮球：
//    单击 → 显示收发日志
//    长按 → 未连接则自动扫描并连第一台设备，然后下发开闸
//
#import <UIKit/UIKit.h>
#import "ZJTKit.h"

static NSMutableArray<NSString *> *gLog = nil;
static UITextView *gPanel = nil;

@interface ZJTEntry : NSObject
+ (void)attach;
+ (void)doOpen;
@end

@implementation ZJTEntry

+ (void)attach {
    UIWindow *win = nil;
    for (UIWindow *w in UIApplication.sharedApplication.windows) {
        if (w.isKeyWindow) { win = w; break; }
    }
    if (!win) win = UIApplication.sharedApplication.windows.firstObject;
    if (!win) return;

    gLog = [NSMutableArray array];
    [ZJTKit shared].logHandler = ^(NSString *line) {
        if (!gLog) gLog = [NSMutableArray array];
        [gLog addObject:line];
        if (gLog.count > 200) [gLog removeObjectAtIndex:0];
        if (gPanel.superview) {
            dispatch_async(dispatch_get_main_queue(), ^{
                gPanel.text = [gLog componentsJoinedByString:@"\n"];
            });
        }
    };

    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.frame = CGRectMake(0, 0, 58, 58);
    b.center = CGPointMake(win.bounds.size.width - 44, 150);
    b.backgroundColor = [UIColor colorWithRed:0.86 green:0.30 blue:0.22 alpha:0.95];
    b.layer.cornerRadius = 29;
    b.layer.masksToBounds = YES;
    b.titleLabel.font = [UIFont boldSystemFontOfSize:12];
    b.titleLabel.numberOfLines = 2;
    b.titleLabel.textAlignment = NSTextAlignmentCenter;
    [b setTitle:@"开闸\nZJT" forState:UIControlStateNormal];
    [b addTarget:self action:@selector(tap:) forControlEvents:UIControlEventTouchUpInside];
    [b addGestureRecognizer:[[UILongPressGestureRecognizer alloc]
                            initWithTarget:self action:@selector(longPress:)]];
    [win addSubview:b];
}

+ (void)tap:(UIButton *)b {
    if (gPanel.superview) { [gPanel removeFromSuperview]; return; }
    UIWindow *win = b.window;
    gPanel = [[UITextView alloc] initWithFrame:CGRectMake(10, 90, win.bounds.size.width - 20, 320)];
    gPanel.editable = NO;
    gPanel.font = [UIFont fontWithName:@"Menlo" size:10] ?: [UIFont systemFontOfSize:10];
    gPanel.backgroundColor = [UIColor colorWithWhite:0 alpha:0.82];
    gPanel.textColor = [UIColor colorWithRed:0.5 green:1 blue:0.5 alpha:1];
    gPanel.text = gLog.count ? [gLog componentsJoinedByString:@"\n"] : @"(暂无日志)";
    [win addSubview:gPanel];
}

+ (void)longPress:(UILongPressGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateBegan) return;
    ZJTKit *k = [ZJTKit shared];
    [gLog addObject:@"longpress → gate"];
    if (k.state == ZJTLinkStateReady) { [self doOpen]; return; }

    NSString *pwd = [[NSUserDefaults standardUserDefaults] stringForKey:@"ZJTPassword"] ?: @"12345678";
    [k startScan:nil];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        ZJTDeviceInfo *d = [k devices].firstObject;
        if (!d) { [gLog addObject:@"未发现设备"]; return; }
        [gLog addObject:[NSString stringWithFormat:@"connecting %@", d.name]];
        [k connect:d password:pwd completion:^(BOOL ok, NSError *e) {
            [gLog addObject:[NSString stringWithFormat:@"connect %@ %@",
                             ok ? @"ok" : @"fail", e.localizedDescription ?: @""]];
            if (ok) [self doOpen];
        }];
    });
}

+ (void)doOpen {
    [[ZJTKit shared] gateAction:ZJTGateActionOpen completion:^(BOOL ok, NSError *e) {
        [gLog addObject:ok ? @"OPEN ok" :
         [NSString stringWithFormat:@"OPEN fail: %@", e.localizedDescription ?: @"?"]];
    }];
}
@end

__attribute__((constructor))
static void ZJTEntryInit(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [ZJTEntry attach];
    });
}
