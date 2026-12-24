#import "KINWebBrowserViewController.h"
typedef KINWebBrowserViewController Tab;
static NSDictionary *failure(NSString *message) { return @{@"error": message ?: @"Operation failed"}; }
static NSString *mail(NSString *name) { return [[NSHomeDirectory() stringByAppendingPathComponent:@"Library/Caches"] stringByAppendingPathComponent:name]; }
static NSURL *webURL(NSString *s) {
    if (![s isKindOfClass:NSString.class]) return nil;
    NSURL *u = [NSURL URLWithString:s];
    return (u.host.length && [@[@"http", @"https"] containsObject:u.scheme.lowercaseString]) ? u : nil;
}

static id<UIKeyInput> webEditor(UIView *view) {
    if (view.isFirstResponder && [view conformsToProtocol:@protocol(UIKeyInput)])
        return (id<UIKeyInput>)view;
    for (UIView *child in view.subviews) {
        id<UIKeyInput> input = webEditor(child);
        if (input) return input;
    }
    return nil;
}

static NSDictionary *tapPoint(WKWebView *web, NSDictionary *point) {
    UIWindow *window = web.window;
    CGFloat width = web.bounds.size.width;
    if (!window.isKeyWindow || ![point[@"horizontal"] isKindOfClass:NSNumber.class] ||
        ![point[@"vertical"] isKindOfClass:NSNumber.class])
        return failure(@"No active web target");
    // Both fractions use visualViewport.width as the scale denominator.
    CGPoint local = CGPointMake([point[@"horizontal"] doubleValue] * width,
                                [point[@"vertical"] doubleValue] * width);
    CGPoint screen = [web convertPoint:local toView:window];
    UIView *hit = [window hitTest:screen withEvent:nil];
    if (!CGRectContainsPoint(web.bounds,local) || ![hit isDescendantOfView:web] ||
        CGRectContainsPoint(web.keyboardLayoutGuide.layoutFrame,local))
        return failure(@"Target obscured by native UI or keyboard");
    return @{@"point":@{@"x":@(screen.x),@"y":@(screen.y)}};
}

@interface Browser : UIViewController <UITextFieldDelegate>
@property(nonatomic,strong) NSMutableArray<Tab *> *tabs;
@property(nonatomic,strong) Tab *active;
@property(nonatomic,strong) UITextField *address;
@property(nonatomic,strong) UIBarButtonItem *back,*forward,*chooser;
@property(nonatomic,strong) NSTimer *timer;
@property(nonatomic,copy) NSString *script,*pending;
@end

@implementation Browser
- (UIBarButtonItem *)button:(NSString *)symbol label:(NSString *)label action:(SEL)action {
    UIBarButtonItem *b = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:symbol]
        style:UIBarButtonItemStylePlain target:self action:action];
    b.accessibilityLabel = label;
    return b;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.tabs = [NSMutableArray array];
    self.script = [NSString stringWithContentsOfFile:[NSBundle.mainBundle pathForResource:@"dom" ofType:@"js"]
        encoding:NSUTF8StringEncoding error:nil];
    self.address = [[UITextField alloc] initWithFrame:CGRectMake(0,0,600,36)];
    self.address.placeholder = @"输入网址";
    self.address.borderStyle = UITextBorderStyleRoundedRect;
    self.address.backgroundColor = UIColor.secondarySystemBackgroundColor;
    self.address.keyboardType = UIKeyboardTypeURL;
    self.address.returnKeyType = UIReturnKeyGo;
    self.address.autocapitalizationType = UITextAutocapitalizationTypeNone;
    self.address.autocorrectionType = UITextAutocorrectionTypeNo;
    self.address.clearButtonMode = UITextFieldViewModeWhileEditing;
    self.address.font = [UIFont systemFontOfSize:15];
    self.address.delegate = self;
    self.navigationItem.titleView = self.address;
    self.navigationItem.rightBarButtonItem = [self button:@"arrow.clockwise" label:@"刷新" action:@selector(reload)];
    self.back = [self button:@"chevron.left" label:@"后退" action:@selector(backward)];
    self.forward = [self button:@"chevron.right" label:@"前进" action:@selector(forwardPage)];
    self.chooser = [[UIBarButtonItem alloc] initWithTitle:@"1" style:UIBarButtonItemStylePlain target:nil action:nil];
    self.chooser.accessibilityLabel = @"标签页";
    UIBarButtonItem *(^space)(void) = ^{return [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:nil action:nil];};
    self.toolbarItems = @[self.back,space(),self.forward,space(),
        [self button:@"plus" label:@"新标签页" action:@selector(newTab)],space(),
        self.chooser,space(),[self button:@"xmark" label:@"关闭标签页" action:@selector(closeTab)]];
    [self newTab];
    [self start];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(start) name:UIApplicationDidBecomeActiveNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(stop) name:UIApplicationWillResignActiveNotification object:nil];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    self.active.view.frame = self.view.safeAreaLayoutGuide.layoutFrame;
}
- (void)update {
    WKWebView *w = self.active.wkWebView;
    self.back.enabled = w.canGoBack;
    self.forward.enabled = w.canGoForward;
    if (!self.address.isEditing) self.address.text = webURL(w.URL.absoluteString) ? w.URL.absoluteString : @"";
    self.chooser.title = [NSString stringWithFormat:@"▢  %lu",(unsigned long)self.tabs.count];
    NSMutableArray *items = [NSMutableArray array];
    __weak Browser *owner = self;
    for (Tab *t in self.tabs) {
        UIAction *a = [UIAction actionWithTitle:t.wkWebView.title.length ? t.wkWebView.title : @"Pilot"
            image:nil identifier:nil handler:^(UIAction *action){ [owner activate:t]; }];
        if (t == self.active) a.state = UIMenuElementStateOn;
        [items addObject:a];
    }
    self.chooser.menu = [UIMenu menuWithChildren:items];
}
- (void)activate:(Tab *)tab {
    if (![self.tabs containsObject:tab]) return;
    [self.view.window endEditing:YES];
    [self.active willMoveToParentViewController:nil];
    [self.active.view removeFromSuperview];
    [self.active removeFromParentViewController];
    self.active = tab;
    [self addChildViewController:tab];
    tab.view.frame = self.view.safeAreaLayoutGuide.layoutFrame;
    [self.view addSubview:tab.view];
    [tab didMoveToParentViewController:self];
    [self update];
}
- (Tab *)add:(WKWebViewConfiguration *)configuration {
    if (self.tabs.count >= 12) return nil;
    Tab *tab = [Tab webBrowserWithConfiguration:configuration ?: [WKWebViewConfiguration new]];
    __weak Browser *owner = self;
    tab.changed = ^{ [owner update]; };
    tab.popup = ^WKWebView *(WKWebViewConfiguration *cfg){ return [owner add:cfg].wkWebView; };
    [self.tabs addObject:tab];
    [self activate:tab];
    return tab;
}
- (void)newTab { [[self add:nil] home]; }
- (void)closeTab {
    [self.active.wkWebView stopLoading];
    [self.tabs removeObject:self.active];
    if (self.tabs.count) [self activate:self.tabs.lastObject];
    else [self newTab];
}
- (void)backward { [self.active.wkWebView goBack]; }
- (void)forwardPage { [self.active.wkWebView goForward]; }
- (void)reload { [self reloadFromTop:nil completion:nil]; }
- (void)reloadFromTop:(NSString *)rid completion:(void (^)(id))done {
    Tab *tab = self.active;
    WKWebView *web = tab.wkWebView;
    NSURL *url = web.URL;
    [web endEditing:YES];
    NSString *prepare = @"const prior = history.scrollRestoration;"
        @"history.scrollRestoration='manual'; return prior;";
    [web callAsyncJavaScript:prepare arguments:@{} inFrame:nil
        inContentWorld:WKContentWorld.defaultClientWorld completionHandler:^(id prior,NSError *error) {
            if (rid && ![self.pending isEqual:rid]) return;
            if (self.active != tab || web.loading || ![web.URL isEqual:url] ||
                UIApplication.sharedApplication.applicationState != UIApplicationStateActive) {
                if (done) done(failure(@"Page changed before reload"));
                return;
            }
            if (done && error) {
                done(failure(@"Cannot change scroll restoration for this document"));
                return;
            }
            WKNavigation *navigation = [web reload];
            if ([prior isEqual:@"auto"]) tab.resetScrollPolicyFor = navigation;
            if (!navigation) {
                if ([prior isEqual:@"auto"]) [tab resetScrollPolicy];
                if (done) done(failure(@"Cannot reload this document"));
                return;
            }
            if (done) done([self info:tab]);
        }];
    if (done) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4*NSEC_PER_SEC),
        dispatch_get_main_queue(),^{ done(failure(@"Reload preparation timed out")); });
}
- (BOOL)textFieldShouldReturn:(UITextField *)field {
    NSString *s = [field.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSURL *url = webURL([s containsString:@"://"] ? s : [@"https://" stringByAppendingString:s]);
    if (!url) return NO;
    [field resignFirstResponder];
    [self.active loadURL:url];
    return YES;
}
- (NSDictionary *)info:(Tab *)tab {
    WKWebView *w = tab.wkWebView;
    return @{@"id":tab.tabID,@"active":@(tab == self.active),@"title":w.title ?: @"",
        @"url":w.URL.absoluteString ?: @"about:blank",@"loading":@(w.loading),@"failure":tab.failure ?: @""};
}
- (void)start {
    [self stop];
    NSString *path = mail(@"pilot-in.json");
    BOOL local = [path containsString:@"/Containers/Data/Application/"];
    if (!local || ![NSData.data writeToFile:path atomically:YES]) {
        self.address.placeholder = local ? @"App storage unavailable" : @"App container unavailable";
        return;
    }
    self.timer = [NSTimer scheduledTimerWithTimeInterval:0.1 target:self selector:@selector(poll) userInfo:nil repeats:YES];
}
- (void)stop {
    [self.timer invalidate];
    self.pending = nil;
    for (NSString *file in @[@"pilot-in.json",@"pilot-out.json"])
        [NSFileManager.defaultManager removeItemAtPath:mail(file) error:nil];
}
- (void)finish:(NSString *)rid result:(id)value {
    if (![rid isEqual:self.pending]) return;
    self.pending = nil;
    NSDictionary *reply = @{@"rid":rid,@"value":value ?: failure(@"No reply")};
    NSData *data = [NSJSONSerialization dataWithJSONObject:reply options:0 error:nil];
    if (!data || data.length > 450000)
        data = [NSJSONSerialization dataWithJSONObject:@{@"rid":rid,@"value":failure(@"Oversized result")} options:0 error:nil];
    [data writeToFile:mail(@"pilot-out.json") options:NSDataWritingAtomic | NSDataWritingFileProtectionComplete error:nil];
}
- (void)poll {
    if (self.pending || UIApplication.sharedApplication.applicationState != UIApplicationStateActive ||
        !UIApplication.sharedApplication.protectedDataAvailable) return;
    NSString *path = mail(@"pilot-in.json");
    if (![NSFileManager.defaultManager attributesOfItemAtPath:path error:nil].fileSize) return;
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (![NSData.data writeToFile:path atomically:YES] || !data || data.length > 262144) return;
    NSDictionary *q = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![q isKindOfClass:NSDictionary.class] || ![q[@"rid"] isKindOfClass:NSString.class] ||
        ![q[@"op"] isKindOfClass:NSString.class] || ![q[@"expires"] isKindOfClass:NSNumber.class] ||
        [q[@"expires"] doubleValue] < NSDate.date.timeIntervalSince1970) return;
    NSString *rid = self.pending = q[@"rid"];
    void (^done)(id) = ^(id value){ [self finish:rid result:value]; };
    NSString *op = q[@"op"];
    if ([op isEqual:@"tabs"]) {
        NSMutableArray *rows = [NSMutableArray array];
        for (Tab *t in self.tabs) [rows addObject:[self info:t]];
        return done(rows);
    }
    if ([op isEqual:@"new"]) {
        NSURL *url = webURL(q[@"url"]);
        if (!url && ![q[@"url"] isEqual:@"about:blank"]) return done(failure(@"Invalid URL"));
        Tab *tab = [self add:nil];
        if (!tab) return done(failure(@"12 tab limit"));
        if (url) [tab loadURL:url]; else [tab home];
        return done([self info:tab]);
    }
    Tab *tab = nil;
    for (Tab *t in self.tabs) if ([t.tabID isEqual:q[@"tab"]]) tab = t;
    if (!tab) return done(failure(@"Tab no longer exists"));
    if ([op isEqual:@"activate"]) {
        if (tab != self.active) [self activate:tab];
        return done([self info:tab]);
    }
    if (tab != self.active) return done(failure(@"Inactive tab. Call cua.getTab(id) first."));
    WKWebView *w = tab.wkWebView;
    if ([op isEqual:@"characterTarget"]) {
        op = @"editTarget";
        NSMutableDictionary *edit = q.mutableCopy;
        edit[@"op"] = op;
        edit[@"mode"] = @"characters";
        q = edit;
    }
    if (([op isEqual:@"editTarget"] || [op isEqual:@"selectText"]) && q[@"target"][@"rect"]) {
        NSDictionary *r = q[@"target"][@"rect"];
        CGRect box = CGRectMake([r[@"x"] doubleValue],[r[@"y"] doubleValue],
                               [r[@"width"] doubleValue],[r[@"height"] doubleValue]);
        CGRect bar = [self.address convertRect:self.address.bounds toView:self.view.window];
        NSString *text = q[@"text"];
        if (![text isKindOfClass:NSString.class]) return done(failure(@"Missing text"));
        if (CGRectContainsRect(CGRectInset(bar,-2,-2),box) && fabs(box.size.width-bar.size.width)<3) {
            if ([op isEqual:@"editTarget"]) {
                self.address.text = text;
                [self.address sendActionsForControlEvents:UIControlEventEditingChanged];
                return done(@{@"updated":@([self.address.text isEqual:text])});
            }
            NSString *value = self.address.text ?: @"";
            NSRange range = [value rangeOfString:text];
            if (!text.length || range.location == NSNotFound ||
                [value rangeOfString:text options:NSBackwardsSearch].location != range.location)
                return done(failure(@"Select a unique, existing substring"));
            if (![self.address becomeFirstResponder]) return done(failure(@"Cannot focus the address bar"));
            UITextPosition *a = [self.address positionFromPosition:self.address.beginningOfDocument offset:range.location];
            UITextPosition *b = [self.address positionFromPosition:a offset:range.length];
            self.address.selectedTextRange = [self.address textRangeFromPosition:a toPosition:b];
            if (![[self.address textInRange:self.address.selectedTextRange] isEqual:text])
                return done(failure(@"Selection failed"));
            return done(@{@"start":@(range.location),@"end":@(NSMaxRange(range))});
        }
        CGRect local = [w convertRect:box fromView:self.view.window];
        if (!CGRectContainsPoint(w.bounds,CGPointMake(CGRectGetMidX(local),CGRectGetMidY(local))))
            return done(failure(@"Unsupported native control"));
        NSMutableDictionary *mapped = q.mutableCopy;
        mapped[@"target"] = @{@"local":@[@(local.origin.x),@(local.origin.y),@(local.size.width),@(local.size.height)],
                             @"viewport":@(w.bounds.size.width),@"label":q[@"target"][@"label"] ?: @""};
        q = mapped;
    }
    if ([op isEqual:@"info"]) return done([self info:tab]);
    if ([op isEqual:@"close"]) { [self closeTab]; return done(@{@"closed":@YES}); }
    if ([op isEqual:@"goto"]) {
        NSURL *url = webURL(q[@"url"]);
        if (!url) return done(failure(@"Invalid URL"));
        [tab loadURL:url];
    } else if ([op isEqual:@"reload"]) return [self reloadFromTop:rid completion:done];
    else if ([op isEqual:@"reloadRestoringScroll"]) [w reload];
    else if ([op isEqual:@"back"] && w.canGoBack) [self backward];
    else if ([op isEqual:@"forward"] && w.canGoForward) [self forwardPage];
    else if ([@[@"snapshot",@"count",@"tapTarget",@"editTarget",@"replaceSelection",@"verifyPrefix",@"verifyEdit",@"selectText",@"text"] containsObject:op]) {
        if (w.loading || !self.script) return done(failure(@"Page not ready"));
        [w callAsyncJavaScript:self.script arguments:@{@"request":q} inFrame:nil
            inContentWorld:WKContentWorld.defaultClientWorld completionHandler:^(id result,NSError *err){
                if (![self.pending isEqual:rid]) return;
                if (err) return done(failure(err.localizedDescription));
                if (![result isKindOfClass:NSDictionary.class] || result[@"error"]) return done(result);
                if (tab != self.active || UIApplication.sharedApplication.applicationState != UIApplicationStateActive ||
                    !UIApplication.sharedApplication.protectedDataAvailable || w.loading ||
                    [q[@"expires"] doubleValue] < NSDate.date.timeIntervalSince1970)
                    return done(failure(@"Page changed, expired or no longer active"));
                if ([op isEqual:@"tapTarget"] || [op isEqual:@"editTarget"]) {
                    if ([result[@"focused"] boolValue]) return done(result);
                    return done(tapPoint(w,result));
                }
                if ([op isEqual:@"verifyPrefix"] ||
                    ([op isEqual:@"replaceSelection"] && [q[@"mode"] isEqual:@"characters"] && [q[@"text"] length])) {
                    if (!webEditor(w) || !w.window.isKeyWindow)
                        return done(failure(@"No focused WebKit text editor"));
                    return done(result);
                }
                if (![op isEqual:@"replaceSelection"] || ![result[@"readyForInput"] boolValue])
                    return done(result);
                id<UIKeyInput> editor = webEditor(w);
                NSString *replacement = q[@"text"];
                if (!editor || !w.window.isKeyWindow || ![replacement isKindOfClass:NSString.class])
                    return done(failure(@"No focused WebKit text editor"));
                if (replacement.length) [editor insertText:replacement];
                else [editor deleteBackward];
                NSDictionary *verify = @{@"op":@"verifyEdit",@"editID":q[@"editID"] ?: @"",@"text":replacement};
                [w callAsyncJavaScript:self.script arguments:@{@"request":verify} inFrame:nil
                    inContentWorld:WKContentWorld.defaultClientWorld completionHandler:^(id value,NSError *error){
                        done(error ? failure(error.localizedDescription) : value);
                    }];
            }];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 6*NSEC_PER_SEC),dispatch_get_main_queue(),^{done(failure(@"DOM timeout"));});
        return;
    } else return done(failure(@"Navigation unavailable"));
    done([self info:tab]);
}
@end

@interface AppDelegate : UIResponder <UIApplicationDelegate>
@property(nonatomic,strong) UIWindow *window;
@end
@implementation AppDelegate
- (BOOL)application:(UIApplication *)app didFinishLaunchingWithOptions:(NSDictionary *)opts {
    self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:[Browser new]];
    nav.toolbarHidden = NO;
    self.window.tintColor = UIColor.systemTealColor;
    self.window.rootViewController = nav;
    [self.window makeKeyAndVisible];
    return YES;
}
@end
int main(int argc,char **argv) {
    @autoreleasepool { return UIApplicationMain(argc,argv,nil,NSStringFromClass(AppDelegate.class)); }
}
