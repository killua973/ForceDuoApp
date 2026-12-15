#import "FDPatch.h"
#import "FDSandbox.h"
#import "FDLog.h"
#include <fcntl.h>
#include <unistd.h>

static NSString *const kLandscapeLeft = @"UIInterfaceOrientationLandscapeLeft";
static NSString *const kLandscapeRight = @"UIInterfaceOrientationLandscapeRight";
static NSString *const kIpadOrientations = @"UISupportedInterfaceOrientations~ipad";
static NSString *const kRequiresFullScreen = @"UIRequiresFullScreen";

static NSString *plistStateDirectory(void) {
    NSFileManager *files = NSFileManager.defaultManager;
    NSString *path = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject
        stringByAppendingPathComponent:@"State/Plists"];
    [files createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:nil];
    return path;
}

@implementation FDPatch

+ (FDPatch *)shared {
    static FDPatch *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [FDPatch new]; });
    return shared;
}

- (NSString *)appPathForRecord:(FDAppRecord *)record {
    return [NSString stringWithFormat:@"/private/var/containers/Bundle/Application/%@/%@",
            record.containerUUID, record.bundleName];
}

- (NSString *)backupPathForBundleID:(NSString *)bundleID {
    return [plistStateDirectory() stringByAppendingPathComponent:
            [bundleID stringByAppendingPathExtension:@"backup.plist"]];
}

- (BOOL)hasBackupForBundleID:(NSString *)bundleID {
    return [NSFileManager.defaultManager fileExistsAtPath:[self backupPathForBundleID:bundleID]];
}

/// Reads and parses the live plist. Caller must hold a grant on the container.
static NSDictionary *readLivePlist(NSString *plistPath, NSError **error) {
    NSData *data = [NSData dataWithContentsOfFile:plistPath options:NSDataReadingMappedIfSafe error:error];
    if (!data) return nil;
    return [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable format:NULL error:error];
}

static BOOL plistHasLandscapePatch(NSDictionary *plist) {
    NSArray *ipad = plist[kIpadOrientations];
    BOOL landscape = [ipad containsObject:kLandscapeLeft] || [ipad containsObject:kLandscapeRight];
    NSNumber *fullScreen = plist[kRequiresFullScreen];
    return landscape && (!fullScreen || ![fullScreen boolValue]);
}

- (BOOL)isLandscapePatchedForRecord:(FDAppRecord *)record error:(NSError **)error {
    NSString *container = [self appPathForRecord:record].stringByDeletingLastPathComponent;
    NSString *plistPath = [[self appPathForRecord:record] stringByAppendingPathComponent:@"Info.plist"];
    NSString *method = nil;
    int64_t token = FDGrantAccess(container, &method);
    if (token < 0) {
        if (error) *error = [NSError errorWithDomain:FDErrorDomain code:2 userInfo:@{
            NSLocalizedDescriptionKey: NSLocalizedString(@"The app's bundle container cannot be reached on this iOS build (worse_query is patched from iOS 27.3 beta 2).", nil)}];
        return NO;
    }
    NSDictionary *plist = readLivePlist(plistPath, error);
    if (token != FDPersistentGrant) FDReleaseGrant(token);
    if (!plist) return NO;
    return plistHasLandscapePatch(plist);
}

- (NSString *)setLandscapePatched:(BOOL)patch forRecord:(FDAppRecord *)record error:(NSError **)error {
    NSString *appPath = [self appPathForRecord:record];
    NSString *container = appPath.stringByDeletingLastPathComponent;
    NSString *plistPath = [appPath stringByAppendingPathComponent:@"Info.plist"];

    NSString *method = nil;
    int64_t token = FDGrantAccess(container, &method);
    if (token < 0) {
        if (error) *error = [NSError errorWithDomain:FDErrorDomain code:2 userInfo:@{
            NSLocalizedDescriptionKey: [NSString stringWithFormat:NSLocalizedString(@"Could not open the bundle container of %@ (%@). Landscape patching needs worse_query, which is patched from iOS 27.3 beta 2.", nil), record.name, method ?: @"-"]}];
        return nil;
    }
    NSString *summary = nil;
    @try {
        NSError *readError = nil;
        NSDictionary *plist = readLivePlist(plistPath, &readError);
        if (!plist) {
            if (error) *error = readError ?: [NSError errorWithDomain:FDErrorDomain code:3 userInfo:@{NSLocalizedDescriptionKey: NSLocalizedString(@"The app's Info.plist could not be read.", nil)}];
            return nil;
        }
        BOOL already = plistHasLandscapePatch(plist);
        if (patch == already) {
            summary = [NSString stringWithFormat:NSLocalizedString(@"%@: already %@.", nil), record.name, patch ? @"patched" : @"original"];
            return summary;
        }

        NSData *newData = nil;
        if (patch) {
            // Keep the untouched plist so the toggle can always be reverted.
            if (![self hasBackupForBundleID:record.bundleID]) {
                NSError *writeError = nil;
                if (![NSData.dataWithContentsOfFile:plistPath options:NSDataReadingMappedIfSafe error:nil]
                        writeToFile:[self backupPathForBundleID:record.bundleID] options:NSDataWritingAtomic error:&writeError]) {
                    if (error) *error = writeError;
                    return nil;
                }
            }
            NSMutableDictionary *m = [plist mutableCopy];
            NSArray *ipad = m[kIpadOrientations];
            NSMutableArray *orientations = ipad ? [ipad mutableCopy] : [NSMutableArray arrayWithObject:@"UIInterfaceOrientationPortrait"];
            for (NSString *landscape in @[kLandscapeLeft, kLandscapeRight])
                if (![orientations containsObject:landscape]) [orientations addObject:landscape];
            m[kIpadOrientations] = orientations;
            m[kRequiresFullScreen] = @NO;
            newData = [NSPropertyListSerialization dataWithPropertyList:m format:NSPropertyListXMLFormat_v1_0 options:0 error:error];
        } else {
            NSString *backup = [self backupPathForBundleID:record.bundleID];
            newData = [NSData dataWithContentsOfFile:backup options:NSDataReadingMappedIfSafe error:error];
            if (!newData) {
                if (error) *error = [NSError errorWithDomain:FDErrorDomain code:4 userInfo:@{NSLocalizedDescriptionKey:
                    [NSString stringWithFormat:NSLocalizedString(@"No backup of %@'s Info.plist was found; the original keys cannot be restored.", nil), record.name]}];
                return nil;
            }
        }
        if (!newData) return nil;

        // Write atomically, then verify by reading back and checking the keys.
        if (![newData writeToFile:plistPath options:NSDataWritingAtomic error:error]) return nil;
        NSDictionary *check = readLivePlist(plistPath, nil);
        BOOL ok = patch ? plistHasLandscapePatch(check) : !plistHasLandscapePatch(check);
        if (!ok) {
            if (error) *error = [NSError errorWithDomain:FDErrorDomain code:5 userInfo:@{NSLocalizedDescriptionKey:
                NSLocalizedString(@"The written Info.plist did not verify. Nothing else was changed.", nil)}];
            return nil;
        }
        summary = [NSString stringWithFormat:@"• %@: %@", record.name,
                   patch ? NSLocalizedString(@"landscape on iPad enabled (re-sign the app to apply)", nil)
                         : NSLocalizedString(@"original Info.plist restored (re-sign the app to apply)", nil)];
        return summary;
    } @finally {
        if (token != FDPersistentGrant) FDReleaseGrant(token);
    }
}

@end
