#import <Foundation/Foundation.h>
#import "FDEngine.h"

NS_ASSUME_NONNULL_BEGIN

/// Per-app orientation patching on iPad. The CoreServicesStore record does not cache
/// orientation metadata (SpringBoard reads UISupportedInterfaceOrientations~ipad and
/// UIRequiresFullScreen from the app's own Info.plist), so the patch target is the plist
/// inside the app's bundle container:
///   /private/var/containers/Bundle/Application/<containerUUID>/<bundleName>/Info.plist
/// That tree is outside what hotd0g can reach, so access goes through worse_query
/// (iOS 15.0 - 27.3 beta 1). The untouched plist is backed up in the app's own storage
/// before the first change and restored when the app is switched off.
@interface FDPatch : NSObject
@property (class, nonatomic, readonly) FDPatch *shared;

/// /private/var/containers/Bundle/Application/<containerUUID>/<bundleName>
- (NSString *)appPathForRecord:(FDAppRecord *)record;

/// Reads the live Info.plist and reports whether landscape-on-iPad is patched in.
- (BOOL)isLandscapePatchedForRecord:(FDAppRecord *)record error:(NSError **)error;

/// Applies (patch=YES) or restores (patch=NO) the orientation keys of the app's Info.plist:
/// adds UIInterfaceOrientationLandscapeLeft/Right to UISupportedInterfaceOrientations~ipad
/// and clears UIRequiresFullScreen. Returns a human-readable summary, nil + error on failure.
- (nullable NSString *)setLandscapePatched:(BOOL)patch
                                 forRecord:(FDAppRecord *)record
                                     error:(NSError **)error;

/// Whether an untouched backup of the app's Info.plist exists.
- (BOOL)hasBackupForBundleID:(NSString *)bundleID;

/// Path of the stored backup for a bundle ID (inside the app's own Application Support).
- (NSString *)backupPathForBundleID:(NSString *)bundleID;

@end

NS_ASSUME_NONNULL_END
