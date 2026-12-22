#import <Foundation/Foundation.h>
#import "MCPOCRRequestContext.h"

@interface MCPOCRWorker : NSObject
- (NSDictionary *)exchange:(NSDictionary *)payload worker:(NSString *)worker context:(MCPOCRRequestContext *)context error:(NSString **)error;
- (void)stopWorker;
@end
