#pragma once
// Shared UIKit defaults for forms and ordinary settings/list cells.
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>

static inline void MUStabilizeTextFieldAlertLayout(UIAlertController *alert) {
    if (!alert || !alert.isViewLoaded || alert.isBeingDismissed || alert.preferredStyle != UIAlertControllerStyleAlert || alert.textFields.count == 0) {
        return;
    }
    [UIView performWithoutAnimation:^{
        UIView *root = alert.view.superview ?: alert.view;
        [root setNeedsLayout];
        [root layoutIfNeeded];
        [alert.view setNeedsLayout];
        [alert.view layoutIfNeeded];

        NSMutableArray<UIView *> *stack = [alert.view.subviews mutableCopy];
        while (stack.count > 0) {
            UIView *sub = stack.lastObject;
            [stack removeLastObject];
            if (sub.subviews.count > 0) {
                [stack addObjectsFromArray:sub.subviews];
            }
            [sub setNeedsLayout];
            [sub layoutIfNeeded];

            if ([sub isKindOfClass:UICollectionView.class]) {
                UICollectionView *cv = (UICollectionView *)sub;
                [cv.collectionViewLayout invalidateLayout];
                [cv layoutIfNeeded];
                CGFloat targetX = -cv.adjustedContentInset.left;
                if (fabs(cv.contentOffset.x - targetX) > 0.1) {
                    cv.contentOffset = CGPointMake(targetX, cv.contentOffset.y);
                }
            }

            NSArray<NSString *> *animKeys = [sub.layer.animationKeys copy];
            for (NSString *key in animKeys) {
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
                            if (fabs(pt.y) <= 0.1) {
                                [sub.layer removeAnimationForKey:key];
                            } else {
                                CABasicAnimation *copy = [ba copy];
                                copy.fromValue = [NSValue valueWithCGPoint:CGPointMake(0, pt.y)];
                                [sub.layer addAnimation:copy forKey:key];
                            }
                        }
                    }
                }
            }
        }
    }];
}

static inline void MUPresentTextFieldAlert(UIViewController *presenter, UIAlertController *alert) {
    if (!presenter || !alert) return;
    if (alert.preferredStyle != UIAlertControllerStyleAlert || alert.textFields.count == 0) {
        [presenter presentViewController:alert animated:YES completion:nil];
        return;
    }

    UIViewController *existing = presenter.presentedViewController;
    if (existing && existing != alert) {
        id<UIViewControllerTransitionCoordinator> existingTC = existing.transitionCoordinator;
        __weak UIViewController *weakPresenter = presenter;
        if (existing.isBeingDismissed && existingTC) {
            [existingTC animateAlongsideTransition:nil completion:^(id<UIViewControllerTransitionCoordinatorContext> ctx) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    MUPresentTextFieldAlert(weakPresenter, alert);
                });
            }];
            return;
        } else if (!existing.isBeingDismissed) {
            [existing dismissViewControllerAnimated:NO completion:^{
                MUPresentTextFieldAlert(weakPresenter, alert);
            }];
            return;
        }
    }

    __block id kbObs1 = nil;
    __block id kbObs2 = nil;
    void (^cleanupObservers)(void) = ^{
        if (kbObs1) {
            [NSNotificationCenter.defaultCenter removeObserver:kbObs1];
            kbObs1 = nil;
        }
        if (kbObs2) {
            [NSNotificationCenter.defaultCenter removeObserver:kbObs2];
            kbObs2 = nil;
        }
    };

    __weak UIAlertController *weakAlert = alert;
    void (^kbHandler)(NSNotification *) = ^(NSNotification *note) {
        UIAlertController *strongAlert = weakAlert;
        if (!strongAlert) return;
        MUStabilizeTextFieldAlertLayout(strongAlert);
        dispatch_async(dispatch_get_main_queue(), ^{
            MUStabilizeTextFieldAlertLayout(weakAlert);
        });
    };
    kbObs1 = [NSNotificationCenter.defaultCenter addObserverForName:UIKeyboardWillChangeFrameNotification object:nil queue:nil usingBlock:kbHandler];
    kbObs2 = [NSNotificationCenter.defaultCenter addObserverForName:UIKeyboardWillShowNotification object:nil queue:nil usingBlock:kbHandler];

    [presenter presentViewController:alert animated:YES completion:^{
        MUStabilizeTextFieldAlertLayout(weakAlert);
        cleanupObservers();
    }];

    MUStabilizeTextFieldAlertLayout(alert);
    id<UIViewControllerTransitionCoordinator> tc = alert.transitionCoordinator;
    if (tc) {
        [tc animateAlongsideTransition:^(id<UIViewControllerTransitionCoordinatorContext> ctx) {
            MUStabilizeTextFieldAlertLayout(weakAlert);
        } completion:^(id<UIViewControllerTransitionCoordinatorContext> ctx) {
            cleanupObservers();
        }];
    } else if (!alert.presentingViewController) {
        cleanupObservers();
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        MUStabilizeTextFieldAlertLayout(weakAlert);
    });
}

static inline void MUConfigureServerActionSheet(UIAlertController *sheet, UIView *sourceView) {
    UIPopoverPresentationController *popover = sheet.popoverPresentationController;
    if (!popover || !sourceView) return;
    popover.sourceItem = sourceView;
    UIPopoverArrowDirection directions = UIPopoverArrowDirectionAny;
    UIWindow *window = sourceView.window;
    if (window) {
        CGRect safe = window.safeAreaLayoutGuide.layoutFrame;
        CGRect row = [sourceView convertRect:sourceView.bounds toView:window];
        CGFloat spaceAbove = CGRectGetMinY(row) - CGRectGetMinY(safe);
        CGFloat spaceBelow = CGRectGetMaxY(safe) - CGRectGetMaxY(row);
        if (spaceBelow >= 220) {
            directions = UIPopoverArrowDirectionUp;
        } else if (spaceAbove >= 180) {
            directions = UIPopoverArrowDirectionDown;
        }
    }
    // Prefer opening below the tapped row (arrow pointing up to the row):
    // UIKit's action-sheet popover transition scales from its top edge, so
    // ArrowUp emerges directly out of the tapped row instead of dropping from above.
    popover.permittedArrowDirections = directions;
}

static inline void MUApplyRootLargeTitle(UIViewController *controller) {
    BOOL verticalBar = NO;
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 270100
    if (@available(iOS 27.1, *))
        verticalBar = controller.traitCollection.verticalBarEdge != UIVerticalBarEdgeUnspecified;
#endif
    controller.navigationItem.largeTitleDisplayMode = verticalBar ? UINavigationItemLargeTitleDisplayModeNever : UINavigationItemLargeTitleDisplayModeInline;
}
static inline void MUConfigureTable(UITableView *table) {
    table.rowHeight = UITableViewAutomaticDimension;
    table.estimatedRowHeight = 56;
    table.selfSizingInvalidation = UITableViewSelfSizingInvalidationEnabledIncludingConstraints;
    table.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
    table.cellLayoutMarginsFollowReadableWidth = YES;
}
static inline void MUConfigureStandardCell(UITableViewCell *cell) {
    cell.textLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    cell.textLabel.adjustsFontForContentSizeCategory = YES;
    cell.textLabel.numberOfLines = 0;
    cell.detailTextLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    cell.detailTextLabel.adjustsFontForContentSizeCategory = YES;
    cell.detailTextLabel.numberOfLines = 0;
}
static inline void MUConfigureFormCell(UITableViewCell *cell, NSString *title, UITextField *field) {
    cell.textLabel.text = nil;
    UILabel *label = [UILabel new];
    label.text = title; label.numberOfLines = 0;
    label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    label.adjustsFontForContentSizeCategory = YES; label.textColor = UIColor.labelColor;
    field.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    field.adjustsFontForContentSizeCategory = YES; field.accessibilityLabel = title;
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[label, field]];
    stack.spacing = 12; stack.translatesAutoresizingMaskIntoConstraints = NO;
    [label setContentHuggingPriority:UILayoutPriorityDefaultHigh forAxis:UILayoutConstraintAxisHorizontal];
    NSLayoutConstraint *labelWidth = [label.widthAnchor constraintLessThanOrEqualToAnchor:stack.widthAnchor multiplier:.4];
    void (^update)(UIView *) = ^(UIView *view) {
        BOOL vertical = UIContentSizeCategoryIsAccessibilityCategory(view.traitCollection.preferredContentSizeCategory);
        labelWidth.active = !vertical;
        stack.axis = vertical ? UILayoutConstraintAxisVertical : UILayoutConstraintAxisHorizontal;
        stack.alignment = vertical ? UIStackViewAlignmentFill : UIStackViewAlignmentCenter;
        field.textAlignment = vertical ? NSTextAlignmentNatural : NSTextAlignmentRight;
    };
    // The handler receives its view; weak captures avoid retaining the stack.
    __weak UIStackView *weakStack = stack;
    __weak UILabel *weakLabel = label;
    __weak UITextField *weakField = field;

    [stack registerForTraitChanges:@[UITraitPreferredContentSizeCategory.class] withHandler:^(__kindof UIView *view, UITraitCollection *previous) {
        BOOL vertical = UIContentSizeCategoryIsAccessibilityCategory(view.traitCollection.preferredContentSizeCategory);
        labelWidth.active = !vertical;
        weakStack.axis = vertical ? UILayoutConstraintAxisVertical : UILayoutConstraintAxisHorizontal;
        weakStack.alignment = vertical ? UIStackViewAlignmentFill : UIStackViewAlignmentCenter;
        weakField.textAlignment = vertical ? NSTextAlignmentNatural : NSTextAlignmentRight;
        weakLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody compatibleWithTraitCollection:view.traitCollection];
    }];
    [cell.contentView addSubview:stack];
    UILayoutGuide *margins = cell.contentView.layoutMarginsGuide;
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:margins.leadingAnchor], [stack.trailingAnchor constraintEqualToAnchor:margins.trailingAnchor],
        [stack.topAnchor constraintEqualToAnchor:margins.topAnchor], [stack.bottomAnchor constraintEqualToAnchor:margins.bottomAnchor],
        [cell.contentView.heightAnchor constraintGreaterThanOrEqualToConstant:52]
    ]];
    update(stack);
}
