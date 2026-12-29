// probe.dylib: answers questions about the windows and layers of the app that loads it. For a disposable machine.
// A question is the file "command" of the folder, and the answer is the file "answer". The questions:
//   list <file>             writes all windows and layers with their animations into the file
//   hide <number>...        hides these layers of the last list
//   show <number>...        shows them again
//   strip <number>... | all removes the animations of these layers
//   focus                   takes the focus from every view
//   texts <file>            writes each text view of the key window: focus, length, selection, place on the screen, cursor
#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>

static NSString *const folder = @"/tmp/probe";
static NSMutableArray<CALayer *> *layers;
static NSMapTable<CALayer *, NSNumber *> *hiddenBefore;

static NSString *text(id value, NSUInteger limit) {
    NSString *flat = [[[value description] ?: @"nil" componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet] componentsJoinedByString:@" "];
    return flat.length > limit ? [flat substringToIndex:limit] : flat;
}

static NSString *animations(CALayer *layer) {
    NSMutableString *all = [NSMutableString string];
    for (NSString *key in layer.animationKeys) {
        CAAnimation *animation = [layer animationForKey:key];
        [all appendFormat:@" ANIMATION %@ %@ duration=%g repeat=%g/%g back=%d stays=%d begin=%g speed=%g", key, animation.class, animation.duration, (double)animation.repeatCount,
             animation.repeatDuration, animation.autoreverses, !animation.removedOnCompletion, animation.beginTime, (double)animation.speed];
        if ([animation isKindOfClass:CAPropertyAnimation.class]) { [all appendFormat:@" path=%@", ((CAPropertyAnimation *)animation).keyPath]; }
        if ([animation isKindOfClass:CABasicAnimation.class]) {
            CABasicAnimation *basic = (CABasicAnimation *)animation;
            [all appendFormat:@" from=%@ to=%@", text(basic.fromValue, 80), text(basic.toValue, 80)];
        }
        if ([animation isKindOfClass:CAKeyframeAnimation.class]) { [all appendFormat:@" values=%@", text(((CAKeyframeAnimation *)animation).values, 160)]; }
        if ([animation isKindOfClass:CAAnimationGroup.class]) { [all appendFormat:@" group=%@", text(((CAAnimationGroup *)animation).animations, 300)]; }
    }
    return all;
}

static void walk(CALayer *layer, NSInteger parent, NSInteger depth, NSMutableString *out) {
    NSInteger number = (NSInteger)layers.count;
    [layers addObject:layer];
    CGRect f = layer.frame;
    id owner = layer.delegate;
    [out appendFormat:@"%ld %ld %ld %@ frame=%.0f,%.0f,%.0f,%.0f hidden=%d opacity=%g owner=%@ contents=%@ filters=%@%@%@\n", (long)number, (long)parent, (long)depth, layer.class,
         f.origin.x, f.origin.y, f.size.width, f.size.height, layer.hidden, (double)layer.opacity, owner ? [NSString stringWithFormat:@"%@:%p", [owner class], owner] : @"-",
         layer.contents ? NSStringFromClass([(id)layer.contents class]) : @"-", layer.filters.count || layer.backgroundFilters.count || layer.compositingFilter ? @"yes" : @"no",
         layer.name ? [@" name=" stringByAppendingString:text(layer.name, 60)] : @"", animations(layer)];
    if (layer.mask) { walk(layer.mask, number, depth + 1, out); }
    for (CALayer *kid in layer.sublayers) { walk(kid, number, depth + 1, out); }
}

static NSString *list(NSString *file) {
    layers = [NSMutableArray array];
    NSMutableString *out = [NSMutableString string];
    [out appendFormat:@"app active=%d windows=%lu\n", NSApp.active, (unsigned long)NSApp.windows.count];
    for (NSWindow *window in [NSApp.windows sortedArrayUsingComparator:^(NSWindow *a, NSWindow *b) { return [@(a.windowNumber) compare:@(b.windowNumber)]; }]) {
        NSView *top = window.contentView;
        while (top.superview) { top = top.superview; }
        CALayer *root = top.layer;
        while (root.superlayer) { root = root.superlayer; }
        [out appendFormat:@"window %ld %@ visible=%d on screen=%d key=%d main=%d alpha=%g level=%ld frame=%@ focus=%@ layer=%@ title=%@\n", (long)window.windowNumber, window.class, window.visible,
             (window.occlusionState & NSWindowOcclusionStateVisible) != 0, window.keyWindow, window.mainWindow, window.alphaValue, (long)window.level, NSStringFromRect(window.frame),
             text(window.firstResponder, 120), root.class, text(window.title, 40)];
        if (root && (window.visible || getenv("PROBE_ALL"))) { walk(root, -1, 0, out); }
    }
    [out writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:nil];
    NSUInteger moving = 0;
    for (CALayer *layer in layers) { moving += layer.animationKeys.count > 0; }
    return [NSString stringWithFormat:@"%lu layers, %lu with an animation; app active=%d, focus %@", (unsigned long)layers.count, (unsigned long)moving, NSApp.active, text(NSApp.keyWindow.firstResponder, 100)];
}

static void textViews(NSView *view, NSMutableArray<NSTextView *> *found) {
    if ([view isKindOfClass:NSTextView.class]) { [found addObject:(NSTextView *)view]; }
    for (NSView *kid in view.subviews) { textViews(kid, found); }
}

static NSArray<NSView *> *cursorsOf(NSView *view) {
    NSMutableArray<NSView *> *found = [NSMutableArray array];
    for (NSView *kid in view.subviews) {
        if ([kid isKindOfClass:NSClassFromString(@"NSTextInsertionIndicator")]) { [found addObject:kid]; }
        else if (![kid isKindOfClass:NSTextView.class]) { [found addObjectsFromArray:cursorsOf(kid)]; }
    }
    return found;
}

static BOOL animates(CALayer *layer) {
    if (layer.animationKeys.count) { return YES; }
    for (CALayer *kid in layer.sublayers) { if (animates(kid)) { return YES; } }
    return NO;
}

// The place on the screen with the origin at the top left, as CGEvent takes it.
static NSString *texts(NSString *file) {
    NSWindow *window = NSApp.keyWindow;
    NSMutableArray<NSTextView *> *found = [NSMutableArray array];
    if (window.contentView) { textViews(window.contentView, found); }
    CGFloat top = NSScreen.screens.firstObject.frame.size.height;
    NSMutableString *out = [NSMutableString string];
    NSMutableArray<NSString *> *blinking = [NSMutableArray array];
    for (NSTextView *view in found) {
        if (!view.isEditable || view.isHiddenOrHasHiddenAncestor) { continue; }
        NSRect visible = [window convertRectToScreen:[view convertRect:view.visibleRect toView:nil]];
        BOOL focus = window.firstResponder == view;
        NSMutableString *cursors = [NSMutableString string];
        for (NSView *cursor in cursorsOf(view)) {
            BOOL moving = animates(cursor.layer);
            if (moving && !focus) { [blinking addObject:NSStringFromClass(view.class)]; }
            NSRect place = [cursor convertRect:cursor.bounds toView:view];
            [cursors appendFormat:@" cursor hidden=%d x=%.0f y=%.0f height=%.0f animated=%d", cursor.isHidden, place.origin.x, place.origin.y, place.size.height, moving];
        }
        [out appendFormat:@"text %@ focus=%d length=%lu selection=%lu screen=%.0f,%.0f,%.0f,%.0f%@\n", view.class, focus, (unsigned long)view.string.length,
             (unsigned long)view.selectedRange.location, visible.origin.x, top - NSMaxY(visible), visible.size.width, visible.size.height, cursors];
    }
    [out writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:nil];
    return [NSString stringWithFormat:@"%lu texts, blinking without the focus: [%@]", (unsigned long)found.count, [blinking componentsJoinedByString:@", "]];
}

static NSString *answer(NSArray<NSString *> *words) {
    NSString *verb = words.firstObject;
    NSArray<NSString *> *rest = words.count > 1 ? [words subarrayWithRange:NSMakeRange(1, words.count - 1)] : @[];
    if ([verb isEqual:@"list"]) { return list(rest.firstObject); }
    if ([verb isEqual:@"texts"]) { return texts(rest.firstObject); }
    if ([verb isEqual:@"focus"]) {
        for (NSWindow *window in NSApp.windows) { if (window.visible) { [window makeFirstResponder:nil]; } }
        return @"no focus";
    }
    NSMutableArray<CALayer *> *chosen = [NSMutableArray array];
    if ([rest.firstObject isEqual:@"all"]) { [chosen addObjectsFromArray:layers]; }
    else { for (NSString *number in rest) { if (number.integerValue < (NSInteger)layers.count) { [chosen addObject:layers[(NSUInteger)number.integerValue]]; } } }
    [CATransaction begin];
    CATransaction.disableActions = YES;
    for (CALayer *layer in chosen) {
        if ([verb isEqual:@"hide"]) {
            if (![hiddenBefore objectForKey:layer]) { [hiddenBefore setObject:@(layer.hidden) forKey:layer]; }
            layer.hidden = YES;
        } else if ([verb isEqual:@"show"]) {
            layer.hidden = [hiddenBefore objectForKey:layer].boolValue;
            [hiddenBefore removeObjectForKey:layer];
        } else if ([verb isEqual:@"strip"]) {
            [layer removeAllAnimations];
        }
    }
    [CATransaction commit];
    [CATransaction flush];
    return [NSString stringWithFormat:@"%@ %lu", verb, (unsigned long)chosen.count];
}

__attribute__((constructor)) static void start(void) {
    hiddenBefore = [NSMapTable strongToStrongObjectsMapTable];
    [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil];
    [[NSString stringWithFormat:@"%d", getpid()] writeToFile:[folder stringByAppendingPathComponent:@"loaded"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    static dispatch_source_t timer;
    timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
    dispatch_source_set_timer(timer, DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC, 20 * NSEC_PER_MSEC);
    dispatch_source_set_event_handler(timer, ^{
        NSString *path = [folder stringByAppendingPathComponent:@"command"];
        NSString *command = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
        if (!command) { return; }
        [NSFileManager.defaultManager removeItemAtPath:path error:nil];
        NSArray<NSString *> *words = [[command stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] componentsSeparatedByString:@" "];
        __block NSString *reply;
        dispatch_sync(dispatch_get_main_queue(), ^{ reply = answer(words); });
        [reply writeToFile:[folder stringByAppendingPathComponent:@"answer"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    });
    dispatch_resume(timer);
}
