#import "FDSigner.h"
#include <dlfcn.h>
#include <Security/Security.h>

static NSString *const kService = @"ForceLandscape.signing";
static NSString *const kAccountCert = @"certificate";   // JSON: p12 (base64) + password
static NSString *const kAccountProfile = @"profile";    // raw .mobileprovision bytes

// The SecCodeSigner API is exported by Security.framework on iOS but not declared in the
// public iOS headers; resolve it at runtime like the rest of this app resolves private APIs.
// Signatures follow Security.framework's SecCodeSigner.h; verify against the SDK on device.
typedef struct __SecStaticCode *SecStaticCodeRef;
typedef struct __SecCodeSigner *SecCodeSignerRef;
typedef uint32_t SecCSFlags;
typedef uint32_t SecCodeSignerOptions;
#define kSecCSDefaultFlags 0

static OSStatus (*p_SecStaticCodeCreateWithPath)(CFURLRef, SecCSFlags, SecStaticCodeRef *) = NULL;
static OSStatus (*p_SecStaticCodeCheckValidity)(SecStaticCodeRef, SecCSFlags, void *) = NULL;
static OSStatus (*p_SecCodeSignerCreate)(SecStaticCodeRef, SecCodeSignerOptions, SecCodeSignerRef *) = NULL;
static OSStatus (*p_SecCodeSignerSetIdentity)(SecCodeSignerRef, SecIdentityRef) = NULL;
static OSStatus (*p_SecCodeSignerSign)(SecCodeSignerRef, CFErrorRef *) = NULL;
static CFTypeRef (*p_SecCodeCopySigningInformation)(SecStaticCodeRef, SecCSFlags, CFDictionaryRef *) = NULL;

static BOOL loadSignerAPI(void) {
    static BOOL loaded = NO;
    static BOOL ok = NO;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *sec = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_LAZY | RTLD_LOCAL);
        if (!sec) return;
        p_SecStaticCodeCreateWithPath = (void *)dlsym(sec, "SecStaticCodeCreateWithPath");
        p_SecStaticCodeCheckValidity = (void *)dlsym(sec, "SecStaticCodeCheckValidity");
        p_SecCodeSignerCreate = (void *)dlsym(sec, "SecCodeSignerCreate");
        p_SecCodeSignerSetIdentity = (void *)dlsym(sec, "SecCodeSignerSetIdentity");
        p_SecCodeSignerSign = (void *)dlsym(sec, "SecCodeSignerSign");
        p_SecCodeCopySigningInformation = (void *)dlsym(sec, "SecCodeCopySigningInformation");
        loaded = ok = p_SecStaticCodeCreateWithPath && p_SecStaticCodeCheckValidity;
    });
    (void)loaded;
    return ok;
}

#pragma mark - Keychain storage

static NSDictionary *keychainQuery(NSString *account) {
    return @{(__bridge NSString *)kSecClass: (__bridge NSString *)kSecClassGenericPassword,
             (__bridge NSString *)kSecAttrService: kService,
             (__bridge NSString *)kSecAttrAccount: account};
}

static NSData *keychainRead(NSString *account) {
    NSMutableDictionary *q = [keychainQuery(account) mutableCopy];
    q[(__bridge NSString *)kSecReturnData] = @YES;
    q[(__bridge NSString *)kSecMatchLimit] = (__bridge NSString *)kSecMatchLimitOne;
    CFTypeRef result = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)q, &result) != errSecSuccess) return nil;
    return CFBridgingRelease(result);
}

static BOOL keychainWrite(NSString *account, NSData *data) {
    NSDictionary *attrs = @{(__bridge NSString *)kSecValueData: data,
                            (__bridge NSString *)kSecAttrAccessible: (__bridge NSString *)kSecAttrAccessibleAfterFirstUnlock};
    OSStatus status = SecItemUpdate((__bridge CFDictionaryRef)keychainQuery(account), (__bridge CFDictionaryRef)attrs);
    if (status == errSecItemNotFound) {
        NSMutableDictionary *add = [keychainQuery(account) mutableCopy];
        [add addEntriesFromDictionary:attrs];
        status = SecItemAdd((__bridge CFDictionaryRef)add, NULL);
    }
    return status == errSecSuccess;
}

@implementation FDSigner

+ (FDSigner *)shared {
    static FDSigner *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [FDSigner new]; });
    return shared;
}

+ (BOOL)hasCertificate { return keychainRead(kAccountCert) != nil; }

+ (NSString *)certificateSummary {
    NSData *blob = keychainRead(kAccountCert);
    if (!blob) return nil;
    NSDictionary *dict = [NSJSONSerialization JSONObjectWithData:blob options:0 error:nil];
    NSData *p12 = [[NSData alloc] initWithBase64EncodedString:dict[@"p12"] options:0];
    NSString *password = dict[@"password"];
    if (!p12 || !password) return nil;
    NSDictionary *items = CFBridgingRelease(SecPKCS12Import((__bridge CFDataRef)p12,
        (__bridge CFDictionaryRef)@{(__bridge NSString *)kSecImportExportPassphrase: password}, NULL));
    SecIdentityRef identity = (__bridge SecIdentityRef)items[(__bridge NSString *)kSecImportItemIdentity];
    if (!identity) return nil;
    SecCertificateRef cert = NULL;
    if (SecIdentityCopyCertificate(identity, &cert) != errSecSuccess || !cert) return nil;
    CFStringRef summary = NULL;
    SecCertificateCopySubjectSummary(cert, &summary);
    NSString *name = CFBridgingRelease(summary);
    CFRelease(cert);
    return name;
}

+ (BOOL)storeCertificateData:(NSData *)p12Data password:(NSString *)password profileData:(NSData *)profileData error:(NSError **)error {
    if (!p12Data.length || !password.length || !profileData.length) {
        if (error) *error = [NSError errorWithDomain:@"ForceLandscape" code:1 userInfo:@{NSLocalizedDescriptionKey: NSLocalizedString(@"Certificate, password and provisioning profile are all required.", nil)}];
        return NO;
    }
    // Validate the p12 + password before storing anything.
    NSDictionary *items = CFBridgingRelease(SecPKCS12Import((__bridge CFDataRef)p12Data,
        (__bridge CFDictionaryRef)@{(__bridge NSString *)kSecImportExportPassphrase: password}, NULL));
    if (!items[(__bridge NSString *)kSecImportItemIdentity]) {
        if (error) *error = [NSError errorWithDomain:@"ForceLandscape" code:2 userInfo:@{NSLocalizedDescriptionKey: NSLocalizedString(@"The .p12 could not be opened with that password (no identity inside).", nil)}];
        return NO;
    }
    NSData *blob = [NSJSONSerialization dataWithJSONObject:@{@"p12": [p12Data base64EncodedStringWithOptions:0], @"password": password} options:0 error:nil];
    if (!blob || !keychainWrite(kAccountCert, blob) || !keychainWrite(kAccountProfile, profileData)) {
        if (error) *error = [NSError errorWithDomain:@"ForceLandscape" code:3 userInfo:@{NSLocalizedDescriptionKey: NSLocalizedString(@"The keychain refused to store the certificate.", nil)}];
        return NO;
    }
    return YES;
}

+ (void)clearCertificate {
    SecItemDelete((__bridge CFDictionaryRef)keychainQuery(kAccountCert));
    SecItemDelete((__bridge CFDictionaryRef)keychainQuery(kAccountProfile));
}

+ (SecIdentityRef)storedIdentity {
    NSData *blob = keychainRead(kAccountCert);
    if (!blob) return NULL;
    NSDictionary *dict = [NSJSONSerialization JSONObjectWithData:blob options:0 error:nil];
    NSData *p12 = [[NSData alloc] initWithBase64EncodedString:dict[@"p12"] options:0];
    NSDictionary *items = CFBridgingRelease(SecPKCS12Import((__bridge CFDataRef)p12,
        (__bridge CFDictionaryRef)@{(__bridge NSString *)kSecImportExportPassphrase: dict[@"password"]}, NULL));
    return (__bridge SecIdentityRef)items[(__bridge NSString *)kSecImportItemIdentity];
}

#pragma mark - Signature validity (public API)

+ (BOOL)needsResignAtAppPath:(NSString *)appPath {
    if (!loadSignerAPI()) return NO;
    NSString *binary = [appPath stringByAppendingPathComponent:appPath.lastPathComponent.stringByDeletingPathExtension];
    SecStaticCodeRef code = NULL;
    if (p_SecStaticCodeCreateWithPath((__bridge CFURLRef)[NSURL fileURLWithPath:binary], kSecCSDefaultFlags, &code) != errSecSuccess || !code)
        return NO;
    OSStatus status = p_SecStaticCodeCheckValidity(code, kSecCSDefaultFlags, NULL);
    CFRelease(code);
    return status != errSecSuccess;
}

#pragma mark - Re-sign

/// Main binary plus every Mach-O under Frameworks/.
static NSArray<NSString *> *machoPathsInApp(NSString *appPath) {
    NSMutableArray *paths = [NSMutableArray array];
    [paths addObject:[appPath stringByAppendingPathComponent:appPath.lastPathComponent.stringByDeletingPathExtension]];
    NSString *frameworks = [appPath stringByAppendingPathComponent:@"Frameworks"];
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:frameworks error:nil])
        if ([name.pathExtension isEqualToString:@"dylib"] || [name hasPrefix:@"lib"])
            [paths addObject:[frameworks stringByAppendingPathComponent:name]];
    return paths;
}

- (NSString *)resignAppAtPath:(NSString *)appPath error:(NSError **)error {
    if (!loadSignerAPI()) {
        if (error) *error = [NSError errorWithDomain:@"ForceLandscape" code:10 userInfo:@{NSLocalizedDescriptionKey:
            NSLocalizedString(@"This iOS build does not expose the Security.framework signing API. Re-sign the app externally (Sideloadly/AltStore) with your certificate.", nil)}];
        return nil;
    }
    SecIdentityRef identity = [FDSigner storedIdentity];
    if (!identity) {
        if (error) *error = [NSError errorWithDomain:@"ForceLandscape" code:11 userInfo:@{NSLocalizedDescriptionKey:
            NSLocalizedString(@"No certificate is stored. Add one in Settings first.", nil)}];
        return nil;
    }
    NSData *profile = keychainRead(kAccountProfile);
    if (profile) [profile writeToFile:[appPath stringByAppendingPathComponent:@"embedded.mobileprovision"] atomically:YES];

    if (!p_SecCodeSignerCreate || !p_SecCodeSignerSetIdentity || !p_SecCodeSignerSign) {
        if (error) *error = [NSError errorWithDomain:@"ForceLandscape" code:12 userInfo:@{NSLocalizedDescriptionKey:
            NSLocalizedString(@"This iOS build does not export the SecCodeSigner API. Re-sign the app externally (Sideloadly/AltStore) with your certificate.", nil)}];
        return nil;
    }
    NSMutableArray *signed = [NSMutableArray array];
    for (NSString *binary in machoPathsInApp(appPath)) {
        if (![NSFileManager.defaultManager fileExistsAtPath:binary]) continue;
        SecStaticCodeRef code = NULL;
        if (p_SecStaticCodeCreateWithPath((__bridge CFURLRef)[NSURL fileURLWithPath:binary], kSecCSDefaultFlags, &code) != errSecSuccess || !code) {
            if (error) *error = [NSError errorWithDomain:@"ForceLandscape" code:13 userInfo:@{NSLocalizedDescriptionKey:
                [NSString stringWithFormat:NSLocalizedString(@"Could not open %@ for signing.", nil), binary.lastPathComponent]}];
            return nil;
        }
        SecCodeSignerRef signer = NULL;
        OSStatus status = p_SecCodeSignerCreate(code, 0, &signer);
        if (status == errSecSuccess) status = p_SecCodeSignerSetIdentity(signer, identity);
        if (status == errSecSuccess) status = p_SecCodeSignerSign(signer, NULL);
        if (code) CFRelease(code);
        if (signer) CFRelease(signer);
        if (status != errSecSuccess) {
            if (error) *error = [NSError errorWithDomain:@"ForceLandscape" code:14 userInfo:@{NSLocalizedDescriptionKey:
                [NSString stringWithFormat:NSLocalizedString(@"Signing %@ failed (OSStatus %d).", nil), binary.lastPathComponent, (int)status]}];
            return nil;
        }
        [signed addObject:binary.lastPathComponent];
    }
    if (![FDSigner needsResignAtAppPath:appPath])
        return [NSString stringWithFormat:NSLocalizedString(@"Re-signed %lu binar%@ and installed the provisioning profile. The app can be launched again.", nil),
                (unsigned long)signed.count, signed.count == 1 ? @"y" : @"ies"];
    if (error) *error = [NSError errorWithDomain:@"ForceLandscape" code:15 userInfo:@{NSLocalizedDescriptionKey:
        NSLocalizedString(@"Signing finished but the signature still does not validate. The certificate may not match the provisioning profile.", nil)}];
    return nil;
}

@end
