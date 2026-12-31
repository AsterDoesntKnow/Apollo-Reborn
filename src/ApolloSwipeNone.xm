// "None" for swipe actions (Settings → Gestures).
//
// Each swipe picker gets a "None" row. Apollo's SlideGestureAction enum has no
// such case, so the choice is kept in our own defaults key and Apollo's saved
// actions are left alone: picking a real action again, or running without the
// tweak, behaves as before.
//
// How each case behaves, per side:
//   short None: the long action slides in unfilled and activates at the long
//               point.
//   long None:  the short action stays however far the row is dragged.
//   both None:  the row doesn't slide that way.
// A None slot never ticks or does anything on release.

#import <UIKit/UIKit.h>
#import <objc/runtime.h>

#import "ApolloActionMenu.h"
#import "ApolloCommon.h"
#import "ApolloSwiftRuntime.h"
#import "UserDefaultConstants.h"

// SlideGesturePoint is firstLeft, secondLeft, firstRight, secondRight, the same
// order as the rows in each settings section. 4 is Optional.none.
static const uint8_t kSwipePointNone = 4;
// Sections 0...4 of the Gestures screen, in SlideGestureArea order.
static const NSInteger kSwipeAreaCount = 5;
// A finger distance past the short point (68pt) and short of the nearest long
// point (141pt): Apollo's 58 and 120, over the 0.85 it scales the drag by.
static const CGFloat kSwipeShortOnlyDrag = 110.0;
// Just short of the short point, where Apollo draws an action not yet active.
static const CGFloat kSwipePreviewDrag = 67.0;

static ptrdiff_t sAreaOffset = -1;
static ptrdiff_t sPointOffset = -1;
static NSString *sPendingSlot;            // the row whose picker is opening
static __weak UITableView *sGesturesTable;
static BOOL sPendingRestore;
// Set while Apollo handles a pan: the builder's area and activated point.
static NSInteger sPanArea;
static uint8_t *sPanPoint;
// The side's short point while its long action is drawn in its place.
static NSInteger sPreviewPoint = -1;
static char kSwipeSlotKey;                // on the picker's ActionController

static NSString *SwipeSlot(NSInteger area, NSInteger point) {
    return [NSString stringWithFormat:@"%ld:%ld", (long)area, (long)point];
}

static BOOL SwipeSlotIsNone(NSString *slot) {
    return [[NSUserDefaults.standardUserDefaults arrayForKey:UDKeyDisabledSwipeSlots] containsObject:slot];
}

static void SwipeSlotSetNone(NSString *slot, BOOL none) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSMutableArray *slots = [[defaults arrayForKey:UDKeyDisabledSwipeSlots] mutableCopy] ?: [NSMutableArray array];
    [slots removeObject:slot];
    if (none) [slots addObject:slot];
    [defaults setObject:slots forKey:UDKeyDisabledSwipeSlots];
    ApolloLog(@"[SwipeNone] slot %@ none=%d", slot, none);
    dispatch_async(dispatch_get_main_queue(), ^{ [sGesturesTable reloadData]; });
}

// The finger distance at which Apollo activates a long swipe.
static CGFloat SwipeLongDrag(UIView *row) {
    BOOL later = [[NSUserDefaults.standardUserDefaults stringForKey:@"LongSwipeGestureTriggerPoint"] isEqualToString:@"later"];
    return (later ? MIN(row.bounds.size.width, 400.0) * 0.47 : 120.0) / 0.85;
}

// Apollo's actions for an area, or its defaults if they were never changed.
static NSArray<NSString *> *SwipeActions(NSArray<NSString *> *stored, NSInteger area) {
    if (stored.count == 4) return stored;
    NSArray<NSArray<NSString *> *> *defaults = @[
        @[ @"upvote", @"downvote", @"reply", @"save" ],
        @[ @"upvote", @"downvote", @"collapse-root", @"reply" ],
        @[ @"upvote", @"downvote", @"toggle-read", @"reply" ],
        @[ @"upvote", @"downvote", @"reply", @"save" ],
        @[ @"upvote", @"downvote", @"save", @"reply" ],
    ];
    return defaults[area];
}

%group SwipeNoneGesture
%hook _TtC6Apollo19SlideGestureBuilder
- (void)slidingViewPannedWithGestureRecognizer:(UIPanGestureRecognizer *)gesture {
    uint8_t *base = (uint8_t *)(__bridge void *)self;
    NSInteger area = base[sAreaOffset];
    uint8_t *point = base + sPointOffset;
    UIGestureRecognizerState state = gesture.state;
    NSInteger sideStart = 0;
    CGPoint translation = CGPointZero;
    CGFloat shownDrag = 0; // the x distance Apollo sees, when it differs
    BOOL preview = NO;     // short None: the long action, not yet active

    if (state == UIGestureRecognizerStateChanged) {
        translation = [gesture translationInView:gesture.view];
        sideStart = translation.x > 0 ? 0 : 2;
        BOOL shortNone = SwipeSlotIsNone(SwipeSlot(area, sideStart));
        BOOL longNone = SwipeSlotIsNone(SwipeSlot(area, sideStart + 1));
        if (shortNone && longNone) {
            [gesture setTranslation:CGPointMake(0, translation.y) inView:gesture.view];
        } else if (longNone && fabs(translation.x) > kSwipeShortOnlyDrag) {
            // Apollo never learns the long point was reached, so there is no
            // tick or change and releasing runs the short action.
            shownDrag = copysign(kSwipeShortOnlyDrag, translation.x);
            [gesture setTranslation:CGPointMake(shownDrag, translation.y) inView:gesture.view];
        } else if (shortNone && fabs(translation.x) < SwipeLongDrag(ApolloReadSwiftWeakObjectIvar(self, "slidingView"))) {
            preview = YES;
            if (fabs(translation.x) > kSwipePreviewDrag) {
                shownDrag = copysign(kSwipePreviewDrag, translation.x);
                [gesture setTranslation:CGPointMake(shownDrag, translation.y) inView:gesture.view];
            }
        }
    } else if ((state == UIGestureRecognizerStateEnded || state == UIGestureRecognizerStateCancelled)
               && *point < kSwipePointNone && SwipeSlotIsNone(SwipeSlot(area, *point))) {
        // Apollo reads this on release; clearing it is a release short of the
        // first threshold.
        ApolloLog(@"[SwipeNone] released on None slot %@", SwipeSlot(area, *point));
        *point = kSwipePointNone;
    }

    sPanArea = area;
    sPanPoint = point;
    sPreviewPoint = preview ? sideStart : -1;
    %orig(gesture);
    sPanPoint = NULL;
    sPreviewPoint = -1;

    if (state == UIGestureRecognizerStateChanged) {
        if (shownDrag != 0) {
            // The row still follows the finger. Apollo leaves x at 0 when
            // swipes that way are off, and scaling 0 keeps it there.
            UIView *row = ApolloReadSwiftWeakObjectIvar(self, "slidingView");
            CGRect frame = row.frame;
            frame.origin.x *= translation.x / shownDrag;
            row.frame = frame;
            [gesture setTranslation:translation inView:gesture.view];
        }
        // Before the first threshold Apollo previews the side's first action.
        NSInteger shown = *point < kSwipePointNone ? *point : preview ? sideStart + 1 : sideStart;
        BOOL none = SwipeSlotIsNone(SwipeSlot(area, shown));
        ((UIView *)ApolloObjectIvar(self, "gestureDisplayView")).hidden = none;
        ((UIView *)ApolloObjectIvar(self, "gestureDisplayIcon")).hidden = none;
    }
}
%end

// Apollo draws the side's short action until a point is reached, so hand it the
// long one there when the short one is None.
//
// It records the point it just reached, then reads its Haptic Feedback
// setting to decide whether to tick, so answering NO mutes None slots only.
%hook NSUserDefaults
- (NSArray<NSString *> *)stringArrayForKey:(NSString *)key {
    if (sPreviewPoint >= 0 && NSThread.isMainThread && sPanArea < kSwipeAreaCount) {
        NSArray<NSString *> *keys = @[ @"PostsSlideGestures", @"CommentsSlideGestures", @"InboxCommentsSlideGestures",
                                       @"ProfilePostsSlideGestures", @"ProfileCommentsSlideGestures" ];
        if ([key isEqualToString:keys[sPanArea]]) {
            NSMutableArray<NSString *> *actions = [SwipeActions(%orig, sPanArea) mutableCopy];
            actions[sPreviewPoint] = actions[sPreviewPoint + 1];
            return actions;
        }
    }
    return %orig;
}

- (BOOL)boolForKey:(NSString *)key {
    uint8_t *point = sPanPoint;
    if (point && NSThread.isMainThread && *point < kSwipePointNone && [key isEqualToString:@"HapticFeedback"]
        && SwipeSlotIsNone(SwipeSlot(sPanArea, *point))) return NO;
    return %orig;
}

// Confirming Restore Default Swipe Actions rewrites every area's actions, so
// clear every None along with it.
- (void)setObject:(id)value forKey:(NSString *)key {
    if (sPendingRestore && [key isEqualToString:@"PostsSlideGestures"]) {
        sPendingRestore = NO;
        [self removeObjectForKey:UDKeyDisabledSwipeSlots];
        dispatch_async(dispatch_get_main_queue(), ^{ [sGesturesTable reloadData]; });
    }
    %orig;
}
%end
%end

%group SwipeNoneSettings
%hook _TtC6Apollo30SettingsGesturesViewController
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = %orig;
    sGesturesTable = tableView;
    if (indexPath.section < kSwipeAreaCount && SwipeSlotIsNone(SwipeSlot(indexPath.section, indexPath.row))) {
        cell.detailTextLabel.text = @"None";
    }
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    BOOL swipeRow = indexPath.section < kSwipeAreaCount;
    sPendingSlot = swipeRow ? SwipeSlot(indexPath.section, indexPath.row) : nil;
    // Restore Default Swipe Actions is the last row of the section after them.
    sPendingRestore = indexPath.section == kSwipeAreaCount
        && indexPath.row == [tableView numberOfRowsInSection:indexPath.section] - 1;
    %orig;
}
%end
%end

%ctor {
    Class builder = objc_getClass("_TtC6Apollo19SlideGestureBuilder");
    if (builder) {
        sAreaOffset = ApolloIvarOffset(builder, "area");
        sPointOffset = ApolloIvarOffset(builder, "activatedSlideGesturePoint");
    }
    // Without both, don't offer a setting that couldn't be honored.
    if (sAreaOffset < 0 || sPointOffset < 0) return;
    %init(SwipeNoneGesture);
    %init(SwipeNoneSettings);

    ApolloActionMenuSpec *spec = [ApolloActionMenuSpec new];
    spec.identifier = @"swipe-none";
    spec.matches = ^BOOL(id controller, __unused NSString *menuTitle) {
        if (!sPendingSlot) return NO;
        objc_setAssociatedObject(controller, &kSwipeSlotKey, sPendingSlot, OBJC_ASSOCIATION_COPY_NONATOMIC);
        sPendingSlot = nil;
        return YES;
    };
    spec.title = ^NSString *(__unused id controller, __unused UITableViewCell *donor) { return @"None"; };
    spec.image = ^UIImage *(__unused id controller, __unused UITableViewCell *donor) {
        return [UIImage imageNamed:@"option-block"]; // Apollo's own art, so it is sized like the other rows
    };
    spec.legacyDismissesSheet = YES;
    spec.perform = ^(id controller) {
        SwipeSlotSetNone(objc_getAssociatedObject(controller, &kSwipeSlotKey), YES);
    };
    spec.nativeRowSelected = ^(id controller, __unused uint16_t kind) {
        SwipeSlotSetNone(objc_getAssociatedObject(controller, &kSwipeSlotKey), NO);
    };
    ApolloActionMenuRegister(spec);
    ApolloLog(@"[SwipeNone] hooks installed");
}
