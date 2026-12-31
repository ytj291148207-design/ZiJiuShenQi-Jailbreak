// ZiJiuShenQi (自救神器) — customizable hardware-key trigger for
// ElleKit Safe Mode. Default: hold Volume Up + Volume Down together
// for 5 seconds. Settings (system Settings > 自救神器): on/off,
// hold-combination (volume up / volume down) + seconds, or
// repeat-press one key N times within the seconds window.
//
// Derived from the user-supplied 音量键安全模式 1.5.0 source (see
// original/), with the trigger logic rewritten to the actual spec:
//   * original: Volume Up only, ~3 s, detected via press.force
//     (physical-button presses report force 0, so that path likely
//     never fired — see ScrollshotCC ScrollshotURL.m device notes);
//   * this build: BOTH volume keys held together for 5.0 s, detected
//     via SBVolumeControl handleVolumeButtonWithType:down: (primary,
//     same hook ScrollshotCC uses on device) plus SpringBoard
//     _handlePhysicalButtonEvent: phase as a second source. Each
//     source owns its held slot and only a combined up->down
//     transition counts as a fresh press, so the sources toggling
//     out of lockstep cannot double-count or restart the timer.
//
// Safe Mode entry uses ElleKit's own mechanism: create the sentinel
// file /var/mobile/.eksafemode, then exit SpringBoard. On restart the
// ElleKit injector sees the sentinel, skips tweak injection and loads
// only MobileSafety, which shows the Safe Mode alert. If the sentinel
// cannot be written, fall back to raise(SIGABRT), which MobileSafety's
// signal handler traps to enter Safe Mode itself.
//
// No cooldown, no startup grace, no arm gate (removed 2027-01-01:
// device report "不要冷却，现在一个都触发不了" — the 180 s cooldown
// marker, the 10 s grace/arm gate and the sentinel-present hook
// block stacked into sessions where nothing could trigger).
// Re-trigger protection that remains is structural only:
//   * per-session latch: one trigger per SpringBoard session;
//   * key state starts released in a fresh session, so keys still
//     physically held across the respring produce no new key-down
//     event and cannot re-trigger until released and pressed again;
//   * a stale sentinel found at load is unlinked and hooks are
//     installed anyway (being injected at all means this is not a
//     Safe Mode session, so the sentinel can only be stale);
//   * the old cooldown marker file is deleted at load.
// Physical-button state only follows Began/Ended/Cancelled phases,
// and a key "held" for >12 s is treated as stuck state and cleared
// (a real both-keys hold triggers at 5 s).
//
// Normal volume behaviour is untouched: every event is always passed
// to the original implementation.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dispatch/dispatch.h>
#import <signal.h>
#import <stdio.h>
#import <stdlib.h>
#import <unistd.h>
#import <fcntl.h>
#import <string.h>
#import <time.h>
#import <sys/stat.h>
#import "ZJConfig.h"

// Private UIPress types used by SpringBoard physical-button events
// (same values ScrollshotCC uses on device).
static const long long kZJVolumeUpType = 102;
static const long long kZJVolumeDownType = 103;
static const NSTimeInterval kZJStuckKeySeconds = 12.0;
static const char *kZJSentinelPath = "/var/mobile/.eksafemode";
static const char *kZJLegacyCooldownPath = "/var/mobile/.zijiushenqi-cooldown";

// Per-source held state: the two hook sources do not toggle in
// lockstep (one can report up/down again while the other still
// reports the same physical press held). A key counts as held
// while EITHER source says so, and only a combined up->down
// transition is a fresh press. With one shared slot, a source
// toggling mid-press flipped the slot and the next down from the
// other source counted the same physical press again — device
// report: repeat set to 5, triggered at 3-4 presses.
static BOOL gUpHeldVolume = NO, gUpHeldPhysical = NO;
static BOOL gDownHeldVolume = NO, gDownHeldPhysical = NO;
static BOOL ZJUpHeld(void) { return gUpHeldVolume || gUpHeldPhysical; }
static BOOL ZJDownHeld(void) { return gDownHeldVolume || gDownHeldPhysical; }
// Live settings (defaults = hold vol+ & vol- for 5 s)
static BOOL gEnabled = YES;
static NSInteger gMode = 0; // 0=hold, 1=repeat
static BOOL gHoldUp = YES, gHoldDown = YES;
static NSTimeInterval gSeconds = 5.0;
static NSInteger gRepeatKey = 1; // 1=up 2=down (legacy 0=lock -> up)
static NSInteger gRepeatCount = 5;
static NSInteger gPressCount = 0;
static NSTimeInterval gPressWindowStart = 0;
static NSTimeInterval gLastCountedPress = 0;
static NSTimeInterval gLastRepeatKeyRelease = 0;
static BOOL gTriggered = NO;
static NSUInteger gHoldGeneration = 0;
static NSUInteger gUpGeneration = 0;
static NSUInteger gDownGeneration = 0;

static void ZJLoadSettings(void) {
    // Reset to defaults first: with no readable preferences the
    // baseline (enabled, hold vol+ & vol- for 5 s) always applies,
    // and a key deleted from prefs cannot leave a stale in-memory
    // value behind. Only NSNumber values are accepted.
    gEnabled = YES;
    gMode = 0;
    gHoldUp = YES;
    gHoldDown = YES;
    gSeconds = 5.0;
    gRepeatKey = 1;
    gRepeatCount = 5;
    NSDictionary *p = ZJLoadPrefs();
    if ([p[kZJEnabledKey] isKindOfClass:[NSNumber class]])
        gEnabled = [p[kZJEnabledKey] boolValue];
    if ([p[kZJModeKey] isKindOfClass:[NSNumber class]])
        gMode = [p[kZJModeKey] integerValue] == 1 ? 1 : 0;
    if ([p[kZJHoldUpKey] isKindOfClass:[NSNumber class]])
        gHoldUp = [p[kZJHoldUpKey] boolValue];
    if ([p[kZJHoldDownKey] isKindOfClass:[NSNumber class]])
        gHoldDown = [p[kZJHoldDownKey] boolValue];
    if (!gHoldUp && !gHoldDown) { gHoldUp = YES; gHoldDown = YES; }
    if ([p[kZJSecondsKey] isKindOfClass:[NSNumber class]])
        gSeconds = MIN(10.0, MAX(1.0, [p[kZJSecondsKey] doubleValue]));
    if ([p[kZJRepeatKeyKey] isKindOfClass:[NSNumber class]]) {
        // Legacy 0 was the removed lock key; migrate it to volume up.
        gRepeatKey = [p[kZJRepeatKeyKey] integerValue] == 2 ? 2 : 1;
    }
    if ([p[kZJRepeatCountKey] isKindOfClass:[NSNumber class]])
        gRepeatCount = MIN(10, MAX(2, [p[kZJRepeatCountKey] integerValue]));
    gPressCount = 0;
    gPressWindowStart = 0;
    gLastCountedPress = 0;
    gLastRepeatKeyRelease = 0;
    NSLog(@"[ZiJiuShenQi] settings enabled=%d mode=%ld hold(up=%d down=%d) seconds=%.1f repeat(key=%ld count=%ld)",
          gEnabled, (long)gMode, gHoldUp, gHoldDown, gSeconds,
          (long)gRepeatKey, (long)gRepeatCount);
}

typedef void (*ZJVolumeButtonIMP)(id, SEL, long long, BOOL);
typedef BOOL (*ZJPhysicalButtonIMP)(id, SEL, id);
static ZJVolumeButtonIMP gOrigVolumeButton = NULL;
static ZJPhysicalButtonIMP gOrigPhysicalButton = NULL;

static void ZJEnterSafeMode(void) {
    if (gTriggered) return;
    gTriggered = YES;
    NSLog(@"[ZiJiuShenQi] trigger fired (mode=%ld); entering Safe Mode", (long)gMode);

    int fd = open(kZJSentinelPath, O_CREAT | O_WRONLY | O_TRUNC, 0666);
    if (fd >= 0) {
        // Same content shape ElleKit's own enterSafeMode writes.
        char buf[96];
        int len = snprintf(buf, sizeof(buf),
                           "[%lld] ZiJiuShenQi trigger",
                           (long long)time(NULL));
        if (len > 0) {
            ssize_t written = write(fd, buf, (size_t)len);
            (void)written;
        }
        fchmod(fd, 0666);
        fsync(fd);
        close(fd);
        NSLog(@"[ZiJiuShenQi] sentinel written; restarting SpringBoard into Safe Mode");
        exit(0);
    }

    NSLog(@"[ZiJiuShenQi] sentinel write failed; falling back to SIGABRT");
    raise(SIGABRT);
    abort();
}

static BOOL ZJHoldComboSatisfied(void) {
    if (gHoldUp && !ZJUpHeld()) return NO;
    if (gHoldDown && !ZJDownHeld()) return NO;
    return YES;
}

// Called after every key state change. The countdown only runs
// while the selected combination is held; releasing any selected
// key cancels it, pressing it again restarts the full duration.
static void ZJUpdateHoldState(void) {
    if (gTriggered) return;
    NSUInteger generation = ++gHoldGeneration;
    if (!gEnabled || gMode != 0 || !ZJHoldComboSatisfied()) return;
    NSLog(@"[ZiJiuShenQi] combo held; %.1f s countdown started", gSeconds);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(gSeconds * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (generation != gHoldGeneration) return;
        if (!gEnabled || gMode != 0 || !ZJHoldComboSatisfied()) return;
        ZJEnterSafeMode();
    });
}

static void ZJSettingsChanged(void) {
    ZJLoadSettings();
    ZJUpdateHoldState();
}

// Repeat mode: count fresh presses of the chosen key; reaching the
// count inside the seconds window triggers. Window expiry resets.
static void ZJNotePress(long long type) {
    if (!gEnabled || gMode != 1 || gTriggered) return;
    long long want = gRepeatKey == 2 ? kZJVolumeDownType : kZJVolumeUpType;
    if (type != want) return;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    // One physical press can still surface as two combined
    // up->down transitions when the sources are out of step: one
    // source reports the release before the other source's late
    // down arrives, so the combined state drops and rises again
    // for the same press (device report 2027-01-01: set to 5,
    // triggered at 4 — the old 120 ms guard was too short to
    // absorb the late event). Two guards, sized to a deliberate
    // repeat rhythm of 2-3 presses/s (333 ms+ apart):
    //   * counted presses are at least 280 ms apart;
    //   * between counted presses the key must have been
    //     combined-released for at least 90 ms (a late duplicate
    //     down lands right after the early release, and volume
    //     auto-repeat toggles have near-zero release dwell).
    if (now - gLastCountedPress < 0.28) return;
    if (gPressCount > 0 && now - gPressWindowStart <= gSeconds &&
        gLastRepeatKeyRelease > 0 &&
        now - gLastRepeatKeyRelease < 0.09) return;
    gLastCountedPress = now;
    if (gPressCount == 0 || now - gPressWindowStart > gSeconds) {
        gPressCount = 1;
        gPressWindowStart = now;
    } else {
        gPressCount++;
    }
    NSLog(@"[ZiJiuShenQi] repeat press %ld/%ld", (long)gPressCount, (long)gRepeatCount);
    if (gPressCount >= gRepeatCount) ZJEnterSafeMode();
}

// Per-source transitions, combined verdict: each hook source owns
// its slot; a key is held while either source says so. Only a
// combined up->down transition is a fresh press (counted once),
// and only a combined down->up ends a hold. A source toggling
// up/down mid-press while the other still reports held therefore
// cannot recount the same physical press or restart the hold
// countdown. A key still combined-held after kZJStuckKeySeconds
// is stuck state (missed release events): clear both slots so a
// later single-key press cannot combine into a phantom hold.
typedef enum { ZJSourceVolume, ZJSourcePhysical } ZJKeySource;
static void ZJKeyStateChanged(long long type, BOOL down, ZJKeySource source) {
    BOOL *volumeSlot = NULL, *physicalSlot = NULL;
    NSUInteger *generationSlot = NULL;
    if (type == kZJVolumeUpType) {
        volumeSlot = &gUpHeldVolume;
        physicalSlot = &gUpHeldPhysical;
        generationSlot = &gUpGeneration;
    } else if (type == kZJVolumeDownType) {
        volumeSlot = &gDownHeldVolume;
        physicalSlot = &gDownHeldPhysical;
        generationSlot = &gDownGeneration;
    } else return;
    BOOL combinedBefore = *volumeSlot || *physicalSlot;
    if (source == ZJSourceVolume) *volumeSlot = down;
    else *physicalSlot = down;
    BOOL combinedAfter = *volumeSlot || *physicalSlot;
    if (combinedBefore == combinedAfter) return;
    if (combinedAfter) {
        ZJNotePress(type);
    } else {
        long long want = gRepeatKey == 2 ? kZJVolumeDownType
                                         : kZJVolumeUpType;
        if (type == want)
            gLastRepeatKeyRelease =
                [NSDate timeIntervalSinceReferenceDate];
    }
    NSUInteger generation = ++(*generationSlot);
    if (combinedAfter) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                     (int64_t)(kZJStuckKeySeconds * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            if (generation != *generationSlot) return;
            if (!(*volumeSlot || *physicalSlot) || gTriggered) return;
            NSLog(@"[ZiJiuShenQi] clearing stuck key state for type %lld", type);
            *volumeSlot = NO;
            *physicalSlot = NO;
            ZJUpdateHoldState();
        });
    }
    ZJUpdateHoldState();
}

static void ZJVolumeButtonHook(id self, SEL _cmd, long long type, BOOL isDown) {
    if (gOrigVolumeButton) gOrigVolumeButton(self, _cmd, type, isDown);
    ZJKeyStateChanged(type, isDown, ZJSourceVolume);
}

static BOOL ZJPhysicalButtonHook(id self, SEL _cmd, id event) {
    @try {
        if ([event respondsToSelector:@selector(allPresses)]) {
            NSSet *presses = ((NSSet *(*)(id, SEL))objc_msgSend)(
                event, sel_registerName("allPresses"));
            for (id press in presses) {
                NSInteger pressType = ((NSInteger (*)(id, SEL))objc_msgSend)(
                    press, sel_registerName("type"));
                if (pressType != kZJVolumeUpType &&
                    pressType != kZJVolumeDownType) continue;
                // Physical-button presses report force 0; phase carries
                // began/changed/stationary (0/1/2) vs ended/cancelled
                // (3/4). Only Began counts as down and only
                // Ended/Cancelled as up: Changed/Stationary repeats
                // must not resurrect a released key's held state.
                NSInteger phase = ((NSInteger (*)(id, SEL))objc_msgSend)(
                    press, sel_registerName("phase"));
                if (phase == 0) ZJKeyStateChanged(pressType, YES, ZJSourcePhysical);
                else if (phase >= 3) ZJKeyStateChanged(pressType, NO, ZJSourcePhysical);
            }
        }
    } @catch (__unused NSException *e) {}
    if (gOrigPhysicalButton) return gOrigPhysicalButton(self, _cmd, event);
    return NO;
}

static BOOL ZJInstallHooks(void) {
    BOOL installed = NO;

    Class volumeClass = objc_getClass("SBVolumeControl");
    if (volumeClass) {
        Method method = class_getInstanceMethod(
            volumeClass, sel_registerName("handleVolumeButtonWithType:down:"));
        if (method && !gOrigVolumeButton) {
            gOrigVolumeButton = (ZJVolumeButtonIMP)method_getImplementation(method);
            method_setImplementation(method, (IMP)ZJVolumeButtonHook);
            installed = YES;
            NSLog(@"[ZiJiuShenQi] SBVolumeControl hook installed");
        }
    }

    Class sbClass = objc_getClass("SpringBoard");
    if (sbClass) {
        Method method = class_getInstanceMethod(
            sbClass, sel_registerName("_handlePhysicalButtonEvent:"));
        if (method && !gOrigPhysicalButton) {
            gOrigPhysicalButton = (ZJPhysicalButtonIMP)method_getImplementation(method);
            method_setImplementation(method, (IMP)ZJPhysicalButtonHook);
            installed = YES;
            NSLog(@"[ZiJiuShenQi] physical button hook installed");
        }
    }

    return installed;
}

__attribute__((constructor))
static void ZiJiuShenQiInit(void) {
    @autoreleasepool {
        if (![[NSProcessInfo processInfo].processName
                isEqualToString:@"SpringBoard"]) return;
        ZJLoadSettings();
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(), NULL,
            (CFNotificationCallback)ZJSettingsChanged,
            (__bridge CFStringRef)kZJChangedNotification, NULL,
            CFNotificationSuspensionBehaviorDeliverImmediately);

        // Legacy cooldown marker: feature removed, delete the file
        // so nothing from older builds lingers.
        unlink(kZJLegacyCooldownPath);
        // Stale sentinel: being injected at all means this is not a
        // Safe Mode session, so a sentinel found now can only be a
        // leftover Exit Safe Mode failed to delete. Remove it and
        // install hooks regardless — the old build stayed inert for
        // the whole session here, which read as "nothing triggers".
        if (access(kZJSentinelPath, F_OK) == 0) {
            NSLog(@"[ZiJiuShenQi] stale sentinel at load; removing it");
            unlink(kZJSentinelPath);
        }

        if (ZJInstallHooks()) return;
        // Classes may not be registered yet at injection time; retry a
        // few times before giving up (trigger stays disabled rather
        // than crashing SpringBoard).
        NSLog(@"[ZiJiuShenQi] hooks not ready at load; scheduling retries");
        for (int i = 1; i <= 3; i++) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                         (int64_t)i * 2 * NSEC_PER_SEC),
                           dispatch_get_main_queue(), ^{
                if (!gOrigVolumeButton && !gOrigPhysicalButton) {
                    if (!ZJInstallHooks()) {
                        NSLog(@"[ZiJiuShenQi] hook retry %d failed", i);
                    }
                }
            });
        }
    }
}
