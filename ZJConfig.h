// Shared preference keys/defaults for ZiJiuShenQi tweak + prefs bundle.
// Prefs go through CFPreferences (domain com.ntonia.zijiushenqi):
// the prefs bundle runs inside Preferences.app, whose sandbox blocks
// direct writes to /var/mobile/Library/Preferences/*.plist — the old
// writeToFile: path failed silently there, so SpringBoard kept
// reading defaults and mode/key changes never applied (device
// report 2027-01-01: repeat-press volume keys did nothing).
// CFPreferencesSetAppValue routes through cfprefsd and lands in the
// same plist; the tweak reads it back with CFPreferencesCopyAppValue.
// Changes also post a Darwin notification so SpringBoard applies
// them immediately without a respring.
#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>

static NSString *const kZJPrefsDomain = @"com.ntonia.zijiushenqi";
static NSString *const kZJPrefsPath =
    @"/var/mobile/Library/Preferences/com.ntonia.zijiushenqi.plist";
static NSString *const kZJChangedNotification =
    @"com.ntonia.zijiushenqi.changed";

// Keys
static NSString *const kZJEnabledKey = @"enabled";          // BOOL, default YES
static NSString *const kZJModeKey = @"mode";                // 0=hold, 1=repeat
static NSString *const kZJHoldUpKey = @"holdUp";            // BOOL, default YES
static NSString *const kZJHoldDownKey = @"holdDown";        // BOOL, default YES
static NSString *const kZJSecondsKey = @"seconds";          // double 1-10, default 5
static NSString *const kZJRepeatKeyKey = @"repeatKey";      // 1=up 2=down (legacy 0=lock -> up)
static NSString *const kZJRepeatCountKey = @"repeatCount";  // int 2-10, default 5

__attribute__((unused)) static NSDictionary *ZJLoadPrefs(void) {
    // Flush this process's CFPreferences cache first, so a Darwin
    // change notification reload reads what the prefs bundle just
    // saved instead of a stale cached snapshot.
    CFPreferencesAppSynchronize((__bridge CFStringRef)kZJPrefsDomain);
    NSMutableDictionary *merged = [NSMutableDictionary dictionary];
    // Legacy direct-file values first (pre-CFPreferences builds),
    // CFPreferences values override them.
    NSDictionary *filePrefs =
        [NSDictionary dictionaryWithContentsOfFile:kZJPrefsPath];
    if ([filePrefs isKindOfClass:[NSDictionary class]]) {
        [merged addEntriesFromDictionary:filePrefs];
    }
    CFArrayRef keys = CFPreferencesCopyKeyList(
        (__bridge CFStringRef)kZJPrefsDomain,
        kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    if (keys) {
        CFDictionaryRef values = CFPreferencesCopyMultiple(
            keys, (__bridge CFStringRef)kZJPrefsDomain,
            kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
        if (values) {
            [merged addEntriesFromDictionary:(__bridge NSDictionary *)values];
            CFRelease(values);
        }
        CFRelease(keys);
    }
    return merged;
}

__attribute__((unused)) static void ZJSavePref(NSString *key, id value) {
    CFPreferencesSetAppValue((__bridge CFStringRef)key,
                             (__bridge CFPropertyListRef)value,
                             (__bridge CFStringRef)kZJPrefsDomain);
    CFPreferencesAppSynchronize((__bridge CFStringRef)kZJPrefsDomain);
    CFNotificationCenterPostNotification(
        CFNotificationCenterGetDarwinNotifyCenter(),
        (__bridge CFStringRef)kZJChangedNotification, NULL, NULL, YES);
}
