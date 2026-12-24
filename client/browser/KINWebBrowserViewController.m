// Based on KINWebBrowser by David F. Muir V (2014), MIT, see LICENSE.KIN.
// The Pilot variant targets WKWebView and hosts one controller per tab.
#import "KINWebBrowserViewController.h"
static void *KINWebBrowserContext = &KINWebBrowserContext;

@implementation KINWebBrowserViewController
+ (instancetype)webBrowserWithConfiguration:(WKWebViewConfiguration *)configuration {
    return [[self alloc] initWithConfiguration:configuration];
}
- (id)initWithConfiguration:(WKWebViewConfiguration *)configuration {
    self = [super init];
    if (self) {
        self.tabID = NSUUID.UUID.UUIDString;
        self.wkWebView = [[WKWebView alloc] initWithFrame:CGRectZero configuration:configuration];
    }
    return self;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    [self.wkWebView setFrame:self.view.bounds];
    [self.wkWebView setAutoresizingMask:UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight];
    [self.wkWebView setNavigationDelegate:self];
    [self.wkWebView setUIDelegate:self];
    [self.wkWebView setMultipleTouchEnabled:YES];
    [self.wkWebView.scrollView setAlwaysBounceVertical:YES];
    self.wkWebView.allowsBackForwardNavigationGestures = YES;
    self.wkWebView.scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    [self.view addSubview:self.wkWebView];
    self.progressView = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
    self.progressView.trackTintColor = UIColor.clearColor;
    self.progressView.frame = CGRectMake(0,0,self.view.bounds.size.width,2);
    self.progressView.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [self.view addSubview:self.progressView];
    [self.wkWebView addObserver:self forKeyPath:@"estimatedProgress" options:0 context:KINWebBrowserContext];
}
- (void)home {
    NSString *path = [NSBundle.mainBundle pathForResource:@"home" ofType:@"html"];
    [self.wkWebView loadHTMLString:[NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] baseURL:nil];
}
- (void)loadRequest:(NSURLRequest *)request {
    [self.wkWebView loadRequest:request];
}
- (void)loadURL:(NSURL *)URL {
    [self loadRequest:[NSURLRequest requestWithURL:URL]];
}
- (void)webView:(WKWebView *)w didStartProvisionalNavigation:(WKNavigation *)nav {
    self.failure = nil;
    self.changed();
}
- (void)resetScrollPolicy {
    self.resetScrollPolicyFor = nil;
    [self.wkWebView callAsyncJavaScript:@"history.scrollRestoration='auto';"
        arguments:@{} inFrame:nil inContentWorld:WKContentWorld.defaultClientWorld completionHandler:nil];
}
- (void)webView:(WKWebView *)w didFinishNavigation:(WKNavigation *)nav {
    if (nav && self.resetScrollPolicyFor == nav) [self resetScrollPolicy];
    self.changed();
}
- (void)webView:(WKWebView *)w didFailProvisionalNavigation:(WKNavigation *)nav withError:(NSError *)error {
    if (nav && self.resetScrollPolicyFor == nav) [self resetScrollPolicy];
    if (error.code != NSURLErrorCancelled) self.failure = error.localizedDescription;
    self.changed();
}
- (void)webView:(WKWebView *)w didFailNavigation:(WKNavigation *)nav withError:(NSError *)error {
    [self webView:w didFailProvisionalNavigation:nav withError:error];
}
- (void)webView:(WKWebView *)w decidePolicyForNavigationAction:(WKNavigationAction *)action decisionHandler:(void (^)(WKNavigationActionPolicy))decision {
    NSString *scheme = action.request.URL.scheme.lowercaseString;
    BOOL ok = [@[@"http",@"https",@"about"] containsObject:scheme];
    decision(ok ? WKNavigationActionPolicyAllow : WKNavigationActionPolicyCancel);
}
- (WKWebView *)webView:(WKWebView *)w createWebViewWithConfiguration:(WKWebViewConfiguration *)config forNavigationAction:(WKNavigationAction *)action windowFeatures:(WKWindowFeatures *)features {
    return action.targetFrame ? nil : self.popup(config);
}
- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    if (context == KINWebBrowserContext) {
        self.progressView.alpha = 1;
        BOOL animated = self.wkWebView.estimatedProgress > self.progressView.progress;
        [self.progressView setProgress:self.wkWebView.estimatedProgress animated:animated];
        if (self.wkWebView.estimatedProgress >= 1) {
            [UIView animateWithDuration:0.3 animations:^{ self.progressView.alpha = 0; }
                completion:^(BOOL finished){ self.progressView.progress = 0; }];
        }
    } else [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
}
- (void)dealloc {
    [self.wkWebView setNavigationDelegate:nil];
    [self.wkWebView setUIDelegate:nil];
    if ([self isViewLoaded]) [self.wkWebView removeObserver:self forKeyPath:@"estimatedProgress"];
}
@end
