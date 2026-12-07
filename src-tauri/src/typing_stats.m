#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#include <stdbool.h>
#include <stdint.h>
#include "typing_stats_core.h"

// Experimental, explicit session, TextEdit only. Never observe other applications,
// read an entire AXValue, install a keyboard hook, or write text to disk.
static const CFIndex TailLimit = 64;
static NSString *const TotalsKey = @"petChineseDailyTotalsV1";
static NSTimer *timer;
static AXUIElementRef previousElement;
static NSString *previousTail;
static CFIndex previousStart, previousCaret, previousLength;
static id activationObserver;

static void resetBaseline(void) {
    if (previousElement) CFRelease(previousElement);
    previousElement = NULL;
    previousTail = nil;
    previousStart = previousCaret = previousLength = 0;
}

static NSString *localDay(void) {
    NSCalendar *cal = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
    cal.timeZone = NSTimeZone.localTimeZone;
    NSDateComponents *d = [cal components:NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay
                                  fromDate:NSDate.date];
    return [NSString stringWithFormat:@"%04ld-%02ld-%02ld", (long)d.year, (long)d.month, (long)d.day];
}

static uint64_t todayCount(void) {
    NSDictionary *totals = [NSUserDefaults.standardUserDefaults dictionaryForKey:TotalsKey];
    id value = totals[localDay()];
    return [value isKindOfClass:NSNumber.class] ? [value unsignedLongLongValue] : 0;
}

static void addCount(uint64_t amount) {
    if (!amount) return;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSMutableDictionary *totals = [[defaults dictionaryForKey:TotalsKey] mutableCopy] ?: [NSMutableDictionary dictionary];
    NSString *day = localDay();
    id value = totals[day];
    uint64_t old = [value isKindOfClass:NSNumber.class] ? [value unsignedLongLongValue] : 0;
    totals[day] = @(amount > UINT64_MAX - old ? UINT64_MAX : old + amount);
    [defaults setObject:totals forKey:TotalsKey];
}

// Copy only metadata or a bounded range, never the whole document's value.
static CFTypeRef copyAttr(AXUIElementRef element, CFStringRef attribute) {
    CFTypeRef value = NULL;
    if (AXUIElementCopyAttributeValue(element, attribute, &value) != kAXErrorSuccess) {
        if (value) CFRelease(value);
        return NULL;
    }
    return value;
}

static bool getPosition(AXUIElementRef element, CFIndex *length, CFRange *selection) {
    CFTypeRef count = copyAttr(element, kAXNumberOfCharactersAttribute);
    CFTypeRef range = copyAttr(element, kAXSelectedTextRangeAttribute);
    bool valid = count && CFGetTypeID(count) == CFNumberGetTypeID() &&
        range && CFGetTypeID(range) == AXValueGetTypeID() &&
        AXValueGetType((AXValueRef)range) == kAXValueCFRangeType &&
        CFNumberGetValue((CFNumberRef)count, kCFNumberCFIndexType, length) &&
        AXValueGetValue((AXValueRef)range, kAXValueCFRangeType, selection);
    if (count) CFRelease(count);
    if (range) CFRelease(range);
    return valid && *length >= 0 && selection->location >= 0 &&
        selection->length == 0 && selection->location <= *length;
}

static NSString *readTail(AXUIElementRef element, CFIndex start, CFIndex caret) {
    if (start == caret) return @"";
    CFRange range = CFRangeMake(start, caret - start);
    AXValueRef parameter = AXValueCreate(kAXValueCFRangeType, &range);
    if (!parameter) return nil;
    CFTypeRef result = NULL;
    AXError status = AXUIElementCopyParameterizedAttributeValue(
        element, kAXStringForRangeParameterizedAttribute, parameter, &result);
    CFRelease(parameter);
    if (status != kAXErrorSuccess || !result || CFGetTypeID(result) != CFStringGetTypeID()) {
        if (result) CFRelease(result);
        return nil;
    }
    NSString *tail = CFBridgingRelease(result);
    // Some applications use a different indexing convention. Fail closed.
    return tail.length == (NSUInteger)range.length ? tail : nil;
}

static void sample(void) {
    if (!timer || !AXIsProcessTrusted()) { resetBaseline(); return; }
    NSRunningApplication *front = NSWorkspace.sharedWorkspace.frontmostApplication;
    if (![front.bundleIdentifier isEqualToString:@"com.apple.TextEdit"]) {
        resetBaseline();
        return;
    }
    pid_t pid = front.processIdentifier;
    if (pid <= 0) { resetBaseline(); return; }
    AXUIElementRef app = AXUIElementCreateApplication(pid);
    if (!app) { resetBaseline(); return; }
    AXUIElementSetMessagingTimeout(app, 0.05f);
    CFTypeRef focus = copyAttr(app, kAXFocusedUIElementAttribute);
    CFRelease(app);
    if (!focus || CFGetTypeID(focus) != AXUIElementGetTypeID()) {
        if (focus) CFRelease(focus);
        resetBaseline();
        return;
    }
    AXUIElementRef element = (AXUIElementRef)focus;
    AXUIElementSetMessagingTimeout(element, 0.05f);
    CFTypeRef role = copyAttr(element, kAXRoleAttribute);
    CFTypeRef subrole = copyAttr(element, kAXSubroleAttribute);
    bool allowed = role && CFEqual(role, kAXTextAreaRole) &&
        (!subrole || !CFEqual(subrole, kAXSecureTextFieldSubrole));
    if (role) CFRelease(role);
    if (subrole) CFRelease(subrole);
    CFIndex length = 0;
    CFRange selection;
    if (!allowed || !getPosition(element, &length, &selection)) {
        CFRelease(element);
        resetBaseline();
        return;
    }
    CFIndex caret = selection.location;
    CFIndex start = MAX(0, caret - TailLimit);
    NSString *tail = readTail(element, start, caret);
    CFIndex checkLength = 0;
    CFRange checkSelection;
    if (!tail || !getPosition(element, &checkLength, &checkSelection) ||
        checkLength != length || checkSelection.location != caret ||
        NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier != pid) {
        CFRelease(element);
        resetBaseline();
        return;
    }

    if (previousElement && CFEqual(previousElement, element) &&
        length - previousLength == caret - previousCaret) {
        CFIndex anchor = MAX(previousStart, start);
        if (anchor <= previousCaret && anchor <= caret) {
            NSUInteger oldN = (NSUInteger)(previousCaret - anchor);
            NSUInteger newN = (NSUInteger)(caret - anchor);
            uint16_t oldText[64] = {0}, newText[64] = {0};
            [previousTail getCharacters:oldText range:NSMakeRange((NSUInteger)(anchor - previousStart), oldN)];
            [tail getCharacters:newText range:NSMakeRange((NSUInteger)(anchor - start), newN)];
            addCount(pet_count_change(oldText, oldN, newText, newN));
        }
    }
    resetBaseline();
    previousElement = element; // transfer ownership until next sample or pause
    previousTail = tail; // <=64 UTF-16 units, volatile, cleared on focus/app change or stop
    previousStart = start;
    previousCaret = caret;
    previousLength = length;
}

static void onMain(dispatch_block_t block) {
    if (NSThread.isMainThread) block();
    else dispatch_sync(dispatch_get_main_queue(), block);
}

void pet_typing_stats_set_enabled(bool enabled) {
    onMain(^{
        if (!enabled) {
            [timer invalidate];
            timer = nil;
            if (activationObserver) {
                [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:activationObserver];
                activationObserver = nil;
            }
            resetBaseline();
            return;
        }
        if (timer) return;
        NSDictionary *options = @{(__bridge NSString *)kAXTrustedCheckOptionPrompt: @YES};
        AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)options);
        activationObserver = [NSWorkspace.sharedWorkspace.notificationCenter
            addObserverForName:NSWorkspaceDidActivateApplicationNotification object:nil
            queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
                (void)note;
                resetBaseline();
            }];
        timer = [NSTimer timerWithTimeInterval:0.35 repeats:YES block:^(NSTimer *t) {
            (void)t;
            @autoreleasepool { sample(); }
        }];
        [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
    });
}

// bit 0: session enabled; bit 1: accessibility permission granted.
uint8_t pet_typing_stats_snapshot(uint64_t *count) {
    __block uint8_t flags = 0;
    onMain(^{
        *count = todayCount();
        flags = (timer ? 1 : 0) | (AXIsProcessTrusted() ? 2 : 0);
    });
    return flags;
}
