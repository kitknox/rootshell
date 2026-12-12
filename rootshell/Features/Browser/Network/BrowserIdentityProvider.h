#ifndef BrowserIdentityProvider_h
#define BrowserIdentityProvider_h

#import <Foundation/Foundation.h>

/// Native macOS plug-in boundary. Returns SecIdentity references, never key bytes.
@protocol BrowserIdentityProvider <NSObject>
- (nullable NSArray *)clientIdentities;
@end

#endif
