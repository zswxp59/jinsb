//
// Created by ren7995 on 2021-04-25 12:49:32
// Copyright (c) 2021 ren7995. All rights reserved.
//

#import "Shared.h"
#import "../Manager/ARITweakManager.h"
#import "../Manager/ARIEditManager.h"
#import "../UI/Label/ARILabelView.h"
#import "../UI/Label/ARIPageLabelView.h"
#import "../UI/Label/ARIWelcomeLabelView.h"
#import "../UI/ARIBackgroundView.h"

static BOOL didLaunchSB = NO;

// jinsb: a label or background that an earlier run of the tweak left in this icon list (its process is gone, the
// view is not) must go before this run adds its own, or the two are drawn on top of each other.
static void ARIRemoveLeftovers(UIView *container, Class cls, UIView *keep) {
#ifdef RL_TWEAK_H
	for(UIView *view in [container.subviews copy]) {
		if(view != keep && [view isKindOfClass:cls]) [view removeFromSuperview];
	}
#endif
}

static BOOL ARINativeLayout(void) { return [ARITweakManager usesNativeLayout]; }

@interface SBHDefaultIconListLayoutProvider : NSObject
- (SBIconListFlowExtendedLayout *)layoutForIconLocation:(NSString *)location;
@end

%hook SBIconListView
%property (nonatomic, strong) ARILabelView *_atriaPageLabel;
%property (nonatomic, strong) ARIBackgroundView *_atriaBackground;
%property (nonatomic, strong) UITapGestureRecognizer *_atriaTap;
%property (nonatomic, strong) SBIconListFlowExtendedLayout *_atriaCachedLayout;
%property (nonatomic, strong) SBIconListFlowExtendedLayout *_originalLayout;
%property (nonatomic, assign) BOOL _atriaNeedsLayout;
%property (nonatomic, strong) id _atriaStockProvider;
%property (nonatomic, strong) id _atriaNativeProvider;
%property (nonatomic, strong) NSString *_atriaLayoutSignature;

%new
- (void)_atriaBeginEditing {
	[[ARIEditManager sharedInstance] presentEditAlert];
}

- (void)layoutIconsNow {
	if(ARINativeLayout()) {
		// (the layout is only rebuilt when something it depends on has changed - see _atriaEnsureNativeLayout)
		[self _atriaEnsureNativeLayout];
	} else {
		self._atriaNeedsLayout = YES;
	}
	%orig;
}

// jinsb: every hooked call is answered by another process, and SpringBoard asks an icon list for its layout
// thousands of times while icons are dragged. So instead of hooking -layout (and the layout provider), the list gets a
// layout provider of SpringBoard's own kind, SBHCustomIconListLayoutProvider, that hands out Atria's layout for the
// list's location and the stock provider's layouts for every other location. SpringBoard then runs on its own.
%new
- (void)_atriaEnsureNativeLayout {
	ARITweakManager *manager = [ARITweakManager sharedInstance];
	NSString *location = self.iconLocation;
	BOOL root = IsLocationRoot(location), dock = IsLocationDock(location);
	if(!root && !dock) {
		[self _atriaApplyLabels:location];
		return;
	}
	[manager noteListView:self];

	Class customClass = objc_getClass("SBHCustomIconListLayoutProvider");
	id provider = self.layoutProvider;
	// The stock provider: what the list has when it is not Atria's (SpringBoard hands a new one out when the screen
	// type changes); after a restart of the tweak the list still has Atria's, the stock one is its folder view's.
	id stock = self._atriaStockProvider;
	if(provider && ![provider isKindOfClass:customClass]) {
		if(stock != provider) { stock = provider; self._atriaStockProvider = provider; }
	} else if(!stock) {
		stock = [[manager rootFolderViewContaining:self] listLayoutProvider];
		if(!stock || [stock isKindOfClass:customClass]) return;
		self._atriaStockProvider = stock;
	}

	SBIconListFlowExtendedLayout *stockLayout = [stock layoutForIconLocation:location];
	if(![stockLayout respondsToSelector:@selector(layoutConfiguration)]) return;

	SBIconListModel *model = [self model];
	if(!model._atriaLocation) model._atriaLocation = location;
	[manager.listViewModelMap setObject:self forKey:model];

	// (the model's count: asking the view for its icons would fetch every one of them)
	BOOL empty = [model respondsToSelector:@selector(numberOfIcons)] ? [model numberOfIcons] == 0 : [self.icons count] == 0;
	NSString *signature = [NSString stringWithFormat:@"%p %@ %lu %@ %d", stockLayout, location,
		(unsigned long)manager.settingsGeneration, [manager prefixForListView:self], (int)empty];
	if(!self._atriaNeedsLayout && [self._atriaLayoutSignature isEqualToString:signature] && (dock || provider == self._atriaNativeProvider)) return;

	self._originalLayout = stockLayout;
	[self _atriaUpdateLayoutCache];
	[model _atriaUpdateModelGridSizes];
	self._atriaNeedsLayout = NO;
	self._atriaLayoutSignature = signature;
	if(dock) return;      // the dock's own configuration was changed in place

	id cached = self._atriaCachedLayout;
	if(!cached || cached == stockLayout) return;
	NSMutableDictionary *layouts = [[manager layoutsOfProvider:stock] mutableCopy] ?: [NSMutableDictionary new];
	layouts[location] = cached;
	id native = [[customClass alloc] initWithListLayouts:layouts defaultLayout:stockLayout];
	if(!native) return;
	self._atriaNativeProvider = native;
	[self setLayoutProvider:native];
	if([ARITweakManager usesNativeLabels]) [self _atriaRefreshLabels];
}

// jinsb: icon names in folders and in the App Library. Their layout says whether names are shown, so SpringBoard is told
// once per list; a hook on every icon made the pages stutter (issue #110). The home screen's own layout: _atriaUpdateLayoutCache.
%new
- (void)_atriaApplyLabels:(NSString *)location {
	if(![ARITweakManager usesNativeLabels]) return;
	NSString *key = IsLocationFolder(location) ? @"hideLabelsFolders" : (IsLocationAppLibrary(location) || IsLocationAppLibraryPod(location)) ? @"hideLabelsAppLibrary" : nil;
	if(!key) return;
	static NSMapTable *done;
	if(!done) done = [NSMapTable weakToStrongObjectsMapTable];
	ARITweakManager *manager = [ARITweakManager sharedInstance];
	NSNumber *generation = @(manager.settingsGeneration);
	if([[done objectForKey:self] isEqual:generation]) return;
	[done setObject:generation forKey:self];
	SBIconListFlowExtendedLayout *layout = self.layout;
	if(![layout respondsToSelector:@selector(layoutConfiguration)]) return;
	SBIconListGridLayoutConfiguration *config = layout.layoutConfiguration;
	BOOL show = ![manager boolValueForKey:key];
	if(config.showsLabels != show) config.showsLabels = show;
	[self _atriaRefreshLabels];
}

// The icons that are already there
%new
- (void)_atriaRefreshLabels {
	Class iconClass = objc_getClass("SBIconView");
	for(UIView *view in self.subviews) {
		if(![view isKindOfClass:iconClass]) continue;
		[(SBIconView *)view _updateLabelArea];
		[(SBIconView *)view _updateLabel];
	}
}

%new
- (void)_atriaUpdateLayoutCache {
	ARITweakManager *manager = [ARITweakManager sharedInstance];
	SBIconListFlowExtendedLayout *orig = self._originalLayout;
	if(![orig respondsToSelector:@selector(layoutConfiguration)]) {
		self._atriaCachedLayout = nil;
		return;
	}

	// Update layout
	if(IconListIsRoot(self)) {
		// Don't update layout if there are 0 icons
		// This helps prevent unnecessary work, and additionally prevents issues related to the page reordering view
		if([self.icons count] == 0) return;

		// Checks if the icon list is actually in the root views - of its own home screen (iPhone Duo has one per display)
		SBRootFolderView *ownRootFolderView = [manager rootFolderViewContaining:self] ?: [manager rootFolderView];
		BOOL isInRootViews = [ownRootFolderView.iconListViews containsObject:self];
		BOOL isFirstIconList = [ownRootFolderView firstIconListView] == self;
		BOOL showPageLabel = (isFirstIconList && [manager boolValueForKey:@"showWelcome"]) || (isInRootViews && [manager boolValueForKey:@"showPageLabels"]);

		// Add tap gesture if we didn't already. Do this here to enable/disable dynamically
		if(!self._atriaTap && ![manager boolValueForKey:@"disableTapGesture"]) {
			self._atriaTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(_atriaBeginEditing)];
			[self._atriaTap setNumberOfTapsRequired:3];
			[self addGestureRecognizer:self._atriaTap];
		} else if(self._atriaTap && [manager boolValueForKey:@"disableTapGesture"]) {
			[self removeGestureRecognizer:self._atriaTap];
			self._atriaTap = nil;
		}

		// Per-page layout requires copying this object
		SBIconListGridLayoutConfiguration *config = [orig.layoutConfiguration copy];

		NSUInteger cols = [manager intValueForKey:@"hs_columns" forListView:self];
		NSUInteger rows = [manager intValueForKey:@"hs_rows" forListView:self];

		if([ARITweakManager usesNativeLabels] && [manager boolValueForKey:@"hideLabels"]) config.showsLabels = NO;

		// Set number of columns/rows, inverting for landscape
		// (landscape gets them inverted unless this display keeps its portrait grid there - iPhone Duo inner display)
		[manager setColumns:cols rows:rows onConfiguration:config stockFrom:orig.layoutConfiguration];

		// Offset moves the whole page
		CGFloat topOffset = [manager floatValueForKey:@"hs_offset_top" forListView:self];
		CGFloat leftOffset = [manager floatValueForKey:@"hs_offset_left" forListView:self];

		// Insets
		CGFloat topInset = [manager floatValueForKey:@"hs_inset_top" forListView:self];
		CGFloat bottomInset = [manager floatValueForKey:@"hs_inset_bottom" forListView:self];
		CGFloat leftInset = [manager floatValueForKey:@"hs_inset_left" forListView:self];
		CGFloat rightInset = [manager floatValueForKey:@"hs_inset_right" forListView:self];

		// Spacing is actually just inset adjustments that give the use the illusion of change
		CGFloat spaceX = [manager floatValueForKey:@"hs_spacing_x" forListView:self];
		CGFloat spaceY = [manager floatValueForKey:@"hs_spacing_y" forListView:self];

		// Add spacing for page label
		if(showPageLabel) topInset += 60;

		// Set layout insets
		UIEdgeInsets origPortrait = config.portraitLayoutInsets;
		UIEdgeInsets portraitInsets = UIEdgeInsetsMake(
			origPortrait.top + topInset + topOffset,
			origPortrait.left + leftInset + leftOffset,
			origPortrait.bottom + bottomInset - topOffset,
			origPortrait.right + rightInset - leftOffset
		);
		// Make final insets with adjustments for icon spacing
		[config setPortraitLayoutInsets:UIEdgeInsetsMake(
			portraitInsets.top - spaceY / 2,
			portraitInsets.left - spaceX / 2,
			portraitInsets.bottom - spaceY / 2,
			portraitInsets.right - spaceX / 2
		)];

		// Landscape insets
		UIEdgeInsets origLandscape = config.landscapeLayoutInsets;
		UIEdgeInsets landscapeInsets = UIEdgeInsetsMake(
			origLandscape.top + topInset + topOffset,
			origLandscape.left + leftInset + leftOffset,
			origLandscape.bottom + bottomInset - topOffset,
			origLandscape.right + rightInset - leftOffset
		);
		[config setLandscapeLayoutInsets:UIEdgeInsetsMake(
			landscapeInsets.top - spaceY / 2,
			landscapeInsets.left - spaceX / 2,
			landscapeInsets.bottom - spaceY / 2,
			landscapeInsets.right - spaceX / 2
		)];

		// Update background
		if(!(isInRootViews && [manager boolValueForKey:@"showBackground"])) {
			// Remove background if not needed
			if(self._atriaBackground) {
				[self._atriaBackground removeFromSuperview];
				self._atriaBackground = nil;
			}
		} else {
			// Create background
			if(!self._atriaBackground) self._atriaBackground = [[ARIBackgroundView alloc] init];
			// Insert subview at index 0
			if(!self._atriaBackground.superview) {
				ARIRemoveLeftovers(self, [ARIBackgroundView class], self._atriaBackground);
				[self insertSubview:self._atriaBackground atIndex:0];
			}
			else [self sendSubviewToBack:self._atriaBackground];

			self._atriaBackground.portraitLayoutGuide = portraitInsets;
			self._atriaBackground.landscapeLayoutGuide = landscapeInsets;
			[self._atriaBackground updateView];
		}

		// Update page label
		if(!showPageLabel) {
			// Remove page label if not needed
			if(self._atriaPageLabel) {
				[self._atriaPageLabel removeFromSuperview];
				self._atriaPageLabel = nil;
			}
		} else {
			// Create label if needed
			if(!self._atriaPageLabel) {
				if (isFirstIconList) self._atriaPageLabel = [[ARIWelcomeLabelView alloc] init];
				else self._atriaPageLabel = [[ARIPageLabelView alloc] init];
			}
			// Add to superview and add inital anchors
			// The dynamic label will constrain itself
			if(!self._atriaPageLabel.superview) {
				ARIRemoveLeftovers(self, [ARILabelView class], self._atriaPageLabel);
				[self addSubview:self._atriaPageLabel];
			}

			self._atriaPageLabel.portraitOrigin = CGPointMake(portraitInsets.left, origPortrait.top);
			self._atriaPageLabel.landscapeOrigin = CGPointMake(landscapeInsets.left, origLandscape.top);;
			[self._atriaPageLabel updateView];
		}

		// Create a new flow layout with our modified (and copied) configuration
		// layoutConfiguration is readonly on SBIconListFlowExtendedLayout
		if([manager firmwareVersion] >= 14) {
			self._atriaCachedLayout = [[objc_getClass("SBIconListFlowExtendedLayout") alloc] initWithLayoutConfiguration:config];
		} else {
			// SBIconListFlowExtendedLayout does not exist on 13
			self._atriaCachedLayout = [[objc_getClass("SBIconListFlowLayout") alloc] initWithLayoutConfiguration:config];
		}
	} else if(IconListIsDock(self)) {
		SBIconListGridLayoutConfiguration *config = orig.layoutConfiguration;

		NSUInteger cols = [manager intValueForKey:@"dock_columns"];
		NSUInteger rows = [manager intValueForKey:@"dock_rows"];

		// Disable dock
		if([manager boolValueForKey:@"disableDock"]) cols = rows = 0;

		[manager setColumns:cols rows:rows onConfiguration:config stockFrom:config];

		if([manager firmwareVersion] >= 14) {
			self.additionalLayoutInsets = UIEdgeInsetsMake(
				[manager floatValueForKey:@"dock_inset_top"],
				[manager floatValueForKey:@"dock_inset_left"],
				[manager floatValueForKey:@"dock_inset_bottom"],
				[manager floatValueForKey:@"dock_inset_right"]
			);
		} else {
			CGFloat spaceX = [manager floatValueForKey:@"dock_spacing_x"];
			CGFloat spaceY = [manager floatValueForKey:@"dock_spacing_y"];

			self.layoutInsets = UIEdgeInsetsMake(
				[manager floatValueForKey:@"dock_inset_top"] - spaceY / 2,
				[manager floatValueForKey:@"dock_inset_left"] - spaceX / 2,
				[manager floatValueForKey:@"dock_inset_bottom"] - spaceY / 2,
				[manager floatValueForKey:@"dock_inset_right"] - spaceX / 2
			);
		}

		// We don't need to copy our grid config for dock, so set it
		// to the original object now that we've modified the layout.
		self._atriaCachedLayout = orig;
	}
}

- (BOOL)automaticallyAdjustsLayoutMetricsToFit {
	// automaticallyAdjustsLayoutMetricsToFit makes the icons auto scale
	// and automatically lay themselves out. We don't want this.

	if(IconListIsRoot(self) || IconListIsDock(self)) return NO;
	return %orig;
}

%end

%hook SBIconController

- (void)viewWillAppear:(BOOL)animated {
	%orig;
	didLaunchSB = YES;
}

%end

// iOS 17+: SBIconController is no longer a view controller (see Helper.xm)
%group LaunchFlag17
%hook SBRootFolderController

- (void)viewWillAppear:(BOOL)animated {
	%orig;
	didLaunchSB = YES;
}

%end
%end

// The hook the native mode replaces (see _atriaEnsureNativeLayout)
%group ListLayoutHook
%hook SBIconListView

- (void)didAddIconView:(id)arg1 {
	%orig(arg1);
	// Once an icon has been added, update layout (the native mode looks at the number of icons itself)
	if(IconListIsRoot(self) && [self.icons count] == 1) self._atriaNeedsLayout = YES;
}

- (SBIconListFlowExtendedLayout *)layout {
	SBIconListFlowExtendedLayout *orig = %orig;
	// iOS 18+ Control Center ("Add a Control" gallery, module grid) reuses SBIconListView with its own layout class,
	// which has no layoutConfiguration: leave every such list view alone
	if(![orig respondsToSelector:@selector(layoutConfiguration)]) return orig;

	SBIconListModel *model = [self model];
	ARITweakManager *manager = [ARITweakManager sharedInstance];
 	if(!model._atriaLocation) model._atriaLocation = self.iconLocation;
 	[manager.listViewModelMap setObject:self forKey:model];
	[manager noteListView:self];

	if(self._originalLayout != orig || self._atriaNeedsLayout) {
		self._originalLayout = orig;
		[self _atriaUpdateLayoutCache];
		[model _atriaUpdateModelGridSizes];
		self._atriaNeedsLayout = NO;
	}

	return self._atriaCachedLayout ?: orig;
}

%end
%end

%group ProviderHook
// Layout provider hook
%hook SBHDefaultIconListLayoutProvider

- (SBIconListFlowExtendedLayout *)layoutForIconLocation:(NSString *)location {
	SBIconListFlowExtendedLayout *orig = %orig;
	if(![orig respondsToSelector:@selector(layoutConfiguration)]) return orig;
	// We override the original class for root, unless we are the subclass
	ARITweakManager *manager = [ARITweakManager sharedInstance];
	if(IsLocationRoot(location) && ![self isMemberOfClass:objc_getClass("ARIAppLibraryIconListLayoutProvider")]) {
		NSUInteger cols = [manager intValueForKey:@"hs_columns"];
		NSUInteger rows = [manager intValueForKey:@"hs_rows"];

		// By setting the cols and rows to 0x7F (127) after SpringBoard launches, it fixes a bug 
		// where icons would disappear before they scroll visually offscreen on iOS 14.
#ifndef RL_TWEAK_H
		if (didLaunchSB) cols = rows = 0x7F;
#endif
		// (jinsb: this configuration is shared with SpringBoard's own code, which is alone again when the app is
		// gone - with a 127 x 127 grid every icon of a page lands in one corner. It gets the real grid.)

		[manager setColumns:cols rows:rows onConfiguration:orig.layoutConfiguration stockFrom:orig.layoutConfiguration];
	} else if(IsLocationDock(location)) {
		// Fix dock layout. This is needed, do not remove!
		NSUInteger cols = [manager intValueForKey:@"dock_columns"];
		NSUInteger rows = [manager intValueForKey:@"dock_rows"];
		[manager setColumns:cols rows:rows onConfiguration:orig.layoutConfiguration stockFrom:orig.layoutConfiguration];
	}
	return orig;
}

%end
%end

// Only changes the dock's spacing, and SpringBoard asks every icon list for it all the time: installed when a dock
// spacing is set
%group DockSpacing
%hook SBIconListView

- (CGSize)iconSpacing {
	CGSize spacing = %orig;
	// This doesn't work on iOS 13
	ARITweakManager *manager = [ARITweakManager sharedInstance];
	if([manager firmwareVersion] >= 14 && IconListIsDock(self)) {
		CGFloat spaceX = [manager floatValueForKey:@"dock_spacing_x"];
		CGFloat spaceY = [manager floatValueForKey:@"dock_spacing_y"];
		// I divide by 2 to keep it consistent with behavior of root
		// Root icon spacing is managed by adjusting insets, since that is what works
		return CGSizeMake(spacing.width + spaceX / 2, spacing.height + spaceY / 2);
	}
	return spacing;
}

%end
%end

static BOOL ariSpacingHooked = NO;
extern "C" void ARIMainLayoutOptionalHooks(void) {
	ARITweakManager *manager = [ARITweakManager sharedInstance];
	if(!ariSpacingHooked && ([ARITweakManager installsEveryHook] || [manager floatValueForKey:@"dock_spacing_x"] != 0 || [manager floatValueForKey:@"dock_spacing_y"] != 0)) {
		ariSpacingHooked = YES;
		%init(DockSpacing);
	}
}

static void preferencesChanged() {
    [[ARITweakManager sharedInstance] invalidatePreferenceCache];
    [[ARITweakManager sharedInstance] updateLayoutForRoot:YES forDock:YES animated:YES];
}

%ctor {
	ARITweakManager *manager = [ARITweakManager sharedInstance];
	if([manager isEnabled] && [manager boolValueForKey:@"layoutEnabled"]) {
		NSLog(@"[Atria]: Loading hooks from %s", __FILE__);
		%init();
		if(![objc_getClass("SBIconController") isSubclassOfClass:[UIViewController class]]) {
			%init(LaunchFlag17);
		}
		[ARITweakManager registerOptionalHooks:ARIMainLayoutOptionalHooks];
		if(!ARINativeLayout()) {
			%init(ListLayoutHook);
			%init(ProviderHook);
		} else {
			// the tweak arrives while the home screen is already laid out: every home screen gets its layout now
			NSLog(@"[Atria]: native layout providers instead of the layout hooks");
			dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1.5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
				[[ARITweakManager sharedInstance] updateLayoutForRoot:YES forDock:YES animated:NO];
			});
		}

		CFNotificationCenterAddObserver(
			CFNotificationCenterGetDarwinNotifyCenter(),
			NULL,
			(CFNotificationCallback)preferencesChanged,
			(CFStringRef)@"me.lau.Atria/ReloadPrefs",
			NULL,
			CFNotificationSuspensionBehaviorDeliverImmediately
		);
	}
}
