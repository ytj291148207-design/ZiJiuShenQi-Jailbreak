// ZiJiuShenQi (自救神器) — customizable hardware-key trigger for
// ElleKit Safe Mode. Default: hold Volume Up + Volume Down together
// for 5 seconds. Settings (system Settings > 自救神器): on/off,
// hold-combination (lock / volume up / volume down) + seconds, or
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
//     _handlePhysicalButtonEvent: phase as a second source. State
//     transitions are idempotent, so both sources firing for the same
//     press cannot double-count or restart the timer.
//
// Safe Mode entry uses ElleKit's own mechanism: create the sentinel
// file /var/mobile/.eksafemode, then exit SpringBoard. On restart the
// ElleKit injector sees the sentinel, skips tweak injection and loads
// only MobileSafety, which shows the Safe Mode alert. If the sentinel
// cannot be written, fall back to raise(SIGABRT), which MobileSafety's
// signal handler traps to enter Safe Mode itself.
//
// Anti-loop hardening (2026-12-28 device report: Exit Safe Mode kept
// returning to Safe Mode on RootHide). ElleKit's Exit action deletes
// the sentinel with try? (errors silently ignored) and exit(0)s; if
// that deletion misses (e.g. RootHide path hiding/translation makes
// MobileSafety delete a different path than the injector checks), or
// if key state is replayed/stuck across the respring, the user loops.
// Defences, all independent:
//   * 10 s startup grace: key-down events right after SpringBoard
//     load never start the countdown (covers the user still holding
//     the keys from the trigger, and ElleKit's own volume-up-at-launch
//     check window).
//   * Re-arm only after BOTH keys have been seen released.
//   * 180 s cooldown marker (/var/mobile/.zijiushenqi-cooldown)
//     written at trigger time; a fresh SpringBoard inside the
//     cooldown cannot trigger again.
//   * If the sentinel still exists when this tweak loads (it should
//     not be injected in Safe Mode at all), hooks are not installed
//     for that session, and a stale sentinel left by our own trigger
//     (>45 s old) is removed so the next respring is normal.
//   * Physical-button state only follows Began/Ended/Cancelled
//     phases, and a key "held" for >12 s is treated as stuck state
//     and cleared (a real both-keys hold triggers at 5 s).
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
static const long long kZJLockType = 104; // side/lock button (101=home)
static const NSTimeInterval kZJStartupGraceSeconds = 10.0;
static const NSTimeInterval kZJCooldownSeconds = 180.0;
static const NSTimeInterval kZJStuckKeySeconds = 12.0;
static const char *kZJSentinelPath = "/var/mobile/.eksafemode";
static const char *kZJCooldownPath = "/var/mobile/.zijiushenqi-cooldown";

static BOOL gUpHeld = NO;
static BOOL gDownHeld = NO;
static BOOL gLockHeld = NO;
// Live settings (defaults = hold vol+ & vol- for 5 s)
static BOOL gEnabled = YES;
static NSInteger gMode = 0; // 0=hold, 1=repeat
static BOOL gHoldLock = NO, gHoldUp = YES, gHoldDown = YES;
static NSTimeInterval gSeconds = 5.0;
static NSInteger gRepeatKey = 0; // 0=lock 1=up 2=down
static NSInteger gRepeatCount = 5;
static NSInteger gPressCount = 0;
static NSTimeInterval gPressWindowStart = 0;
static BOOL gTriggered = NO;
static BOOL gArmed = NO;
static NSTimeInterval gLoadTime = 0;
static NSTimeInterval gCooldownUntil = 0;
static NSUInteger gHoldGeneration = 0;
static NSUInteger gUpGeneration = 0;
static NSUInteger gDownGeneration = 0;
static NSUInteger gLockGeneration = 0;

static void ZJLoadSettings(void) {
    NSDictionary *p = ZJLoadPrefs();
    if (p[kZJEnabledKey]) gEnabled = [p[kZJEnabledKey] boolValue];
    if (p[kZJModeKey]) gMode = [p[kZJModeKey] integerValue] == 1 ? 1 : 0;
    if (p[kZJHoldLockKey]) gHoldLock = [p[kZJHoldLockKey] boolValue];
    if (p[kZJHoldUpKey]) gHoldUp = [p[kZJHoldUpKey] boolValue];
    if (p[kZJHoldDownKey]) gHoldDown = [p[kZJHoldDownKey] boolValue];
    if (!gHoldLock && !gHoldUp && !gHoldDown) { gHoldUp = YES; gHoldDown = YES; }
    if (p[kZJSecondsKey]) gSeconds = MIN(10.0, MAX(1.0, [p[kZJSecondsKey] doubleValue]));
    if (p[kZJRepeatKeyKey]) gRepeatKey = MIN(2, MAX(0, [p[kZJRepeatKeyKey] integerValue]));
    if (p[kZJRepeatCountKey]) gRepeatCount = MIN(10, MAX(2, [p[kZJRepeatCountKey] integerValue]));
    gPressCount = 0;
    NSLog(@"[ZiJiuShenQi] settings enabled=%d mode=%ld hold(lock=%d up=%d down=%d) seconds=%.1f repeat(key=%ld count=%ld)",
          gEnabled, (long)gMode, gHoldLock, gHoldUp, gHoldDown, gSeconds,
          (long)gRepeatKey, (long)gRepeatCount);
}

typedef void (*ZJVolumeButtonIMP)(id, SEL, long long, BOOL);
typedef BOOL (*ZJPhysicalButtonIMP)(id, SEL, id);
static ZJVolumeButtonIMP gOrigVolumeButton = NULL;
static ZJPhysicalButtonIMP gOrigPhysicalButton = NULL;

static NSTimeInterval ZJReadCooldownMarker(void) {
    int fd = open(kZJCooldownPath, O_RDONLY);
    if (fd < 0) return 0;
    char buf[64] = {0};
    ssize_t n = read(fd, buf, sizeof(buf) - 1);
    close(fd);
    if (n <= 0) return 0;
    return (NSTimeInterval)atoll(buf);
}

static void ZJWriteCooldownMarker(void) {
    int fd = open(kZJCooldownPath, O_CREAT | O_WRONLY | O_TRUNC, 0666);
    if (fd < 0) return;
    char buf[32];
    int len = snprintf(buf, sizeof(buf), "%lld\n", (long long)time(NULL));
    if (len > 0) {
        ssize_t written = write(fd, buf, (size_t)len);
        (void)written;
    }
    fchmod(fd, 0666);
    fsync(fd);
    close(fd);
}

static void ZJEnterSafeMode(void) {
    if (gTriggered) return;
    gTriggered = YES;
    NSLog(@"[ZiJiuShenQi] trigger fired (mode=%ld); entering Safe Mode", (long)gMode);

    // Cooldown first: even if everything after this goes wrong, the
    // next SpringBoard sessions cannot re-trigger for a while.
    ZJWriteCooldownMarker();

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

// Called after every key state change. The 5 s timer only runs while
// BOTH keys are held; releasing either key cancels it, and pressing
// the second key again restarts the full 5 s from that moment.
static void ZJMaybeArm(void) {
    if (gArmed || gTriggered) return;
    if (gUpHeld || gDownHeld || gLockHeld) return;
    if ([NSDate timeIntervalSinceReferenceDate] - gLoadTime <
        kZJStartupGraceSeconds) return;
    gArmed = YES;
    NSLog(@"[ZiJiuShenQi] armed (grace over, all keys released)");
}

static BOOL ZJHoldComboSatisfied(void) {
    if (gHoldLock && !gLockHeld) return NO;
    if (gHoldUp && !gUpHeld) return NO;
    if (gHoldDown && !gDownHeld) return NO;
    return YES;
}

static void ZJUpdateHoldState(void) {
    if (gTriggered) return;
    NSUInteger generation = ++gHoldGeneration;
    if (!gEnabled || gMode != 0 || !ZJHoldComboSatisfied()) {
        ZJMaybeArm();
        return;
    }
    if (!gArmed) {
        NSLog(@"[ZiJiuShenQi] combo held but not armed yet; ignoring");
        return;
    }
    if ([NSDate timeIntervalSinceReferenceDate] < gCooldownUntil) {
        NSLog(@"[ZiJiuShenQi] combo held inside cooldown; ignoring");
        return;
    }
    NSLog(@"[ZiJiuShenQi] combo held; %.1f s countdown started", gSeconds);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(gSeconds * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (generation != gHoldGeneration) return;
        if (!gEnabled || gMode != 0 || !ZJHoldComboSatisfied()) return;
        if ([NSDate timeIntervalSinceReferenceDate] < gCooldownUntil) return;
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
    if (!gEnabled || gMode != 1 || gTriggered || !gArmed) return;
    long long want = gRepeatKey == 0 ? kZJLockType
                   : gRepeatKey == 1 ? kZJVolumeUpType : kZJVolumeDownType;
    if (type != want) return;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (now < gCooldownUntil) return;
    if (gPressCount == 0 || now - gPressWindowStart > gSeconds) {
        gPressCount = 1;
        gPressWindowStart = now;
    } else {
        gPressCount++;
    }
    NSLog(@"[ZiJiuShenQi] repeat press %ld/%ld", (long)gPressCount, (long)gRepeatCount);
    if (gPressCount >= gRepeatCount) ZJEnterSafeMode();
}

// Idempotent transitions: repeat "down" events while a key is held and
// duplicate events from the second hook source are ignored. A key
// still marked held after kZJStuckKeySeconds is stuck state (missed
// release event), not a real hold: clear it so a later single-key
// press cannot combine with it into a phantom both-keys hold.
static void ZJKeyStateChanged(long long type, BOOL down) {
    BOOL *slot = NULL;
    NSUInteger *generationSlot = NULL;
    if (type == kZJVolumeUpType) {
        slot = &gUpHeld;
        generationSlot = &gUpGeneration;
    } else if (type == kZJVolumeDownType) {
        slot = &gDownHeld;
        generationSlot = &gDownGeneration;
    } else if (type == kZJLockType) {
        slot = &gLockHeld;
        generationSlot = &gLockGeneration;
    } else return;
    if (*slot == down) return;
    *slot = down;
    if (down) ZJNotePress(type);
    NSUInteger generation = ++(*generationSlot);
    if (down) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                     (int64_t)(kZJStuckKeySeconds * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            if (generation != *generationSlot) return;
            if (!*slot || gTriggered) return;
            NSLog(@"[ZiJiuShenQi] clearing stuck key state for type %lld", type);
            *slot = NO;
            ZJUpdateHoldState();
        });
    }
    ZJUpdateHoldState();
}

static void ZJVolumeButtonHook(id self, SEL _cmd, long long type, BOOL isDown) {
    if (gOrigVolumeButton) gOrigVolumeButton(self, _cmd, type, isDown);
    ZJKeyStateChanged(type, isDown);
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
                    pressType != kZJVolumeDownType &&
                    pressType != kZJLockType) continue;
                // Physical-button presses report force 0; phase carries
                // began/changed/stationary (0/1/2) vs ended/cancelled
                // (3/4). Only Began counts as down and only
                // Ended/Cancelled as up: Changed/Stationary repeats
                // must not resurrect a released key's held state.
                NSInteger phase = ((NSInteger (*)(id, SEL))objc_msgSend)(
                    press, sel_registerName("phase"));
                if (phase == 0) ZJKeyStateChanged(pressType, YES);
                else if (phase >= 3) ZJKeyStateChanged(pressType, NO);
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
        gLoadTime = [NSDate timeIntervalSinceReferenceDate];
        ZJLoadSettings();
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(), NULL,
            (CFNotificationCallback)ZJSettingsChanged,
            (__bridge CFStringRef)kZJChangedNotification, NULL,
            CFNotificationSuspensionBehaviorDeliverImmediately);

        NSTimeInterval lastTrigger = ZJReadCooldownMarker();
        NSTimeInterval nowEpoch = [[NSDate date] timeIntervalSince1970];
        if (lastTrigger > 0 && nowEpoch - lastTrigger < kZJCooldownSeconds) {
            gCooldownUntil = gLoadTime + (kZJCooldownSeconds -
                                          (nowEpoch - lastTrigger));
            NSLog(@"[ZiJiuShenQi] inside %.0f s cooldown from last trigger",
                  kZJCooldownSeconds);
        }

        if (access(kZJSentinelPath, F_OK) == 0) {
            // We should not be injected at all while the sentinel
            // exists. If we are running anyway (path mismatch between
            // injector and MobileSafety, stale sentinel Exit failed
            // to delete), stay inert this session so we cannot
            // re-trigger, and clear a stale sentinel from our own
            // trigger so the next respring comes up normal.
            NSLog(@"[ZiJiuShenQi] sentinel present at load; hooks not installed");
            if (lastTrigger > 0 && nowEpoch - lastTrigger > 45) {
                if (unlink(kZJSentinelPath) == 0) {
                    NSLog(@"[ZiJiuShenQi] removed stale sentinel from own trigger");
                } else {
                    NSLog(@"[ZiJiuShenQi] stale sentinel removal failed");
                }
            }
            return;
        }

        // Arm once the grace period ends if both keys are released;
        // if a key is still held then, ZJMaybeArm runs on its release.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                     (int64_t)(kZJStartupGraceSeconds * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            ZJMaybeArm();
        });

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
