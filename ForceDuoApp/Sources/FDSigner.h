#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Re-signing support. A patched Info.plist is covered by the app's code signature
/// (CodeDirectory special slot + sealed resources), so a modified app will not launch
/// until it is re-signed. This module stores a user-supplied certificate
/// (.p12 + password) and provisioning profile in the keychain and re-signs app bundles
/// with that identity, producing a *valid* signature. It does not bypass or weaken
/// signature verification in any way.
@interface FDSigner : NSObject
@property (class, nonatomic, readonly) FDSigner *shared;

@property (class, nonatomic, readonly) BOOL hasCertificate;
/// "Common Name (expires …)" of the stored identity, or nil when none is stored.
+ (nullable NSString *)certificateSummary;

/// Stores the certificate and profile in the keychain. Both must belong to the user.
+ (BOOL)storeCertificateData:(NSData *)p12Data
                    password:(NSString *)password
                 profileData:(NSData *)profileData
                       error:(NSError **)error;
+ (void)clearCertificate;

/// YES when the app's main binary fails signature validation — i.e. its bundle was
/// modified (patched Info.plist) and the app must be re-signed before it will launch.
+ (BOOL)needsResignAtAppPath:(NSString *)appPath;

/// Installs the stored provisioning profile and re-signs every Mach-O in the bundle
/// (main binary + Frameworks/*.dylib) with the stored identity. Returns a summary.
- (nullable NSString *)resignAppAtPath:(NSString *)appPath error:(NSError **)error;

@end

NS_ASSUME_NONNULL_END
