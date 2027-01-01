//
// Created by ren7995 on 2021-04-25 12:49:37
// Copyright (c) 2021 ren7995. All rights reserved.
//

#import "Shared.h"
#import "../Manager/ARITweakManager.h"
#import "../Manager/ARIEditManager.h"

#include <objc/runtime.h>

@interface SBSApplicationShortcutIcon : NSObject
@end

@interface SBSApplicationShortcutItem : NSObject
@property (nonatomic, retain) NSString *type;
@property (nonatomic, copy) NSString *localizedTitle;
@property (nonatomic, copy) SBSApplicationShortcutIcon *icon;
@property (nonatomic, copy) NSString *bundleIdentifierToLaunch;
- (void)setIcon:(SBSApplicationShortcutIcon *)arg1;
@end

@interface SBSApplicationShortcutCustomImageIcon : SBSApplicationShortcutIcon
@property (nonatomic, readwrite) BOOL isTemplate;   
- (id)initWithImagePNGData:(id)arg1;
- (BOOL)isTemplate;
@end

// Which of the optional groups below are installed (see ARIIconViewOptionalHooks)
static BOOL ariScaleHooked = NO, ariShadowHooked = NO, ariBadgeHooked = NO, ariDotsHooked = NO, ariLabelsHooked = NO, ariMovesHooked = NO;

%hook SBIconView
// I hope this doesn't cause issues
%property (nonatomic, strong) SBIconListView *_atriaLastIconListView;

%new
- (void)_atriaUpdateIconContentScale {
	// Reset icon content scale
	ARITweakManager *manager = [ARITweakManager sharedInstance];
	CATransform3D old = self.layer.sublayerTransform;

	// Use containsString because we need to check for the suggestions location too
	NSString *location = self.location;
	BOOL inRoot = IsLocationRoot(location), inFolder = IsLocationFolder(location);
	BOOL inDock = IsLocationDock(location) || [location containsString:@"Floating"];
	if(!(inDock || inRoot || (inFolder && [manager boolValueForKey:@"scaleInsideFolders"]))) {
		if(old.m11 != 1 || old.m22 != 1) self.layer.sublayerTransform = CATransform3DMakeScale(1, 1, 1);
		return;
	}

	CGFloat customScale = 1;
	BOOL isWidget = [self.icon isKindOfClass:objc_getClass("SBWidgetIcon")];
	if(isWidget) {
		customScale = [manager floatValueForKey:@"hs_widgetIconScale" forListView:self._atriaLastIconListView];
	} else {
		if(inRoot || (inFolder && [manager boolValueForKey:@"scaleInsideFolders"])) {
			customScale = [manager floatValueForKey:@"hs_iconScale" forListView:self._atriaLastIconListView];
		} else if(inDock) {
			customScale = [manager floatValueForKey:@"dock_iconScale" forListView:self._atriaLastIconListView];
		}
	}

	// "Returns a transform that scales by (sx, sy, sz)."
	// By doing this, we essentially make sure that any icon animations
	// also respect our scaling (since sublayerTransform is set for our icon layer)
	if(old.m11 == customScale && old.m22 == customScale) return;

	// jinsb: no animation per icon while editing. It took a dozen calls and a completion block for every icon at every
	// step of the slider, more than SpringBoard could give back in time.
	self.layer.sublayerTransform = CATransform3DMakeScale(customScale, customScale, 1);
	[self _atriaGenerateDropShadow:self.bounds];
}

%new
- (void)_atriaGenerateDropShadow:(CGRect)rect {
	if(self.layer.shadowRadius > 0.0F) {
		CGFloat width = rect.size.width;
		CGFloat height = rect.size.height;
		float scale = self.layer.sublayerTransform.m11;
		CGRect scaledRect = CGRectInset(rect, 
			(width - sqrt(width * width * scale)) / 2.0F, 
			(height - sqrt(height * height * scale)) / 2.0F);
		self.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:scaledRect cornerRadius:[self iconImageCornerRadius]].CGPath;
	}
}

%new
- (void)_atriaSetupDropShadow:(BOOL)isEditing {
	BOOL enabled = [[ARITweakManager sharedInstance] boolValueForKey:@"dropShadow"];
	SBIcon *icon = [self icon];
	// iOS 17+: -application only exists on SBApplicationIcon (folders/widgets would throw)
	BOOL isApp = [icon respondsToSelector:@selector(application)] && [icon application];
	BOOL widgetOrAppIcon = isApp || [icon isKindOfClass:objc_getClass("SBWidgetIcon")] || [icon isKindOfClass:objc_getClass("SBBookmarkIcon")];
	// Don't apply shadows in floating dock, because dynamic scaling of the app icons gets weird
	// Use containsString instead of the macro because we need to check for the suggestions location too
	if(enabled && !isEditing && widgetOrAppIcon && ![self.location containsString:@"Floating"]) {
		if(self.layer.shadowRadius > 0.0F) return;
		self.layer.masksToBounds = NO;
		self.layer.shadowOpacity = 0.4F;
		self.layer.shadowRadius = 5.0F;
		self.layer.shadowColor = [UIColor blackColor].CGColor;
		self.layer.drawsAsynchronously = YES;
		[self _atriaGenerateDropShadow:self.bounds];
	} else {
		self.layer.shadowOpacity = 0.0F;
		self.layer.shadowRadius = 0.0F;
	}
}

%new
- (SBSApplicationShortcutItem *)_atriaGenerateItemWithTitle:(NSString *)title type:(NSString *)type {
	SBSApplicationShortcutItem *item = [[objc_getClass("SBSApplicationShortcutItem") alloc] init];
	item.localizedTitle = title;
	item.type = type;

	// SFSymbols
	UIImage *image = [UIImage systemImageNamed:@"gear"];

	// Tint our image
	image = [image imageWithTintColor:[UIColor labelColor]];

	// Get data respresentation of the image
	NSData *iconData = UIImagePNGRepresentation(image);
	SBSApplicationShortcutCustomImageIcon *icon = [[objc_getClass("SBSApplicationShortcutCustomImageIcon") alloc] initWithImagePNGData:iconData];
	[item setIcon:icon];

	return item;
}

- (NSArray *)applicationShortcutItems {
	if([[ARITweakManager sharedInstance] boolValueForKey:@"hide3DTouchActions"] || [self isFolderIcon]) return %orig;

	// Add shortcut item to activate editor
	// I found this really cool gist to allow me to do this, tyvm to the author <3
	// Link: https://gist.github.com/MTACS/8e26c4f430b27d6a1d2a11f0a828f250
	NSMutableArray *items = [%orig mutableCopy];
	if(!(IconIsInRoot(self) || IconIsInDock(self))) return items;
	if(!items) items = [NSMutableArray new];

	if(IconIsInRoot(self)) {
		[items addObject:[self _atriaGenerateItemWithTitle:@"Edit Layout" type:@"me.lau.atria.edit.hs"]];
		[items addObject:[self _atriaGenerateItemWithTitle:@"Edit Page Dots" type:@"me.lau.atria.edit.pagedot"]];
		[items addObject:[self _atriaGenerateItemWithTitle:@"Edit Page Labels" type:@"me.lau.atria.edit.label"]];
		if([[ARITweakManager sharedInstance] boolValueForKey:@"showBackground"]) {
			[items addObject:[self _atriaGenerateItemWithTitle:@"Edit Background Blur" type:@"me.lau.atria.edit.blur"]];
		}
	} else if(IconIsInDock(self)) {
		[items addObject:[self _atriaGenerateItemWithTitle:@"Edit Dock" type:@"me.lau.atria.edit.dock"]];
	}

	return items;
}

+ (void)activateShortcut:(SBSApplicationShortcutItem *)item withBundleIdentifier:(NSString *)bundleID forIconView:(SBIconView *)iconView {
	NSString *prefix = @"me.lau.atria.edit.";
	if([[item type] containsString:prefix]) {
		NSString *loc = [[item type] stringByReplacingOccurrencesOfString:prefix withString:@""];
		[[ARIEditManager sharedInstance] toggleEditView:YES withTargetLocation:loc];
	} else {
		%orig;
	}
}

%end

// iOS 17+ (checked on 27.2): the icon context menu is built and dispatched by
// SBHIconViewApplicationShortcutsContextMenuProvider; +[SBIconView activateShortcut:...] is gone.
@interface SBIconView (ARIShortcuts17)
- (NSArray *)applicationShortcutItems;
@end

static BOOL ARIHandleShortcutItem(SBSApplicationShortcutItem *item) {
	NSString *prefix = @"me.lau.atria.edit.";
	NSString *type = [item respondsToSelector:@selector(type)] ? [item type] : nil;
	if(![type hasPrefix:prefix]) return NO;
	NSString *loc = [type stringByReplacingOccurrencesOfString:prefix withString:@""];
	dispatch_async(dispatch_get_main_queue(), ^{
		[[ARIEditManager sharedInstance] toggleEditView:YES withTargetLocation:loc];
	});
	return YES;
}

%group ShortcutProvider17
%hook SBHIconViewApplicationShortcutsContextMenuProvider

- (NSArray *)effectiveApplicationShortcutItemsForIconView:(SBIconView *)iconView {
	NSArray *orig = %orig;
	if(![iconView isKindOfClass:objc_getClass("SBIconView")]) return orig;
	// -[SBIconView applicationShortcutItems] (hooked above) already appends Atria's items; keep that
	// result if it made it through, otherwise append them here (dedupe by type)
	NSArray *atriaItems = [[iconView applicationShortcutItems] filteredArrayUsingPredicate:
		[NSPredicate predicateWithBlock:^BOOL(id obj, NSDictionary *b) {
			return [obj respondsToSelector:@selector(type)] && [[(SBSApplicationShortcutItem *)obj type] hasPrefix:@"me.lau.atria.edit."];
		}]];
	if(atriaItems.count == 0) return orig;
	NSMutableArray *items = [orig mutableCopy] ?: [NSMutableArray new];
	NSMutableSet *types = [NSMutableSet new];
	for(id it in items) if([it respondsToSelector:@selector(type)] && [(SBSApplicationShortcutItem *)it type]) [types addObject:[(SBSApplicationShortcutItem *)it type]];
	for(SBSApplicationShortcutItem *it in atriaItems) if(![types containsObject:it.type]) [items addObject:it];
	return items;
}

- (BOOL)shouldActivateApplicationShortcutItem:(SBSApplicationShortcutItem *)item atIndex:(NSUInteger)index forIconView:(SBIconView *)iconView {
	if(ARIHandleShortcutItem(item)) return NO;   // handled: SpringBoard must not try to launch anything
	return %orig;
}

+ (void)activateShortcut:(SBSApplicationShortcutItem *)item withBundleIdentifier:(NSString *)bundleID forIconView:(SBIconView *)iconView {
	if(ARIHandleShortcutItem(item)) return;
	%orig;
}

%end
%end





%hook SBFolderIconImageView

- (void)setBackgroundView:(id)arg1 {
	if([[ARITweakManager sharedInstance] boolValueForKey:@"hideFolderIconBG"]) {
		// By setting a fresh UIView, it doesn't bug out, and it fades instead of glitching when closing the folder
		%orig([UIView new]);
		return;
	}

	%orig(arg1);
}

%end

// ---- installed only when their setting asks for them (ARIIconViewOptionalHooks) ----

// Icon / widget scale
%group IconScale
%hook SBIconView

- (CGFloat)iconContentScale {
	ARITweakManager *manager = [ARITweakManager sharedInstance];
	// Fixes folder icon bug on open
	CGFloat orig = %orig;
	if([self isFolderIcon]) {
		if(IconIsInRoot(self)) {
			return [manager floatValueForKey:@"hs_iconScale" forListView:self._atriaLastIconListView];
		} else if(IconIsInDock(self)) {
			return [manager floatValueForKey:@"dock_iconScale"];
		}
	}

	return orig;
}

- (void)_updateIconImageViewAnimated:(BOOL)arg1 {
	%orig(arg1);
	[self _atriaUpdateIconContentScale];
}

- (void)setIconContentScale:(CGFloat)scale {
	%orig(scale);
	[self _atriaUpdateIconContentScale];
}

%end
%end

// The next two run for every icon of a page that comes into view: only installed when something needs them
%group IconLabels
%hook SBIconView

- (void)setAllowsLabelArea:(BOOL)allows {
	ARITweakManager *manager = [ARITweakManager sharedInstance];
	if([manager isShyLabelsInstalled]) {
		%orig(allows);
		return;
	}

	NSString *location = self.location;
	if(IsLocationRoot(location)) {
    	if([manager boolValueForKey:@"hideLabels"]) allows = NO;
	} else if(IsLocationAppLibrary(location) || IsLocationAppLibraryPod(location)) {
		if([manager boolValueForKey:@"hideLabelsAppLibrary"]) allows = NO;
	} else if(IsLocationFolder(location)) {
		if([manager boolValueForKey:@"hideLabelsFolders"]) allows = NO;
	}
	%orig(allows);
}

%end
%end

%group IconMoves
%hook SBIconView

- (void)didMoveToSuperview {
	%orig;
	UIView *superview = self.superview;
	if(superview && [superview isKindOfClass:objc_getClass("SBIconListView")]) {
		if(ariScaleHooked) self._atriaLastIconListView = (SBIconListView *)superview;
		if(ariLabelsHooked) [self setAllowsLabelArea:self.allowsLabelArea];
	}
	if(ariShadowHooked) [self _atriaSetupDropShadow:[[[objc_getClass("SBIconController") sharedInstance] iconManager] isEditing]];
	if(ariScaleHooked) [self _updateIconImageViewAnimated:YES];
}

%end
%end

// Drop shadow under icons
%group DropShadow
%hook SBIconView

- (void)setEditing:(BOOL)editing animated:(BOOL)animated {
	[self _atriaSetupDropShadow:editing];
	%orig(editing, animated);
}

- (void)setBounds:(CGRect)arg1 {
	%orig(arg1);
	[self _atriaGenerateDropShadow:arg1];
}

%end
%end

// I don't think this needs explaining
%group HideBadges
%hook SBIconBadgeView

- (CGFloat)alpha {
	CGFloat orig = %orig;
	return orig == 1 ? ![[ARITweakManager sharedInstance] boolValueForKey:@"hideBadges"] : orig;
}

- (void)setAlpha:(CGFloat)arg1 {
	%orig(arg1 == 1 ? ![[ARITweakManager sharedInstance] boolValueForKey:@"hideBadges"] : arg1);
}


%end
%end

%group HidePageDots
%hook SBIconListPageControl

- (void)setHidden:(BOOL)arg1  {
	// Hide page dots
	if([[ARITweakManager sharedInstance] boolValueForKey:@"hidePageDots"]) {
		%orig(YES);
		return;
	}
	%orig(arg1);
}

%end
%end

extern "C" void ARIIconViewOptionalHooks(void) {
	ARITweakManager *manager = [ARITweakManager sharedInstance];
	BOOL all = [ARITweakManager installsEveryHook];
	if(!ariScaleHooked && (all || [manager wantsIconScale])) { ariScaleHooked = YES; %init(IconScale); }
	if(!ariShadowHooked && (all || [manager boolValueForKey:@"dropShadow"])) { ariShadowHooked = YES; %init(DropShadow); }
	if(!ariLabelsHooked && (all || ![ARITweakManager usesNativeLabels])) { ariLabelsHooked = YES; %init(IconLabels); }
	if(!ariMovesHooked && (ariScaleHooked || ariShadowHooked || ariLabelsHooked)) { ariMovesHooked = YES; %init(IconMoves); }
	if(!ariBadgeHooked && (all || [manager boolValueForKey:@"hideBadges"])) { ariBadgeHooked = YES; %init(HideBadges); }
	if(!ariDotsHooked && (all || [manager boolValueForKey:@"hidePageDots"])) { ariDotsHooked = YES; %init(HidePageDots); }
}

%ctor {
	if([[ARITweakManager sharedInstance] isEnabled]) {
		NSLog(@"[Atria]: Loading hooks from %s", __FILE__);
		%init();
		[ARITweakManager registerOptionalHooks:ARIIconViewOptionalHooks];
		if(objc_getClass("SBHIconViewApplicationShortcutsContextMenuProvider")) {
			%init(ShortcutProvider17);
		}
	}
}
