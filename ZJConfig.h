// Shared preference keys/defaults for ZiJiuShenQi tweak + prefs bundle.
// Prefs live in a plain plist both sides read/write directly; changes
// post a Darwin notification so SpringBoard applies them immediately.
#import <Foundation/Foundation.h>

static NSString *const kZJPrefsPath =
    @"/var/mobile/Library/Preferences/com.ntonia.zijiushenqi.plist";
static NSString *const kZJChangedNotification =
    @"com.ntonia.zijiushenqi.changed";

// Keys
static NSString *const kZJEnabledKey = @"enabled";          // BOOL, default YES
static NSString *const kZJModeKey = @"mode";                // 0=hold, 1=repeat
static NSString *const kZJHoldLockKey = @"holdLock";        // BOOL, default NO
static NSString *const kZJHoldUpKey = @"holdUp";            // BOOL, default YES
static NSString *const kZJHoldDownKey = @"holdDown";        // BOOL, default YES
static NSString *const kZJSecondsKey = @"seconds";          // double 1-10, default 5
static NSString *const kZJRepeatKeyKey = @"repeatKey";      // 0=lock 1=up 2=down
static NSString *const kZJRepeatCountKey = @"repeatCount";  // int 2-10, default 5

static NSDictionary *ZJLoadPrefs(void) {
    NSDictionary *prefs =
        [NSDictionary dictionaryWithContentsOfFile:kZJPrefsPath];
    return [prefs isKindOfClass:[NSDictionary class]] ? prefs : @{};
}
