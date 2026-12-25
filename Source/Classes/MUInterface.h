#pragma once
// Shared UIKit defaults, animation builders and compact cell/control factories.
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
static inline void MUConfigureProMotion(CAAnimation *a) {
    a.preferredFrameRateRange = NSProcessInfo.processInfo.isLowPowerModeEnabled
        ? CAFrameRateRangeMake(24.f, 60.f, 60.f)
        : CAFrameRateRangeMake(80.f, 120.f, 120.f);
}
static inline void MUDisableActions(dispatch_block_t block) {
    [CATransaction begin]; [CATransaction setDisableActions:YES]; block(); [CATransaction commit];
}
static inline CASpringAnimation *MUMakeProMotionSpring(NSString *kp, id fromV, id toV, CGFloat stiff, CGFloat damp, CFTimeInterval dur, BOOL additive, CFTimeInterval begin, BOOL keep) {
    CASpringAnimation *s = [CASpringAnimation animationWithKeyPath:kp];
    s.mass = 1.0; s.stiffness = stiff; s.damping = damp; s.additive = additive;
    s.fromValue = fromV; s.toValue = toV;
    CFTimeInterval safe = MAX(0.04, dur), nat = s.settlingDuration > 0.01 ? s.settlingDuration : safe;
    s.duration = nat; s.speed = (float)(nat / safe);
    if (begin > 0.0) s.beginTime = begin;
    if (keep) { s.fillMode = kCAFillModeForwards; s.removedOnCompletion = NO; }
    MUConfigureProMotion(s);
    return s;
}
static inline void MUAddBasicAnim(CALayer *layer, NSString *key, NSString *kp, id fromV, id toV, CFTimeInterval dur, NSString *timing, BOOL keep, dispatch_block_t done) {
    CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:kp];
    a.fromValue = fromV; a.toValue = toV; a.duration = dur;
    if (timing) a.timingFunction = [CAMediaTimingFunction functionWithName:timing];
    if (keep) { a.fillMode = kCAFillModeForwards; a.removedOnCompletion = NO; }
    MUConfigureProMotion(a);
    if (done) { [CATransaction begin]; [CATransaction setCompletionBlock:done]; [layer addAnimation:a forKey:key]; [CATransaction commit]; }
    else [layer addAnimation:a forKey:key];
}
static inline UIButtonConfiguration *MUMakeCapsuleButtonConfig(BOOL prominent, UIColor *bg, UIColor *fg, NSString *symbol, CGFloat ptSize, UIImageSymbolWeight weight, NSDirectionalEdgeInsets insets) {
    UIButtonConfiguration *c;
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 260000
    if (@available(iOS 26.0, *)) c = prominent ? [UIButtonConfiguration prominentGlassButtonConfiguration] : [UIButtonConfiguration glassButtonConfiguration];
    else
#endif
        c = prominent ? [UIButtonConfiguration filledButtonConfiguration] : [UIButtonConfiguration grayButtonConfiguration];
    c.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    if (bg) c.baseBackgroundColor = bg;
    if (fg) c.baseForegroundColor = fg;
    if (symbol) {
        UIImageSymbolConfiguration *sc = [UIImageSymbolConfiguration configurationWithPointSize:ptSize weight:weight];
        c.image = [UIImage systemImageNamed:symbol withConfiguration:sc];
        c.preferredSymbolConfigurationForImage = sc;
    }
    c.contentInsets = insets;
    return c;
}
static inline void MUConfigureVerticalBarItem(UIBarButtonItem *item) {
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 270100
    if (@available(iOS 27.1, *)) {
        item.axisBehavior = UIBarButtonItemAxisBehaviorVerticalPreferred;
        item.visibilityPriority = UIBarButtonItemVisibilityPriorityHigh;
    }
#endif
}
static inline UIAction *MUMakeAction(NSString *title, NSString *symbol, UIMenuElementAttributes attrs, UIMenuElementState state, dispatch_block_t handler) {
    UIAction *a = [UIAction actionWithTitle:title image:symbol ? [UIImage systemImageNamed:symbol] : nil identifier:nil handler:^(__kindof UIAction *act) { if (handler) handler(); }];
    a.attributes = attrs; a.state = state;
    return a;
}
static inline UILabel *MUMakeLabel(NSInteger lines, NSTextAlignment align, UIColor *color, BOOL hidden) {
    UILabel *l = [UILabel new]; l.numberOfLines = lines; l.textAlignment = align;
    if (color) l.textColor = color;
    l.hidden = hidden;
    return l;
}
static inline void MUStyleContinuousLayer(UIView *v, UIColor *bg, CGFloat radius, BOOL clip) {
    if (bg) v.backgroundColor = bg;
    v.layer.cornerRadius = radius; v.layer.cornerCurve = kCACornerCurveContinuous; v.clipsToBounds = clip;
}
static inline NSArray<NSLayoutConstraint *> *MUPinEdges(UIView *v, id target, UIEdgeInsets insets) {
    v.translatesAutoresizingMaskIntoConstraints = NO;
    NSArray<NSLayoutConstraint *> *cs = @[
        [v.topAnchor constraintEqualToAnchor:[target topAnchor] constant:insets.top],
        [v.leadingAnchor constraintEqualToAnchor:[target leadingAnchor] constant:insets.left],
        [v.trailingAnchor constraintEqualToAnchor:[target trailingAnchor] constant:-insets.right],
        [v.bottomAnchor constraintEqualToAnchor:[target bottomAnchor] constant:-insets.bottom]
    ];
    [NSLayoutConstraint activateConstraints:cs];
    return cs;
}
static inline NSString *MUTrimmedHost(NSString *raw, BOOL stripTrailingDots) {
    NSString *h = [raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (h.length >= 2 && [h hasPrefix:@"["] && [h hasSuffix:@"]"]) h = [h substringWithRange:NSMakeRange(1, h.length - 2)];
    if (stripTrailingDots) while ([h hasSuffix:@"."]) h = [h substringToIndex:h.length - 1];
    return h;
}
static inline void MUUpdateCheckmarks(UITableView *tv, NSInteger section, NSInteger selectedRow) {
    for (NSIndexPath *p in tv.indexPathsForVisibleRows)
        if (p.section == section) [tv cellForRowAtIndexPath:p].accessoryType = (p.row == selectedRow) ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
}
static inline void MUStabilizeTextFieldAlertLayout(UIAlertController *alert) {
    if (!alert || !alert.isViewLoaded || alert.isBeingDismissed || alert.preferredStyle != UIAlertControllerStyleAlert || !alert.textFields.count) return;
    [UIView performWithoutAnimation:^{
        UIView *root = alert.view.superview ?: alert.view;
        [root setNeedsLayout]; [root layoutIfNeeded];
        [alert.view setNeedsLayout]; [alert.view layoutIfNeeded];
        NSMutableArray<UIView *> *stack = [alert.view.subviews mutableCopy];
        while (stack.count) {
            UIView *sub = stack.lastObject; [stack removeLastObject];
            if (sub.subviews.count) [stack addObjectsFromArray:sub.subviews];
            [sub setNeedsLayout]; [sub layoutIfNeeded];
            if ([sub isKindOfClass:UICollectionView.class]) {
                UICollectionView *cv = (UICollectionView *)sub;
                [cv.collectionViewLayout invalidateLayout]; [cv layoutIfNeeded];
                CGFloat tx = -cv.adjustedContentInset.left;
                if (fabs(cv.contentOffset.x - tx) > 0.1) cv.contentOffset = CGPointMake(tx, cv.contentOffset.y);
            }
            for (NSString *key in [sub.layer.animationKeys copy]) {
                CAAnimation *anim = [sub.layer animationForKey:key];
                if (![anim isKindOfClass:CAPropertyAnimation.class]) continue;
                NSString *kp = ((CAPropertyAnimation *)anim).keyPath ?: @"";
                if ([kp isEqualToString:@"bounds.origin"] || [kp isEqualToString:@"position.x"]) {
                    [sub.layer removeAnimationForKey:key];
                } else if ([kp hasPrefix:@"position"] && [anim isKindOfClass:CABasicAnimation.class]) {
                    CABasicAnimation *ba = (CABasicAnimation *)anim;
                    if ([ba.fromValue isKindOfClass:NSValue.class] && strcmp([ba.fromValue objCType], @encode(CGPoint)) == 0) {
                        CGPoint pt = [ba.fromValue CGPointValue];
                        if (fabs(pt.x) > 0.1) {
                            if (fabs(pt.y) <= 0.1) [sub.layer removeAnimationForKey:key];
                            else { CABasicAnimation *cp = [ba copy]; cp.fromValue = [NSValue valueWithCGPoint:CGPointMake(0, pt.y)]; [sub.layer addAnimation:cp forKey:key]; }
                        }
                    }
                }
            }
        }
    }];
}
static inline void MUPresentTextFieldAlert(UIViewController *presenter, UIAlertController *alert) {
    if (!presenter || !alert) return;
    if (alert.preferredStyle != UIAlertControllerStyleAlert || !alert.textFields.count) { [presenter presentViewController:alert animated:YES completion:nil]; return; }
    UIViewController *existing = presenter.presentedViewController;
    if (existing && existing != alert) {
        __weak UIViewController *wp = presenter;
        if (existing.isBeingDismissed && existing.transitionCoordinator) {
            [existing.transitionCoordinator animateAlongsideTransition:nil completion:^(id<UIViewControllerTransitionCoordinatorContext> ctx) {
                dispatch_async(dispatch_get_main_queue(), ^{ MUPresentTextFieldAlert(wp, alert); });
            }];
            return;
        }
        if (!existing.isBeingDismissed) { [existing dismissViewControllerAnimated:NO completion:^{ MUPresentTextFieldAlert(wp, alert); }]; return; }
    }
    __block id o1 = nil, o2 = nil;
    void (^cleanup)(void) = ^{ if (o1) { [NSNotificationCenter.defaultCenter removeObserver:o1]; o1 = nil; } if (o2) { [NSNotificationCenter.defaultCenter removeObserver:o2]; o2 = nil; } };
    __weak UIAlertController *wa = alert;
    void (^kb)(NSNotification *) = ^(NSNotification *n) { UIAlertController *a = wa; if (!a) return; MUStabilizeTextFieldAlertLayout(a); dispatch_async(dispatch_get_main_queue(), ^{ MUStabilizeTextFieldAlertLayout(wa); }); };
    o1 = [NSNotificationCenter.defaultCenter addObserverForName:UIKeyboardWillChangeFrameNotification object:nil queue:nil usingBlock:kb];
    o2 = [NSNotificationCenter.defaultCenter addObserverForName:UIKeyboardWillShowNotification object:nil queue:nil usingBlock:kb];
    [presenter presentViewController:alert animated:YES completion:^{ MUStabilizeTextFieldAlertLayout(wa); cleanup(); }];
    MUStabilizeTextFieldAlertLayout(alert);
    if (alert.transitionCoordinator) [alert.transitionCoordinator animateAlongsideTransition:^(id<UIViewControllerTransitionCoordinatorContext> c) { MUStabilizeTextFieldAlertLayout(wa); } completion:^(id<UIViewControllerTransitionCoordinatorContext> c) { cleanup(); }];
    else if (!alert.presentingViewController) cleanup();
    dispatch_async(dispatch_get_main_queue(), ^{ MUStabilizeTextFieldAlertLayout(wa); });
}
static inline void MUConfigureServerActionSheet(UIAlertController *sheet, UIView *sourceView) {
    UIPopoverPresentationController *pop = sheet.popoverPresentationController;
    if (!pop || !sourceView) return;
    pop.sourceItem = sourceView;
    UIPopoverArrowDirection dir = UIPopoverArrowDirectionAny;
    if (sourceView.window) {
        CGRect safe = sourceView.window.safeAreaLayoutGuide.layoutFrame, row = [sourceView convertRect:sourceView.bounds toView:sourceView.window];
        if (CGRectGetMaxY(safe) - CGRectGetMaxY(row) >= 220) dir = UIPopoverArrowDirectionUp;
        else if (CGRectGetMinY(row) - CGRectGetMinY(safe) >= 180) dir = UIPopoverArrowDirectionDown;
    }
    pop.permittedArrowDirections = dir;
}
static inline void MUApplyRootLargeTitle(UIViewController *controller) {
    BOOL v = NO;
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 270100
    if (@available(iOS 27.1, *)) v = controller.traitCollection.verticalBarEdge != UIVerticalBarEdgeUnspecified;
#endif
    controller.navigationItem.largeTitleDisplayMode = v ? UINavigationItemLargeTitleDisplayModeNever : UINavigationItemLargeTitleDisplayModeInline;
}
static inline void MUConfigureTable(UITableView *table) {
    table.rowHeight = UITableViewAutomaticDimension; table.estimatedRowHeight = 56;
    table.selfSizingInvalidation = UITableViewSelfSizingInvalidationEnabledIncludingConstraints;
    table.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive; table.cellLayoutMarginsFollowReadableWidth = YES;
}
static inline void MUConfigureStandardCell(UITableViewCell *cell) {
    cell.textLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody]; cell.textLabel.adjustsFontForContentSizeCategory = YES; cell.textLabel.numberOfLines = 0;
    cell.detailTextLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline]; cell.detailTextLabel.adjustsFontForContentSizeCategory = YES; cell.detailTextLabel.numberOfLines = 0;
}
static inline UITableViewCell *MUDequeueStandardCell(UITableView *tv, NSString *reuseID, UITableViewCellStyle style) {
    UITableViewCell *cell = [tv dequeueReusableCellWithIdentifier:reuseID] ?: [[UITableViewCell alloc] initWithStyle:style reuseIdentifier:reuseID];
    MUConfigureStandardCell(cell);
    cell.accessoryView = nil; cell.accessoryType = UITableViewCellAccessoryNone;
    cell.detailTextLabel.text = nil; cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    return cell;
}
static inline void MUConfigureFormCell(UITableViewCell *cell, NSString *title, UITextField *field) {
    cell.textLabel.text = nil;
    UILabel *label = MUMakeLabel(0, NSTextAlignmentNatural, UIColor.labelColor, NO);
    label.text = title; label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody]; label.adjustsFontForContentSizeCategory = YES;
    field.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody]; field.adjustsFontForContentSizeCategory = YES; field.accessibilityLabel = title;
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[label, field]]; stack.spacing = 12;
    [label setContentHuggingPriority:UILayoutPriorityDefaultHigh forAxis:UILayoutConstraintAxisHorizontal];
    NSLayoutConstraint *lw = [label.widthAnchor constraintLessThanOrEqualToAnchor:stack.widthAnchor multiplier:.4];
    __weak UIStackView *ws = stack; __weak UILabel *wl = label; __weak UITextField *wf = field;
    void (^apply)(UIView *) = ^(UIView *v) {
        BOOL vert = UIContentSizeCategoryIsAccessibilityCategory(v.traitCollection.preferredContentSizeCategory);
        lw.active = !vert; ws.axis = vert ? UILayoutConstraintAxisVertical : UILayoutConstraintAxisHorizontal;
        ws.alignment = vert ? UIStackViewAlignmentFill : UIStackViewAlignmentCenter;
        wf.textAlignment = vert ? NSTextAlignmentNatural : NSTextAlignmentRight;
        wl.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody compatibleWithTraitCollection:v.traitCollection];
    };
    [stack registerForTraitChanges:@[UITraitPreferredContentSizeCategory.class] withHandler:^(__kindof UIView *v, UITraitCollection *p) { apply(v); }];
    [cell.contentView addSubview:stack];
    MUPinEdges(stack, cell.contentView.layoutMarginsGuide, UIEdgeInsetsZero);
    NSLayoutConstraint *h = [cell.contentView.heightAnchor constraintGreaterThanOrEqualToConstant:52]; h.priority = UILayoutPriorityRequired - 1; h.active = YES;
    apply(stack);
}
static inline void MUConfigureDetailTable(UITableViewController *c, NSString *title) {
    MUConfigureTable(c.tableView); c.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    if (title) c.navigationItem.title = title;
    c.tableView.backgroundView = nil; c.tableView.separatorStyle = UITableViewCellSeparatorStyleSingleLine; c.tableView.scrollEnabled = YES;
}
static inline void MUShowSimpleAlert(UIViewController *presenter, NSString *title, NSString *message) {
    void (^show)(void) = ^{
        if (!presenter) return;
        UIAlertController *a = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"OK", nil) style:UIAlertActionStyleCancel handler:nil]];
        [presenter presentViewController:a animated:YES completion:nil];
    };
    if (NSThread.isMainThread) show(); else dispatch_async(dispatch_get_main_queue(), show);
}
static inline void MUShowConfirmAlert(UIViewController *presenter, NSString *title, NSString *message, NSString *cancelTitle, NSString *okTitle, UIAlertActionStyle okStyle, dispatch_block_t onOK) {
    if (!presenter) return;
    UIAlertController *a = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:cancelTitle style:UIAlertActionStyleCancel handler:nil]];
    [a addAction:[UIAlertAction actionWithTitle:okTitle style:okStyle handler:^(UIAlertAction *act) { if (onOK) onOK(); }]];
    [presenter presentViewController:a animated:YES completion:nil];
}
static inline void MUPresentFormSheet(UIViewController *presenter, UIViewController *rootController) {
    if (!presenter || !rootController) return;
    UINavigationController *modal = [[UINavigationController alloc] initWithRootViewController:rootController];
    modal.modalPresentationStyle = UIModalPresentationFormSheet;
    [presenter presentViewController:modal animated:YES completion:nil];
}
static inline void MUConfigurePopoverForSender(UIAlertController *sheet, UIView *fallbackView, id sender) {
    UIPopoverPresentationController *pop = sheet.popoverPresentationController;
    if (!pop) return;
    if ([sender isKindOfClass:UIBarButtonItem.class]) pop.sourceItem = sender;
    else if (fallbackView) { pop.sourceView = fallbackView; pop.sourceRect = CGRectMake(CGRectGetMidX(fallbackView.bounds), CGRectGetMidY(fallbackView.bounds), 1, 1); pop.permittedArrowDirections = 0; }
}
static inline UISwitch *MUMakeSwitchAccessory(BOOL on, id target, SEL action) {
    UISwitch *t = [UISwitch new]; t.on = on;
    if (target && action) [t addTarget:target action:action forControlEvents:UIControlEventValueChanged];
    return t;
}
static inline UITableViewCell *MUMakeValueSliderCell(NSString *title, NSString *valueText, NSInteger valueTag, float minVal, float maxVal, float value, BOOL enabled, UISlider * __strong *outSlider, id target, SEL action) {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    UILabel *label = MUMakeLabel(0, NSTextAlignmentNatural, nil, NO);
    label.text = title; label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody]; label.adjustsFontForContentSizeCategory = YES;
    UIView *header = label;
    if (valueText || valueTag) {
        UILabel *vl = MUMakeLabel(1, NSTextAlignmentRight, UIColor.secondaryLabelColor, NO);
        vl.text = valueText; vl.tag = valueTag; vl.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline]; vl.adjustsFontForContentSizeCategory = YES;
        [vl setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [vl setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[label, vl]];
        row.axis = UILayoutConstraintAxisHorizontal; row.spacing = 8; row.alignment = UIStackViewAlignmentFirstBaseline;
        header = row;
    }
    UISlider *slider = [UISlider new];
    slider.accessibilityLabel = title; slider.minimumValue = minVal; slider.maximumValue = maxVal; slider.value = value; slider.enabled = enabled;
    if (target && action) [slider addTarget:target action:action forControlEvents:UIControlEventValueChanged];
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[header, slider]];
    stack.axis = UILayoutConstraintAxisVertical; stack.spacing = 4;
    [cell.contentView addSubview:stack];
    MUPinEdges(stack, cell.contentView.layoutMarginsGuide, UIEdgeInsetsZero);
    [slider.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
    if (outSlider) *outSlider = slider;
    return cell;
}
static inline UITableViewCell *MUMakeSliderCell(NSString *title, float minVal, float maxVal, float value, BOOL enabled, UISlider * __strong *outSlider, id target, SEL action) {
    return MUMakeValueSliderCell(title, nil, 0, minVal, maxVal, value, enabled, outSlider, target, action);
}
static inline UITableViewCell *MUMakeFormFieldCell(NSString *reuseID, UITableViewCellStyle style, NSString *title, NSString *placeholder, NSString *text, UIReturnKeyType returnKey, UITextField * __strong *outField, id target, SEL beginSel, SEL endSel, SEL changeSel, SEL exitSel) {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:style reuseIdentifier:reuseID];
    MUConfigureStandardCell(cell); cell.selectionStyle = UITableViewCellSelectionStyleNone;
    UITextField *f = [UITextField new];
    f.textColor = UIColor.labelColor; f.returnKeyType = returnKey; f.adjustsFontSizeToFitWidth = NO;
    f.textAlignment = NSTextAlignmentLeft; f.placeholder = placeholder; f.text = text; f.clearButtonMode = UITextFieldViewModeWhileEditing;
    if (target && beginSel) [f addTarget:target action:beginSel forControlEvents:UIControlEventEditingDidBegin];
    if (target && endSel) [f addTarget:target action:endSel forControlEvents:UIControlEventEditingDidEnd];
    if (target && changeSel) [f addTarget:target action:changeSel forControlEvents:UIControlEventEditingChanged];
    if (target && exitSel) [f addTarget:target action:exitSel forControlEvents:UIControlEventEditingDidEndOnExit];
    MUConfigureFormCell(cell, title, f);
    if (outField) *outField = f;
    return cell;
}
