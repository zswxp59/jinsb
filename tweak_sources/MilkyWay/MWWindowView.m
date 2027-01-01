#import "MWWindowView.h"
#import "MWThemeManager.h"
#import "MWSceneHelper.h"
#import "MWBackgrounderManager.h"
#import "MWPassthroughWindow.h"
#import "MWKeyboard.h"

#define SCALE_MODE_PLIST @"/var/mobile/Library/Preferences/com.milkyway.reborn.scalemode.plist"

@implementation MWWindowView

#pragma mark - Initialization (matches original AXWindowView init exactly)

- (instancetype)init {
    self = [super init];
    if (!self) return nil;

    MWThemeManager *theme = [MWThemeManager sharedInstance];
    [theme reload];

    self.frame = CGRectMake(0, 100, 100, 100);
    self.backgroundColor = nil;
    self.layer.cornerRadius = 5;
    self.layer.borderColor = [UIColor grayColor].CGColor;
    self.clipsToBounds = YES;
    self.isAspectLock = YES;
    self.isOpen = YES;

    // Title bar - uses autoresizingMask for width
    UIView *titleBar = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 100, theme.titleBarHeight)];
    titleBar.backgroundColor = theme.titleBarColor;
    titleBar.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleRightMargin;
    self.titleBar = titleBar;

    // Main view (content container)
    UIView *mainView = [[UIView alloc] init];
    mainView.backgroundColor = [UIColor darkGrayColor];
    mainView.translatesAutoresizingMaskIntoConstraints = NO;
    mainView.clipsToBounds = YES;
    self.mainView = mainView;

    // Title label
    UILabel *label = [[UILabel alloc] initWithFrame:theme.titleLabelFrame];
    label.textColor = theme.titleLabelColor;
    label.font = [UIFont systemFontOfSize:theme.titleLabelFontSize weight:UIFontWeightBold];
    label.text = @"";
    label.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight |
                             UIViewAutoresizingFlexibleRightMargin | UIViewAutoresizingFlexibleBottomMargin |
                             UIViewAutoresizingFlexibleTopMargin;
    label.textAlignment = NSTextAlignmentCenter;
    self.titleLabel = label;

    // Close button
    UIButton *closeBtn = [[UIButton alloc] initWithFrame:theme.closeButtonFrame];
    closeBtn.backgroundColor = theme.closeButtonColor;
    closeBtn.layer.cornerRadius = theme.closeButtonCornerRadius;
    closeBtn.autoresizingMask = (theme.closeButtonAnchor == NSLayoutAttributeTrailing)
        ? UIViewAutoresizingFlexibleLeftMargin : UIViewAutoresizingFlexibleRightMargin;
    [closeBtn addTarget:self action:@selector(closeButtonAction:) forControlEvents:UIControlEventTouchUpInside];
    self.closeButton = closeBtn;

    // Min button
    UIButton *minBtn = [[UIButton alloc] initWithFrame:theme.minButtonFrame];
    minBtn.backgroundColor = theme.minButtonColor;
    minBtn.layer.cornerRadius = theme.minButtonCornerRadius;
    minBtn.autoresizingMask = (theme.minButtonAnchor == NSLayoutAttributeTrailing)
        ? UIViewAutoresizingFlexibleLeftMargin : UIViewAutoresizingFlexibleRightMargin;
    [minBtn addTarget:self action:@selector(minButtonAction:) forControlEvents:UIControlEventTouchUpInside];
    self.minButton = minBtn;

    // Max button
    UIButton *maxBtn = [[UIButton alloc] initWithFrame:theme.maxButtonFrame];
    maxBtn.backgroundColor = theme.maxButtonColor;
    maxBtn.layer.cornerRadius = theme.maxButtonCornerRadius;
    maxBtn.autoresizingMask = (theme.maxButtonAnchor == NSLayoutAttributeTrailing)
        ? UIViewAutoresizingFlexibleLeftMargin : UIViewAutoresizingFlexibleRightMargin;
    [maxBtn addTarget:self action:@selector(maxButtonAction:) forControlEvents:UIControlEventTouchUpInside];
    self.maxButton = maxBtn;

    // Size changer (bottom-right resize handle)
    UIView *sizeChanger = [[UIButton alloc] initWithFrame:theme.stretchButtonFrame];
    sizeChanger.backgroundColor = theme.stretchButtonColor;
    sizeChanger.layer.cornerRadius = theme.stretchButtonCornerRadius;
    sizeChanger.layer.borderWidth = 0;
    sizeChanger.layer.borderColor = theme.stretchButtonColor.CGColor;
    sizeChanger.autoresizingMask = (theme.stretchButtonAnchor == NSLayoutAttributeTrailing)
        ? UIViewAutoresizingFlexibleLeftMargin : UIViewAutoresizingFlexibleRightMargin;
    self.sizeChanger = sizeChanger;

    // Gestures
    UIPanGestureRecognizer *titlePan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(titleBarPanAction:)];
    [titleBar addGestureRecognizer:titlePan];

    UITapGestureRecognizer *titleTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(titleBarTapAction:)];
    [titleBar addGestureRecognizer:titleTap];

    UIPanGestureRecognizer *sizePan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(sizeChangePan:)];
    [sizeChanger addGestureRecognizer:sizePan];

    UITapGestureRecognizer *sizeDoubleTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(sizeChangeDoubleTap:)];
    sizeDoubleTap.numberOfTapsRequired = 2;
    [sizeChanger addGestureRecognizer:sizeDoubleTap];

    UILongPressGestureRecognizer *sizeLongPress = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(sizeChangeLongPressAction:)];
    [sizeChanger addGestureRecognizer:sizeLongPress];

    // Subview order (matches original exactly)
    [titleBar addSubview:sizeChanger];
    [titleBar addSubview:closeBtn];
    [titleBar addSubview:maxBtn];
    [titleBar addSubview:minBtn];
    [titleBar addSubview:label];

    [self addSubview:mainView];
    [self addSubview:titleBar];

    // Constraints for mainView (original uses: top=titleBarHeight, left=0, right=0, bottom=0)
    CGFloat titleH = theme.titleBarHeight;
    [self addConstraint:[NSLayoutConstraint constraintWithItem:mainView attribute:NSLayoutAttributeTop
        relatedBy:NSLayoutRelationEqual toItem:self attribute:NSLayoutAttributeTop multiplier:1 constant:titleH]];
    [self addConstraint:[NSLayoutConstraint constraintWithItem:mainView attribute:NSLayoutAttributeLeft
        relatedBy:NSLayoutRelationEqual toItem:self attribute:NSLayoutAttributeLeft multiplier:1 constant:0]];
    [self addConstraint:[NSLayoutConstraint constraintWithItem:mainView attribute:NSLayoutAttributeRight
        relatedBy:NSLayoutRelationEqual toItem:self attribute:NSLayoutAttributeRight multiplier:1 constant:0]];
    [self addConstraint:[NSLayoutConstraint constraintWithItem:mainView attribute:NSLayoutAttributeBottom
        relatedBy:NSLayoutRelationEqual toItem:self attribute:NSLayoutAttributeBottom multiplier:1 constant:0]];

    return self;
}

- (instancetype)initWithContentView:(UIView *)contentView identifier:(NSString *)identifier scene:(FBScene *)scene {
    self = [self init];
    if (!self) return nil;

    self.bundleIdentifier = identifier;
    self.contentView = contentView;
    self.scene = scene;
    UIViewController *controller = nil; UIView *native = mw_keyboard_scene_view(scene, [self contentViewFrame].size, &controller);
    if (native) {
        self.sceneViewController = controller;
        self.contentView = native;
        if ([contentView respondsToSelector:@selector(invalidate)]) [(id)contentView invalidate];
    }
    [self applyHostOrientation];

    [self.mainView addSubview:self.contentView];

    CGRect cvFrame = [self contentViewFrame];
    CGFloat titleH = [MWThemeManager sharedInstance].titleBarHeight;

    if ([self contentViewOrientation] == 1) {
        self.frame = CGRectMake(0, 100, cvFrame.size.width * 0.5, cvFrame.size.height * 0.5 + titleH);
    } else {
        self.frame = CGRectMake(0, 100, cvFrame.size.height * 0.5, cvFrame.size.width * 0.5 + titleH);
    }

    return self;
}

#pragma mark - Content View Geometry

// An iPhone app keeps its buffer in the panel's own (portrait) orientation and turns its content inside it; an iPad
// app gets a buffer that already is in the interface orientation. SpringBoard tells the two apart by the scene's
// interfaceOrientationMode (-[SBDeviceApplicationSceneView _sceneDrivesOwnRotation]: mode 100) and, for the first
// kind, puts the host view into a counter rotation view: bounds = the reference (portrait) size, transform =
// SBTransformFromOrientationToOrientation(orientation, portrait). The stock tweak never needed that because its
// host window stayed portrait as well. On a phone whose SpringBoard scene turns with the display (the unfolded
// Duo) the host window turns, so the content has to be turned back the same way.
// SpringBoard keeps the interface orientation of the scenes it shows itself in step with the display. A scene shown
// in a window here is outside of that: it keeps the orientation it had when it was last on screen - an app left
// in portrait stays portrait inside a window on a landscape display (iPad, unfolded Duo). So the window tells its
// scene the orientation SpringBoard's interface has, when it is made and whenever that changes (followContentOrientation).
// An app that does not support that orientation is left as it is.
- (BOOL)applyHostOrientation {
    if (!self.scene || ![MWPassthroughWindow followsSceneRotation]) return NO;
    @try {
        NSInteger want = [MWPassthroughWindow systemInterfaceOrientation];      // (a window scene's own interfaceOrientation is not it: 1 on the Duo while SpringBoard shows landscape)
        id settings = [self.scene settings];
        if (want < 1 || want > 4 || ![settings respondsToSelector:@selector(interfaceOrientation)] || [settings interfaceOrientation] == want) return NO;
        id client = [self.scene respondsToSelector:@selector(clientSettings)] ? [self.scene clientSettings] : nil;
        if ([client respondsToSelector:@selector(supportedInterfaceOrientations)]) {
            NSUInteger mask = [client supportedInterfaceOrientations];
            if (mask && !(mask & (1u << want))) return NO;
        }
        id mutableSettings = [settings mutableCopy];
        if (![mutableSettings respondsToSelector:@selector(setInterfaceOrientation:)]) return NO;
        [mutableSettings setInterfaceOrientation:want];
        if ([self.scene respondsToSelector:@selector(updateSettings:withTransitionContext:)])
            [self.scene updateSettings:mutableSettings withTransitionContext:nil];
        else if ([self.scene respondsToSelector:@selector(updateSettings:withTransitionContext:completion:)])
            [self.scene updateSettings:mutableSettings withTransitionContext:nil completion:nil];
        else return NO;
        return YES;
    } @catch (NSException *e) {}
    return NO;
}

- (BOOL)contentIsCounterRotated {
    if (!self.scene || ![MWPassthroughWindow followsSceneRotation]) return NO;
    @try {
        id settings = [self.scene settings];
        if ([settings respondsToSelector:@selector(interfaceOrientationMode)]) return [settings interfaceOrientationMode] == 100;
    } @catch (NSException *e) {}
    return NO;
}

- (NSUInteger)contentViewOrientation {
    if (!self.scene) return 1;
    @try {
        // what the app really draws (an app may refuse the orientation it was asked for)
        if ([self contentIsCounterRotated] && [self.scene respondsToSelector:@selector(clientSettings)]) {
            id client = [self.scene clientSettings];
            if ([client respondsToSelector:@selector(interfaceOrientation)]) {
                NSInteger o = [client interfaceOrientation];
                if (o >= 1 && o <= 4) return (NSUInteger)o;
            }
        }
    } @catch (NSException *e) {}
    @try {
        if ([self.scene respondsToSelector:@selector(settings)]) {
            id settings = [self.scene settings];
            if ([settings respondsToSelector:@selector(interfaceOrientation)]) {
                NSInvocation *inv = [NSInvocation invocationWithMethodSignature:
                    [settings methodSignatureForSelector:@selector(interfaceOrientation)]];
                [inv setSelector:@selector(interfaceOrientation)];
                [inv setTarget:settings];
                [inv invoke];
                NSInteger val = 0;
                [inv getReturnValue:&val];
                return (NSUInteger)val;
            }
        }
    } @catch (NSException *e) {}
    return 1;
}

- (CGRect)contentViewFrame {
    if (!self.scene) return [MWPassthroughWindow screenBoundsForView:self];
    @try {
        if ([self.scene respondsToSelector:@selector(settings)]) {
            id settings = [self.scene settings];
            if ([settings respondsToSelector:@selector(frame)]) {
                NSInvocation *inv = [NSInvocation invocationWithMethodSignature:
                    [settings methodSignatureForSelector:@selector(frame)]];
                [inv setSelector:@selector(frame)];
                [inv setTarget:settings];
                [inv invoke];
                CGRect frame;
                [inv getReturnValue:&frame];
                if (frame.size.width > 0 && frame.size.height > 0) return frame;
            }
        }
    } @catch (NSException *e) {}
    return [MWPassthroughWindow screenBoundsForView:self];
}

- (void)updateContentViewFrame:(CGRect)frame {
    if (!self.scene) return;
    @try {
        id mutableSettings = nil;
        if ([self.scene respondsToSelector:@selector(mutableSettings)])
            mutableSettings = [self.scene mutableSettings];
        if (!mutableSettings) return;

        if ([mutableSettings respondsToSelector:@selector(setFrame:)]) {
            NSInvocation *inv = [NSInvocation invocationWithMethodSignature:
                [mutableSettings methodSignatureForSelector:@selector(setFrame:)]];
            [inv setSelector:@selector(setFrame:)];
            [inv setTarget:mutableSettings];
            [inv setArgument:&frame atIndex:2];
            [inv invoke];
        }

        if ([self.scene respondsToSelector:@selector(updateSettings:withTransitionContext:completion:)])
            [self.scene updateSettings:mutableSettings withTransitionContext:nil completion:nil];
    } @catch (NSException *e) {}
}

#pragma mark - Layout (matches original - uses scaling transform)

// The buttons stand in the middle of the bar's height, and the name in the middle of the window - or, where that would bring it
// under the buttons, between them and the resize handle. (The frames of the theme made the name begin below the third button.)
- (void)layoutTitleBar {
    if (!self.isOpen) return;
    CGSize bar = self.titleBar.bounds.size; CGFloat left = 0, right = bar.width;
    for (UIView *b in @[self.closeButton, self.minButton, self.maxButton, self.sizeChanger]) {
        CGPoint c = b.center; c.y = bar.height / 2; b.center = c; CGRect f = b.frame;
        if (c.x < bar.width / 2) left = MAX(left, CGRectGetMaxX(f)); else right = MIN(right, CGRectGetMinX(f));
    }
    CGFloat gap = 6, side = MAX(left, bar.width - right) + gap;
    self.titleLabel.frame = bar.width - 2 * side >= 60 ? CGRectMake(side, 0, bar.width - 2 * side, bar.height)
                                                       : CGRectMake(left + gap, 0, MAX(0, right - left - 2 * gap), bar.height);
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [self layoutTitleBar];

    NSDictionary *scalePrefs = [NSDictionary dictionaryWithContentsOfFile:SCALE_MODE_PLIST];
    NSUInteger orientation = [self contentViewOrientation];
    // The hosted scene is drawn at the size in its own settings. On an iPhone that is the portrait screen, as this
    // code always assumed; on an iPad (and on the unfolded Duo) it already follows the display's orientation and
    // need not be the main screen at all - so the scale comes from the scene's frame, not from UIScreen.
    CGRect sceneFrame = [self contentViewFrame];
    CGFloat shortSide = sceneFrame.size.width;
    CGFloat longSide = sceneFrame.size.height;

    BOOL scaleMode = NO;
    Class sbAppCtrl = NSClassFromString(@"SBApplicationController");
    if (sbAppCtrl && self.bundleIdentifier) {
        SBApplication *app = [[sbAppCtrl sharedInstance] applicationWithBundleIdentifier:self.bundleIdentifier];
        if ([app respondsToSelector:@selector(isMedusaCapable)] && [app isMedusaCapable]) {
            scaleMode = [scalePrefs[self.bundleIdentifier] boolValue];
        }
    }

    CGRect mainFrame = self.mainView.frame;
    self.laidOutOrientation = orientation;

    if ([self contentIsCounterRotated]) {
        // the buffer has the reference size and is turned so that what the app draws for `orientation` stands
        // upright in this window: portrait 0, upside down 180, landscape right (3) -90, landscape left (4) +90 degrees
        BOOL landscape = orientation >= 3;
        CGFloat angle = orientation == 4 ? M_PI_2 : orientation == 3 ? -M_PI_2 : orientation == 2 ? M_PI : 0;
        CGSize ref = sceneFrame.size;
        CGAffineTransform t = CGAffineTransformIdentity;
        if (scaleMode) {
            ref = landscape ? CGSizeMake(mainFrame.size.height, mainFrame.size.width) : mainFrame.size;
            [self updateContentViewFrame:CGRectMake(0, 0, ref.width, ref.height)];
        } else if (ref.width > 0 && ref.height > 0) {
            t = CGAffineTransformMakeScale(mainFrame.size.width / (landscape ? ref.height : ref.width),
                                           mainFrame.size.height / (landscape ? ref.width : ref.height));
        }
        self.contentView.transform = CGAffineTransformIdentity;
        self.contentView.bounds = CGRectMake(0, 0, ref.width, ref.height);
        self.contentView.center = CGPointMake(mainFrame.size.width / 2, mainFrame.size.height / 2);
        self.contentView.transform = CGAffineTransformRotate(t, angle);       // turned first, then scaled along the window's axes
        for (UIView *host in self.contentView.subviews) host.frame = CGRectMake(0, 0, ref.width, ref.height);
        return;
    }

    if (scaleMode) {
        self.contentView.transform = CGAffineTransformIdentity;
        CGRect cvf = self.contentView.frame;
        self.contentView.frame = CGRectMake(0, 0, cvf.size.width, cvf.size.height);
        if (orientation == 1)
            [self updateContentViewFrame:CGRectMake(0, 0, mainFrame.size.width, mainFrame.size.height)];
        else
            [self updateContentViewFrame:CGRectMake(0, 0, mainFrame.size.height, mainFrame.size.width)];
    } else {
        CGFloat scaleX, scaleY;
        if (orientation <= 2) {
            scaleX = mainFrame.size.width / shortSide;
            scaleY = mainFrame.size.height / longSide;
        } else {
            scaleX = mainFrame.size.width / longSide;
            scaleY = mainFrame.size.height / shortSide;
        }

        self.contentView.transform = CGAffineTransformMakeScale(scaleX, scaleY);

        CGRect cvFrame = [self contentViewFrame];
        if (orientation <= 2)
            self.contentView.frame = CGRectMake(cvFrame.origin.x, cvFrame.origin.y, cvFrame.size.width, cvFrame.size.height);
        else
            self.contentView.frame = CGRectMake(cvFrame.origin.x, cvFrame.origin.y, cvFrame.size.height, cvFrame.size.width);
    }
}

// Called once a second where the host window turns with the display: the display has another orientation now (the
// device was turned or unfolded), or the app answered the orientation it was asked for only after the window was made.
- (void)followContentOrientation {
    if (!self.scene || !self.laidOutOrientation || ![MWPassthroughWindow followsSceneRotation]) return;
    [self applyHostOrientation];
    NSUInteger orientation = [self contentViewOrientation];
    if (orientation == self.laidOutOrientation) return;
    if ((orientation >= 3) != (self.laidOutOrientation >= 3) && CGAffineTransformIsIdentity(self.transform)) {
        CGRect f = self.frame, m = self.mainView.frame;          // the content area changes between upright and lying
        self.frame = CGRectMake(f.origin.x, f.origin.y, f.size.width - m.size.width + m.size.height, f.size.height - m.size.height + m.size.width);
    }
    [self setNeedsLayout];
    [self layoutIfNeeded];
}

#pragma mark - Layer Updates

- (void)updateLayers {
    if (self.sceneViewController) return;          // SpringBoard's own view keeps its layers up to date itself
    if (!self.isOpen) return;
    if (!self.scene) return;

    for (UIView *sub in [self.contentView subviews]) {
        [sub removeFromSuperview];
    }

    if (![self.scene respondsToSelector:@selector(layerManager)]) return;
    id layerManager = [self.scene layerManager];
    NSArray *layers = [layerManager layers];
    if (!layers) return;
    if (![self.contentView respondsToSelector:@selector(_createHostViewForLayer:)]) return;
    static MWPassthroughWindow *kbWindow = nil;
    BOOL keyboard = NO;

    for (id layer in layers) {
        UIView *hostView = [(id)self.contentView _createHostViewForLayer:layer];
        if (!hostView) continue;

        NSString *className = NSStringFromClass([hostView class]);

        if ([className isEqualToString:@"_UIExternalSceneLayerHostView"] || [className containsString:@"Keyboard"]) {
            keyboard = YES;
            NSLog(@"[MilkyWay] keyboard layer of %@ in a %@", self.bundleIdentifier, className);
            if (!kbWindow) {
                kbWindow = [[MWPassthroughWindow alloc] initWithNoRotation];
                kbWindow.frame = [MWPassthroughWindow screenBoundsForView:kbWindow];
                kbWindow.backgroundColor = [UIColor clearColor];
                kbWindow.windowLevel = UIWindowLevelAlert + 1000;
                kbWindow.hidden = NO;
            }
            for (UIView *sub in kbWindow.subviews) {
                [sub removeFromSuperview];
            }
            kbWindow.hidden = NO;
            hostView.frame = kbWindow.bounds;
            [kbWindow addSubview:hostView];
            self.showsKeyboard = YES;
        } else {
            hostView.frame = self.contentView.frame;
            [self.contentView addSubview:hostView];
        }
    }
    if (!keyboard && self.showsKeyboard) {         // it has gone: nothing of it stays over the screen
        self.showsKeyboard = NO;
        for (UIView *sub in [kbWindow.subviews copy]) [sub removeFromSuperview];
        kbWindow.hidden = YES;
    }
    [self layoutSubviews];
}

#pragma mark - Title Bar Drag (matches original exactly)

- (void)titleBarPanAction:(UIPanGestureRecognizer *)gesture {
    if (gesture.state == UIGestureRecognizerStateBegan) {
        CGPoint loc = [gesture locationInView:self.superview];
        CGPoint center = self.center;
        self.offset = CGPointMake(loc.x - center.x, loc.y - center.y);
        [self.superview bringSubviewToFront:self];
    }
    CGPoint loc = [gesture locationInView:self.superview];
    self.center = CGPointMake(loc.x - self.offset.x, loc.y - self.offset.y);
}

- (void)titleBarTapAction:(UITapGestureRecognizer *)gesture {
    [self.superview bringSubviewToFront:self];
}

#pragma mark - Size Change (matches original)

- (void)sizeChangePan:(UIPanGestureRecognizer *)gesture {
    if (gesture.state == UIGestureRecognizerStateBegan) {
        self.prevPos = [gesture locationInView:self];
        self.oldFrame = self.frame;
    }

    CGPoint current = [gesture locationInView:self];
    CGFloat dx = current.x - self.prevPos.x;
    CGFloat dy;

    if (self.isAspectLock) {
        CGRect cvFrame = [self contentViewFrame];
        NSUInteger orient = [self contentViewOrientation];
        CGFloat ratio = (orient == 1) ? (cvFrame.size.height / cvFrame.size.width)
                                      : (cvFrame.size.width / cvFrame.size.height);
        dy = ratio * dx;
    } else {
        dy = current.y - self.prevPos.y;
    }

    CGRect old = self.oldFrame;
    self.frame = CGRectMake(old.origin.x, old.origin.y, old.size.width + dx, old.size.height + (CGFloat)((float)dy));
    self.oldFrame = self.frame;
    self.prevPos = [gesture locationInView:self];
    [self.superview bringSubviewToFront:self];
    [self layoutSubviews];
}

- (void)sizeChangeDoubleTap:(UITapGestureRecognizer *)gesture {
    NSUInteger orient = [self contentViewOrientation];
    CGRect cvFrame = [self contentViewFrame];
    CGFloat targetW = (orient == 1) ? cvFrame.size.width : cvFrame.size.height;
    CGFloat targetH = (orient == 1) ? cvFrame.size.height : cvFrame.size.width;
    CGFloat titleH = [MWThemeManager sharedInstance].titleBarHeight;

    [UIView animateWithDuration:0.2 delay:0 options:0 animations:^{
        self.frame = CGRectMake(self.frame.origin.x, self.frame.origin.y, targetW, targetH + titleH);
    } completion:^(BOOL finished) {
        [self layoutSubviews];
    }];

    if (self.isAspectLock) {
        self.sizeChanger.backgroundColor = [UIColor clearColor];
        self.sizeChanger.layer.borderWidth = 2;
        self.isAspectLock = NO;
    } else {
        self.sizeChanger.backgroundColor = [MWThemeManager sharedInstance].stretchButtonColor;
        self.sizeChanger.layer.borderWidth = 0;
        self.isAspectLock = YES;
    }
}

- (void)sizeChangeLongPressAction:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state == UIGestureRecognizerStateBegan) {
        UIDeviceOrientation orient = [UIDevice currentDevice].orientation;
        if (orient == UIDeviceOrientationPortrait)
            self.transform = CGAffineTransformIdentity;
        else if (orient == UIDeviceOrientationLandscapeLeft)
            self.transform = CGAffineTransformMakeRotation(270 * M_PI / 180.0);
    }
}

#pragma mark - Close Button (invalidate container before removal)

- (void)closeButtonAction:(id)sender {
    // Release assertions
    if (self.foregroundAssertion) {
        if ([self.foregroundAssertion respondsToSelector:@selector(invalidate)])
            [self.foregroundAssertion invalidate];
        self.foregroundAssertion = nil;
    }
    if (self.processAssertion) {
        if ([self.processAssertion respondsToSelector:@selector(invalidate)])
            [self.processAssertion invalidate];
        self.processAssertion = nil;
    }
    // Note: static assertion dict cleaned up by Tweak.x _didExitWithContext hook

    mw_keyboard_detach(self.bundleIdentifier);

    // Stop keep-alive timer
    [MWSceneHelper stopKeepAliveForBundleID:self.bundleIdentifier];

    NSString *sceneID = [self.scene identifier];
    if (sceneID) {
        [[MWBackgrounderManager sharedInstance] setForegroundSceneID:sceneID enabled:NO];
        [MWSceneHelper sleepScene:self.bundleIdentifier];
    }
    [MWPassthroughWindow removeWindowedId:self.bundleIdentifier];

    // Invalidate the container to prevent dealloc crash
    if ([self.contentView respondsToSelector:@selector(invalidate)]) {
        [(id)self.contentView invalidate];
    }

    if ([self.sceneViewController respondsToSelector:@selector(invalidate)]) [(id)self.sceneViewController invalidate];
    self.sceneViewController = nil;

    [self.contentView removeFromSuperview];
    [self removeFromSuperview];
}

#pragma mark - Min Button (matches original animation blocks)

- (void)minButtonAction:(id)sender {
    MWThemeManager *theme = [MWThemeManager sharedInstance];

    if (self.isOpen) {
        self.prevFrame = self.frame;
        self.saveTitleLabelFrame = self.titleLabel.frame;
        self.saveMinButtonFrame = self.minButton.frame;

        [UIView animateWithDuration:0.2 delay:0 options:0 animations:^{
            self.layer.borderWidth = 1;
            CGRect f = self.frame;
            self.frame = CGRectMake(f.origin.x, f.origin.y, 100, theme.titleBarHeight);
            self.minButton.frame = CGRectMake(0, 0, 100, 24);
            self.titleLabel.frame = CGRectMake(0, 0, 100, 24);
            self.minButton.backgroundColor = theme.titleBarColor;
        } completion:^(BOOL finished) {
            self.layer.borderWidth = 0;
            [self layoutSubviews];
        }];
        self.isOpen = NO;
    } else {
        [UIView animateWithDuration:0.2 delay:0 options:0 animations:^{
            self.layer.borderWidth = 1;
            CGRect f = self.frame;
            CGRect pf = self.prevFrame;
            self.frame = CGRectMake(f.origin.x, f.origin.y, pf.size.width, pf.size.height);
            self.minButton.frame = self.saveMinButtonFrame;
            self.titleLabel.frame = self.saveTitleLabelFrame;
            self.minButton.backgroundColor = theme.minButtonColor;
        } completion:^(BOOL finished) {
            self.layer.borderWidth = 0;
            [self layoutSubviews];
        }];
        self.isOpen = YES;
    }
}

#pragma mark - Max Button (matches original - fullscreen)

- (void)maxButtonAction:(id)sender {
    [UIView animateWithDuration:0.2 delay:0 options:0 animations:^{
        self.frame = [MWPassthroughWindow screenBoundsForView:self];
    } completion:^(BOOL finished) {
        [self layoutSubviews];
    }];
}

@end
