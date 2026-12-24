// Adapted from David Muir's KINWebBrowser. See LICENSE.KIN.
#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>

@interface KINWebBrowserViewController : UIViewController <WKNavigationDelegate, WKUIDelegate>
@property(nonatomic,strong) WKWebView *wkWebView;
@property(nonatomic,strong) UIProgressView *progressView;
@property(nonatomic,strong) WKNavigation *resetScrollPolicyFor;
- (void)resetScrollPolicy;
@property(nonatomic,copy) NSString *tabID;
@property(nonatomic,copy) NSString *failure;
@property(nonatomic,copy) void (^changed)(void);
@property(nonatomic,copy) WKWebView *(^popup)(WKWebViewConfiguration *);
+ (instancetype)webBrowserWithConfiguration:(WKWebViewConfiguration *)configuration;
- (void)loadURL:(NSURL *)URL;
- (void)home;
@end
